import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'background_playback.dart';
import 'models.dart';
import 'sync_clock.dart';
import 'sync_logic.dart';

/// Guest side of a party room.
///
/// Connects to the host WebSocket, downloads the current song from `/song`,
/// acknowledges readiness, applies remote commands, and reconnects every
/// [PartySyncProtocol.reconnectDelay] when the connection drops.
class GuestService extends ChangeNotifier {
  GuestService({required this.clock});

  static const String _delayTrimKey = 'guest_delay_trim_ms';
  static const String _cacheVersionKey = 'cached_song_version';
  static const String _cachePathKey = 'cached_song_path';
  static const String _cacheNameKey = 'cached_song_name';

  /// Clock estimate shared with the guest UI (offset and RTT in Details).
  final SyncClock clock;

  SharedPreferencesAsync? _preferences;

  /// Created lazily so widget tests and the home screen never touch the
  /// preferences plugin until a guest actually connects.
  SharedPreferencesAsync get _prefs =>
      _preferences ??= SharedPreferencesAsync();

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  Timer? _reconnectTimer;
  Timer? _readyFallbackTimer;
  Timer? _startTimer;
  HttpClient? _httpClient;
  AudioPlayer? _player;
  StreamSubscription<PlayerState>? _playerStateSubscription;

  RoomInfo? _room;
  String _deviceName = 'Guest';
  GuestStatus _status = GuestStatus.disconnected;
  String? _errorMessage;
  TrackInfo? _track;
  double _downloadProgress = 0;
  double _delayTrimMs = 0;
  double _volume = 1.0;
  bool _muted = false;
  int? _cachedVersion;
  String? _cachedPath;
  String? _cachedName;
  String? _loadedPath;
  bool _settingsLoaded = false;
  bool _leaving = false;
  bool _disposed = false;
  int _downloadId = 0;
  int _playbackCommandId = 0;

  RoomInfo? get room => _room;
  String get deviceName => _deviceName;
  GuestStatus get status => _status;
  String? get errorMessage => _errorMessage;
  TrackInfo? get track => _track;
  String? get songName => _track?.name;
  double get downloadProgress => _downloadProgress;
  double get delayTrimMs => _delayTrimMs;
  double get volume => _volume;
  bool get muted => _muted;
  int? get cachedVersion => _cachedVersion;

  /// Connects (or reconnects) to the given room. Never throws: failures are
  /// reflected in [status] and [errorMessage] and retried automatically.
  Future<void> connect(RoomInfo room, {required String deviceName}) async {
    if (_disposed) return;

    _playbackCommandId++;
    _room = room;
    _deviceName = PartySyncProtocol.sanitizeToken(deviceName).isEmpty
        ? 'Guest'
        : PartySyncProtocol.sanitizeToken(deviceName);
    _leaving = false;
    _errorMessage = null;
    _downloadProgress = 0;
    _downloadId++;
    _status = GuestStatus.connecting;
    _notify();
    // Start the session foreground service from the UI thread, while the app is
    // definitely in the foreground, so a later remote "play" cannot be blocked
    // by Android's background-start restrictions.
    unawaited(BackgroundPlayback.start());

    await _loadSettings();
    clock.stop();
    clock.reset();
    await _setWakelock(false);
    await _closeSocket();
    await _openSocket();
  }

  Future<void> _openSocket() async {
    if (_leaving || _disposed) return;
    final room = _room;
    if (room == null) return;

    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (_status != GuestStatus.connecting) {
      _status = GuestStatus.connecting;
      _notify();
    }

    try {
      final socket = await WebSocket.connect(
        room.webSocketUrl,
      ).timeout(const Duration(seconds: 5));
      if (_leaving || _disposed) {
        unawaited(socket.close());
        return;
      }

      _socket = socket;
      _socketSubscription = socket.listen(
        _onSocketData,
        onDone: _onSocketClosed,
        onError: (Object error) {
          _errorMessage = 'Connection problem: $error';
          _onSocketClosed();
        },
        cancelOnError: true,
      );
      _send(<String, Object?>{'t': 'hello', 'name': _deviceName});
      // Burst of 10 pings now, then a new burst every 30 seconds.
      clock.start((localMs) {
        _send(<String, Object?>{'t': 'ping', 'c': localMs});
      });

      _status = GuestStatus.syncingClock;
      _errorMessage = null;
      _notify();

      // The first pong normally ends this state; keep a short fallback so a
      // host that ignores pings cannot leave the UI stuck.
      _readyFallbackTimer?.cancel();
      _readyFallbackTimer = Timer(const Duration(seconds: 2), () {
        if (_status == GuestStatus.syncingClock) {
          _status = GuestStatus.ready;
          _notify();
        }
      });
    } catch (error) {
      _socket = null;
      _status = GuestStatus.disconnected;
      _errorMessage =
          'Could not connect to ${room.hostName} (${room.hostIp}:${room.port}). '
          'Retrying every ${PartySyncProtocol.reconnectDelay.inSeconds} seconds. '
          'Details: $error';
      _notify();
      _scheduleReconnect();
    }
  }

  void _onSocketData(dynamic data) {
    if (data is! String) return;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) return;
      final message = decoded.cast<String, dynamic>();
      final type = message['t'];

      if (type == 'song') {
        unawaited(_handleSongMessage(message));
      } else if (type == 'pong') {
        _handlePong(message);
      } else if (type == 'play') {
        unawaited(_handlePlayMessage(message));
      } else if (type == 'pause') {
        unawaited(_handlePauseMessage());
      } else if (type == 'seek') {
        unawaited(_handleSeekMessage(message));
      } else if (type == 'sync') {
        unawaited(_handleSyncMessage(message));
      } else if (type == 'state') {
        unawaited(_handleStateMessage(message));
      } else if (type == 'vol') {
        _applyMasterVolume(message);
      } else if (type == 'devvol') {
        _applyDeviceVolume(message);
      }
    } on FormatException {
      _errorMessage = 'Received a malformed message from the host.';
      _notify();
    } catch (error) {
      _errorMessage = 'Could not process a host message: $error';
      _notify();
    }
  }

  Future<void> _handleSongMessage(Map<String, dynamic> message) async {
    final commandId = ++_playbackCommandId;
    _cancelStartTimer();
    try {
      await _player?.pause();
    } catch (error) {
      _errorMessage = 'Could not stop the previous song: $error';
      _notify();
    }
    await _setWakelock(false);
    _downloadId++;

    final version = _asInt(message['v']);
    final nameValue = message['name'];
    final size = _asInt(message['size']) ?? 0;
    if (version == null || nameValue is! String || nameValue.trim().isEmpty) {
      return;
    }

    _readyFallbackTimer?.cancel();
    final name = nameValue.trim();
    final cached = await _cachedFile(version);
    if (commandId != _playbackCommandId || _leaving || _disposed) return;
    if (cached != null) {
      _track = TrackInfo(
        name: name,
        path: cached.path,
        version: version,
        size: size > 0 ? size : await cached.length(),
      );
      await _preparePlayer(cached.path);
      if (commandId != _playbackCommandId || _leaving || _disposed) return;
      _status = GuestStatus.ready;
      _notify();
      _send(<String, Object?>{'t': 'ready', 'v': version});
      return;
    }

    _track = TrackInfo(name: name, path: '', version: version, size: size);
    await _downloadSong(version: version, name: name, expectedSize: size);
  }

  Future<File?> _cachedFile(int version) async {
    if (_cachedVersion != version) return null;
    final path = _cachedPath;
    if (path == null || path.isEmpty) return null;
    try {
      final file = File(path);
      if (await file.exists()) return file;
    } catch (_) {
      // Treat unreadable cache as a miss.
    }
    return null;
  }

  Future<void> _downloadSong({
    required int version,
    required String name,
    required int expectedSize,
  }) async {
    final room = _room;
    if (room == null) return;

    final downloadId = ++_downloadId;
    _status = GuestStatus.downloading;
    _downloadProgress = 0;
    _errorMessage = null;
    _notify();

    File? partial;
    try {
      final directory = await getTemporaryDirectory();
      final extension = _safeExtension(name);
      final target = File(
        '${directory.path}${Platform.pathSeparator}party_sync_$version$extension',
      );
      partial = File('${target.path}.part');

      final client = _httpClient ??= HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      final request = await client.getUrl(
        Uri.parse('http://${room.hostIp}:${room.port}/song'),
      );
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException(
          'The host answered with HTTP ${response.statusCode}.',
        );
      }

      final total = response.contentLength > 0
          ? response.contentLength
          : expectedSize;
      final sink = partial.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          if (downloadId != _downloadId || _leaving || _disposed) {
            throw const _DownloadAborted();
          }
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) {
            final progress = (received / total).clamp(0.0, 1.0);
            if (progress - _downloadProgress >= 0.01) {
              _downloadProgress = progress;
              _notify();
            }
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (downloadId != _downloadId || _leaving || _disposed) return;
      if (await target.exists()) await target.delete();
      final completed = await partial.rename(target.path);

      _downloadProgress = 1;
      _cachedVersion = version;
      _cachedPath = completed.path;
      _cachedName = name;
      _track = TrackInfo(
        name: name,
        path: completed.path,
        version: version,
        size: expectedSize > 0 ? expectedSize : received,
      );
      await _saveCache();
      await _preparePlayer(completed.path);
      _status = GuestStatus.ready;
      _notify();
      _send(<String, Object?>{'t': 'ready', 'v': version});
    } on _DownloadAborted {
      await _deleteQuietly(partial);
    } catch (error) {
      await _deleteQuietly(partial);
      if (downloadId != _downloadId || _leaving || _disposed) return;
      _errorMessage = 'Could not download the song: $error';
      _status = GuestStatus.disconnected;
      _notify();
      // Reconnect so the host can offer the song again.
      final socket = _socket;
      _socket = null;
      if (socket != null) {
        try {
          await socket.close();
        } catch (_) {
          // Ignore.
        }
      }
      _onSocketClosed();
    }
  }

  Future<void> _deleteQuietly(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Temp files are best-effort.
    }
  }

  void _handlePong(Map<String, dynamic> message) {
    final clientMs = _asInt(message['c']);
    final hostMs = _asInt(message['s']);
    if (clientMs == null || hostMs == null) return;
    clock.handlePong(clientMs, hostMs);
    if (_status == GuestStatus.syncingClock) {
      _readyFallbackTimer?.cancel();
      _readyFallbackTimer = null;
      _status = GuestStatus.ready;
      _notify();
    }
  }

  Future<void> _handlePlayMessage(Map<String, dynamic> message) async {
    final commandId = ++_playbackCommandId;
    final startAtHostMs = _asInt(message['at']);
    final positionMs = _asInt(message['pos']) ?? 0;
    if (startAtHostMs == null) return;
    final path = _track?.path;
    if (path == null || path.isEmpty) return; // Still downloading.

    await clock.waitForFirstSample();
    if (commandId != _playbackCommandId ||
        _leaving ||
        _disposed ||
        !clock.hasSample) {
      return;
    }

    // Cancel any pre-roll from a previous command before we start touching
    // the player.
    _cancelStartTimer();
    try {
      final player = await _ensureLoadedPlayer(path);
      // Be silent during the pre-roll: stop first, then seek to the agreed
      // position and start playing at the scheduled instant.
      await player.pause();
      await player.seek(
        Duration(milliseconds: positionMs < 0 ? 0 : positionMs),
      );
      await player.setVolume(_muted ? 0 : _volume);
      _schedulePlayback(player, startAtHostMs);
    } catch (error) {
      _errorMessage = 'Playback failed: $error';
      _notify();
    }
  }

  Future<void> _handlePauseMessage() async {
    _playbackCommandId++;
    _cancelStartTimer();
    try {
      await _player?.pause();
      _status = GuestStatus.paused;
    } catch (error) {
      _errorMessage = 'Could not pause: $error';
      _notify();
      return;
    }
    await _setWakelock(false);
    _notify();
  }

  Future<void> _handleSeekMessage(Map<String, dynamic> message) async {
    final commandId = ++_playbackCommandId;
    final positionMs = _asInt(message['pos']);
    if (positionMs == null) return;
    final at = _asInt(message['at']);
    final path = _track?.path;
    if (path == null || path.isEmpty) return;

    _cancelStartTimer();
    try {
      final player = await _ensureLoadedPlayer(path);
      await player.pause();
      await player.seek(
        Duration(milliseconds: positionMs < 0 ? 0 : positionMs),
      );
      if (at != null) {
        await clock.waitForFirstSample();
        if (commandId != _playbackCommandId ||
            _leaving ||
            _disposed ||
            !clock.hasSample) {
          return;
        }
        _schedulePlayback(player, at);
      }
    } catch (error) {
      _errorMessage = 'Could not seek: $error';
      _notify();
    }
  }

  Future<void> _handleSyncMessage(Map<String, dynamic> message) async {
    if (_status != GuestStatus.playing) return;
    final hostMs = _asInt(message['host']);
    final positionMs = _asInt(message['pos']);
    if (hostMs == null || positionMs == null) return;
    final player = _player;
    if (player == null) return;
    // Do not correct before the scheduled start has actually fired.
    if (_startTimer != null) return;

    final localNowMs = DateTime.now().millisecondsSinceEpoch;
    final expectedMs = expectedPositionMsFor(
      hostMs: hostMs,
      hostPositionMs: positionMs,
      localNowMs: localNowMs,
      offsetMs: clock.offset.inMilliseconds,
      trimMs: _delayTrimMs,
    );
    final actualMs = player.position.inMilliseconds;
    if (!needsDriftCorrection(
      actualPositionMs: actualMs,
      expectedMs: expectedMs,
      thresholdMs: PartySyncProtocol.driftThresholdMs,
    )) {
      return;
    }

    try {
      await player.seek(
        Duration(milliseconds: expectedMs < 0 ? 0 : expectedMs),
      );
    } catch (error) {
      _errorMessage = 'Could not correct playback drift: $error';
      _notify();
    }
  }

  /// Host is not playing: park this device at the current position. Used when
  /// a guest joins or reconnects while the room is paused.
  Future<void> _handleStateMessage(Map<String, dynamic> message) async {
    final commandId = ++_playbackCommandId;
    final positionMs = _asInt(message['pos']);
    final path = _track?.path;
    if (positionMs == null || path == null || path.isEmpty) return;

    _cancelStartTimer();
    try {
      final player = await _ensureLoadedPlayer(path);
      await player.pause();
      await player.seek(
        Duration(milliseconds: positionMs < 0 ? 0 : positionMs),
      );
      if (message['playing'] == true) {
        final at = _asInt(message['at']);
        if (at != null) {
          await clock.waitForFirstSample();
          if (commandId != _playbackCommandId ||
              _leaving ||
              _disposed ||
              !clock.hasSample) {
            return;
          }
          _schedulePlayback(player, at);
          return;
        }
      }
      _status = GuestStatus.paused;
      _notify();
    } catch (error) {
      _errorMessage = 'Could not sync the playback position: $error';
      _notify();
    }
  }

  Future<AudioPlayer> _ensureLoadedPlayer(String path) async {
    final player = _ensurePlayer();
    if (_loadedPath != path) {
      await player.setFilePath(path);
      _loadedPath = path;
    }
    return player;
  }

  /// Schedules `player.play()` for the host-clock instant [startAtHostMs],
  /// adjusted by the measured clock offset and the user's delay trim.
  void _schedulePlayback(AudioPlayer player, int startAtHostMs) {
    _cancelStartTimer();
    final targetLocalMs = localStartMsFor(
      startAtHostMs: startAtHostMs,
      offsetMs: clock.offset.inMilliseconds,
      trimMs: _delayTrimMs,
    );
    final waitMs = targetLocalMs - DateTime.now().millisecondsSinceEpoch;

    _status = GuestStatus.playing;
    _notify();

    if (waitMs <= 0) {
      _startPlayback(player);
      return;
    }
    _startTimer = Timer(Duration(milliseconds: waitMs), () {
      _startTimer = null;
      _startPlayback(player);
    });
  }

  void _startPlayback(AudioPlayer player) {
    if (_leaving || _disposed) return;
    // `play()` completes only when the song ends, so never await it.
    unawaited(
      player.play().catchError((Object error) {
        _errorMessage = 'Playback failed: $error';
        _notify();
      }),
    );
    unawaited(_setWakelock(true));
  }

  void _cancelStartTimer() {
    _startTimer?.cancel();
    _startTimer = null;
  }

  /// Master volume from the host is applied to this device's SYSTEM volume.
  void _applyMasterVolume(Map<String, dynamic> message) {
    final value = message['v'];
    if (value is! num) return;
    final volume = value.toDouble().clamp(0.0, 1.0);
    unawaited(_applySystemVolume(volume));
  }

  Future<void> _applySystemVolume(double value) async {
    try {
      await VolumeController.instance.setVolume(value);
    } catch (error) {
      _errorMessage = 'Could not change the system volume: $error';
      _notify();
    }
  }

  /// Per-device volume from the host is applied to the player's own volume so
  /// it attenuates independently of the system-wide master volume.
  void _applyDeviceVolume(Map<String, dynamic> message) {
    final value = message['v'];
    if (value is! num) return;
    _volume = value.toDouble().clamp(0.0, 1.0);
    _muted = _volume <= 0;
    final player = _player;
    if (player != null) {
      unawaited(
        player.setVolume(_volume).catchError((Object error) {
          _errorMessage = 'Could not change the player volume: $error';
          _notify();
        }),
      );
    }
    _notify();
  }

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;

    final player = AudioPlayer();
    _player = player;
    _playerStateSubscription = player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed &&
          _status == GuestStatus.playing) {
        _cancelStartTimer();
        _status = GuestStatus.ready;
        unawaited(_setWakelock(false));
        _notify();
      }
    });
    return player;
  }

  Future<void> _preparePlayer(String path) async {
    try {
      final player = _ensurePlayer();
      if (_loadedPath != path) {
        await player.setFilePath(path);
        _loadedPath = path;
      }
      await player.setVolume(_muted ? 0 : _volume);
    } catch (error) {
      _errorMessage = 'The downloaded song could not be opened: $error';
      _notify();
    }
  }

  void _onSocketClosed() {
    _playbackCommandId++;
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    clock.stop();
    _cancelStartTimer();
    unawaited(_socketSubscription?.cancel() ?? Future<void>.value());
    _socketSubscription = null;
    _socket = null;

    if (_leaving || _disposed) return;
    unawaited(_pauseForDisconnect());
    _status = GuestStatus.disconnected;
    _notify();
    _scheduleReconnect();
  }

  Future<void> _pauseForDisconnect() async {
    try {
      await _player?.pause();
    } catch (_) {
      // Nothing to pause.
    }
    await _setWakelock(false);
  }

  void _scheduleReconnect() {
    if (_leaving || _disposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(PartySyncProtocol.reconnectDelay, () {
      unawaited(_openSocket());
    });
  }

  Future<void> _closeSocket() async {
    clock.stop();
    _cancelStartTimer();
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    final subscription = _socketSubscription;
    _socketSubscription = null;
    await subscription?.cancel();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {
        // Already closed.
      }
    }
  }

  void _send(Map<String, Object?> message) {
    final socket = _socket;
    if (socket == null) return;
    try {
      socket.add(jsonEncode(message));
    } catch (error) {
      _errorMessage = 'Could not send a message to the host: $error';
      _notify();
    }
  }

  Future<void> _loadSettings() async {
    if (_settingsLoaded) return;
    _settingsLoaded = true;

    try {
      final trim = await _prefs.getDouble(_delayTrimKey);
      if (trim != null) {
        _delayTrimMs = trim.clamp(-300.0, 300.0).toDouble();
        _notify();
      }
    } catch (_) {
      // Preferences are optional; the sliders still work for this session.
    }
    try {
      _cachedVersion = await _prefs.getInt(_cacheVersionKey);
      _cachedPath = await _prefs.getString(_cachePathKey);
      _cachedName = await _prefs.getString(_cacheNameKey);
    } catch (_) {
      // Ignore - a missing cache just means a fresh download.
    }
  }

  Future<void> _saveCache() async {
    try {
      await _prefs.setInt(_cacheVersionKey, _cachedVersion ?? 0);
      await _prefs.setString(_cachePathKey, _cachedPath ?? '');
      await _prefs.setString(_cacheNameKey, _cachedName ?? '');
    } catch (_) {
      // The in-memory cache still prevents a duplicate download.
    }
  }

  /// Delay trim in milliseconds, clamped to -300..+300.
  /// Persisted only when [persist] is true (slider drag end).
  Future<void> setDelayTrim(double value, {bool persist = false}) async {
    final clamped = value.clamp(-300.0, 300.0).toDouble();
    if (_delayTrimMs == clamped && !persist) return;
    _delayTrimMs = clamped;
    _notify();
    // The trim is used by the next scheduled start and by drift correction.
    if (persist) {
      try {
        await _prefs.setDouble(_delayTrimKey, clamped);
      } catch (error) {
        _errorMessage = 'Could not save the delay trim: $error';
        _notify();
      }
    }
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  /// Closes the connection and stops playback. Safe to call repeatedly.
  Future<void> leave() async {
    _leaving = true;
    _playbackCommandId++;
    _downloadId++;
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    clock.stop();
    clock.reset();
    _cancelStartTimer();

    await _closeSocket();

    final player = _player;
    _player = null;
    _loadedPath = null;
    if (player != null) {
      try {
        await player.stop();
      } catch (_) {
        // Ignore.
      }
      try {
        await player.dispose();
      } catch (_) {
        // Ignore.
      }
    }
    await _playerStateSubscription?.cancel();
    _playerStateSubscription = null;

    _httpClient?.close(force: true);
    _httpClient = null;

    _status = GuestStatus.disconnected;
    _room = null;
    _track = null;
    _downloadProgress = 0;
    _errorMessage = null;
    await _setWakelock(false);
    unawaited(BackgroundPlayback.stop());
    _notify();
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      await WakelockPlus.toggle(enable: enable);
    } catch (_) {
      // Wake locks are best-effort.
    }
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  String _safeExtension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return '';
    final extension = fileName.substring(dot + 1);
    if (extension.length > 8 ||
        !RegExp(r'^[a-zA-Z0-9]+$').hasMatch(extension)) {
      return '';
    }
    return '.${extension.toLowerCase()}';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _leaving = true;
    _playbackCommandId++;
    _downloadId++;
    clock.stop();
    _cancelStartTimer();
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    unawaited(_socketSubscription?.cancel() ?? Future<void>.value());
    _socketSubscription = null;
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      unawaited(socket.close());
    }
    final player = _player;
    _player = null;
    unawaited(player?.dispose() ?? Future<void>.value());
    unawaited(_playerStateSubscription?.cancel() ?? Future<void>.value());
    _playerStateSubscription = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    unawaited(_setWakelock(false));
    unawaited(BackgroundPlayback.stop());
    super.dispose();
  }
}

class _DownloadAborted implements Exception {
  const _DownloadAborted();
}
