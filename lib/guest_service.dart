import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'audio_calibration.dart';
import 'background_playback.dart';
import 'models.dart';
import 'sync_clock.dart';
import 'sync_logic.dart';

/// Guest side of a party room.
///
/// Connects to the host WebSocket, downloads songs from `/song`, acknowledges
/// readiness, applies remote commands, and reconnects when the connection
/// drops. A staged song is downloaded on a separate player and download
/// stream, so the current song never pauses while the next one is prepared.
class GuestService extends ChangeNotifier with WidgetsBindingObserver {
  GuestService({required this.clock}) {
    WidgetsBinding.instance.addObserver(this);
  }

  static const String _delayTrimKey = 'guest_delay_trim_ms';
  static const String _cacheVersionKey = 'cached_song_version';
  static const String _cachePathKey = 'cached_song_path';
  static const String _cacheNameKey = 'cached_song_name';
  static const String _speakerHintKey = 'calibration_speaker_hint_shown';
  static const MethodChannel _routeChannel = MethodChannel(
    'party_sync/audio_route',
  );

  /// Clock estimate shared with the guest UI (offset and RTT in Details).
  final SyncClock clock;

  SharedPreferencesAsync? _preferences;

  SharedPreferencesAsync get _prefs =>
      _preferences ??= SharedPreferencesAsync();

  final StagedSongState<TrackInfo> _songs = StagedSongState<TrackInfo>();
  final DriftController _driftController = DriftController();

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  Timer? _reconnectTimer;
  Timer? _readyFallbackTimer;
  Timer? _startTimer;
  Timer? _warmStartTimer;
  Timer? _pendingWarmStartTimer;
  Timer? _pendingUnmuteTimer;
  Timer? _statTimer;
  Timer? _routeTimer;
  Timer? _calibrationTimer;
  Timer? _calibrationStopTimer;
  Timer? _speedResetTimer;
  HttpClient? _httpClient;
  AudioPlayer? _player;
  AudioPlayer? _pendingPlayer;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  MicRecorder? _micRecorder;

  RoomInfo? _room;
  String _deviceName = 'Guest';
  GuestStatus _status = GuestStatus.disconnected;
  String? _errorMessage;
  double _downloadProgress = 0;
  double _pendingDownloadProgress = 0;
  double _delayTrimMs = 0;
  double _volume = 1.0;
  bool _muted = false;
  bool _settingsLoaded = false;
  bool _leaving = false;
  bool _disposed = false;
  bool _stagedReadySent = false;
  bool _routeChanged = false;
  bool _speakerHintShown = false;
  bool _seeking = false;
  bool _reconnectingForPending = false;
  bool _debugSync = false;
  int _downloadId = 0;
  int _pendingDownloadId = 0;
  int _playbackCommandId = 0;
  int _lastCommandSeq = 0;
  int _outgoingSeq = 0;
  int _driftMs = 0;
  int? _cachedVersion;
  String? _cachedPath;
  String? _cachedName;
  String? _loadedPath;
  String? _pendingLoadedPath;
  String _routeKey = '';
  String _outputRoute = 'default';
  final List<String> _debugLog = <String>[];

  RoomInfo? get room => _room;
  String get deviceName => _deviceName;
  GuestStatus get status => _status;
  String? get errorMessage => _errorMessage;
  TrackInfo? get track => _songs.current;
  TrackInfo? get pendingTrack => _songs.pending;
  bool get hasPending => _songs.hasPending;
  String? get songName => _songs.current?.name;
  double get downloadProgress => _downloadProgress;
  double get pendingDownloadProgress => _pendingDownloadProgress;
  bool get stagedReadySent => _stagedReadySent;
  double get delayTrimMs => _delayTrimMs;
  double get volume => _volume;
  bool get muted => _muted;
  int? get cachedVersion => _cachedVersion;
  int get driftMs => _driftMs;
  String get outputRoute => _outputRoute;
  bool get routeChanged => _routeChanged;
  bool get speakerHint => !_speakerHintShown;
  bool get debugSync => _debugSync;
  List<String> get debugLog => List<String>.unmodifiable(_debugLog);

  int get _nowMs => clock.nowMs();

  /// Connects (or reconnects) to the given room. Never throws: failures are
  /// reflected in [status] and [errorMessage] and retried automatically.
  Future<void> connect(RoomInfo room, {required String deviceName}) async {
    if (_disposed) return;

    _outgoingSeq++;
    _room = room;
    _deviceName = PartySyncProtocol.sanitizeToken(deviceName).isEmpty
        ? 'Guest'
        : PartySyncProtocol.sanitizeToken(deviceName);
    _leaving = false;
    _reconnectingForPending = false;
    _errorMessage = null;
    _downloadProgress = 0;
    _pendingDownloadProgress = 0;
    _downloadId++;
    _pendingDownloadId++;
    _playbackCommandId++;
    _songs.clear();
    _loadedPath = null;
    _pendingLoadedPath = null;
    _routeChanged = false;
    _status = GuestStatus.connecting;
    _notify();
    unawaited(BackgroundPlayback.start());

    await _loadSettings();
    await _refreshRoute(remeasure: false);
    clock.stop(keepSample: false);
    clock.reset();
    await _setWakelock(false);
    await _closeSocket();
    _startRouteTimer();
    await _openSocket();
  }

  Future<void> _openSocket() async {
    if (_leaving || _disposed) return;
    final room = _room;
    if (room == null) return;

    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final keepPlaying = _reconnectingForPending;
    if (!keepPlaying && _status != GuestStatus.connecting) {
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

      // Re-measure the clock on every connect/reconnect: 12 pings, 80 ms
      // apart, repeating every 10 seconds.
      clock.stop(keepSample: false);
      clock.reset();
      clock.start((localMs) {
        _send(<String, Object?>{'t': 'ping', 'c': localMs});
      });

      _reconnectingForPending = false;
      if (!keepPlaying) {
        _status = GuestStatus.syncingClock;
        _errorMessage = null;
      }
      _notify();

      _readyFallbackTimer?.cancel();
      _readyFallbackTimer = Timer(const Duration(seconds: 2), () {
        if (_status == GuestStatus.syncingClock) {
          _status = GuestStatus.ready;
          _notify();
        }
      });
    } catch (error) {
      _socket = null;
      if (!keepPlaying) _status = GuestStatus.disconnected;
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
      final seq = _asInt(message['seq']);
      if (seq != null && _isCommand(type)) {
        if (!isNewerCommand(seq, _lastCommandSeq)) return;
        _lastCommandSeq = seq;
      }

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
      } else if (type == 'cancelPending') {
        unawaited(_handleCancelPending(message));
      } else if (type == 'calibrate') {
        unawaited(_handleCalibrateMessage(message));
      } else if (type == 'testbeat') {
        _handleTestBeatMessage();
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

  bool _isCommand(String type) {
    return type == 'song' ||
        type == 'play' ||
        type == 'pause' ||
        type == 'seek' ||
        type == 'state' ||
        type == 'cancelPending' ||
        type == 'calibrate' ||
        type == 'testbeat';
  }

  Future<void> _handleSongMessage(Map<String, dynamic> message) async {
    final version = _asInt(message['v']);
    final nameValue = message['name'];
    final size = _asInt(message['size']) ?? 0;
    if (version == null || nameValue is! String || nameValue.trim().isEmpty) {
      return;
    }
    final track = TrackInfo(
      name: nameValue.trim(),
      path: '',
      version: version,
      size: size,
    );
    if (message['pending'] == true) {
      await _stagePendingSong(track);
    } else {
      await _setCurrentSong(track);
    }
  }

  Future<void> _setCurrentSong(TrackInfo track) async {
    final current = _songs.current;
    if (current != null && current.version == track.version) {
      _sendReady(track.version, _lastCommandSeq);
      return;
    }

    final commandId = ++_playbackCommandId;
    _cancelStartTimer();
    _cancelWarmTimer();
    _stopStatTimer();
    try {
      await _player?.pause();
    } catch (_) {
      // No previous song.
    }
    await _setWakelock(false);

    _readyFallbackTimer?.cancel();
    final cached = await _cachedFile(track.version);
    if (commandId != _playbackCommandId || _leaving || _disposed) return;

    final readyTrack = cached == null
        ? track
        : TrackInfo(
            name: track.name,
            path: cached.path,
            version: track.version,
            size: track.size > 0 ? track.size : await cached.length(),
          );
    _songs.setCurrent(readyTrack);
    _downloadId++;
    if (cached != null) {
      await _preparePlayer(cached.path);
      if (commandId != _playbackCommandId || _leaving || _disposed) return;
      _status = GuestStatus.ready;
      _notify();
      _sendReady(track.version, _lastCommandSeq);
      return;
    }

    _status = GuestStatus.downloading;
    _downloadProgress = 0;
    _notify();
    await _downloadSong(
      version: track.version,
      name: track.name,
      expectedSize: track.size,
      pending: false,
    );
  }

  /// Stages the next song without touching the current player, status, wake
  /// lock or any scheduled start timer.
  Future<void> _stagePendingSong(TrackInfo track) async {
    final downloadId = ++_pendingDownloadId;
    _pendingWarmStartTimer?.cancel();
    _pendingWarmStartTimer = null;
    _pendingUnmuteTimer?.cancel();
    _pendingUnmuteTimer = null;
    _stagedReadySent = false;
    _pendingDownloadProgress = 0;
    _songs.stage(track);
    try {
      await _pendingPlayer?.pause();
      await _pendingPlayer?.setVolume(0);
    } catch (_) {
      // Nothing staged yet.
    }
    _notify();
    if (downloadId != _pendingDownloadId || _leaving || _disposed) return;

    final cached = await _cachedFile(track.version);
    if (downloadId != _pendingDownloadId || _leaving || _disposed) return;
    if (cached != null) {
      final staged = TrackInfo(
        name: track.name,
        path: cached.path,
        version: track.version,
        size: track.size > 0 ? track.size : await cached.length(),
      );
      _songs.stage(staged);
      await _ensurePendingPlayer(staged.path);
      _pendingDownloadProgress = 1;
      _markPendingReady(track.version);
      return;
    }

    await _downloadSong(
      version: track.version,
      name: track.name,
      expectedSize: track.size,
      pending: true,
    );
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
    required bool pending,
  }) async {
    final room = _room;
    if (room == null) return;

    final downloadId = pending ? ++_pendingDownloadId : ++_downloadId;
    if (!pending) {
      _status = GuestStatus.downloading;
      _downloadProgress = 0;
    } else {
      _pendingDownloadProgress = 0;
    }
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
        Uri.parse(
          'http://${room.hostIp}:${room.port}/song?v=$version',
        ),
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
          if (_aborted(downloadId, pending)) throw const _DownloadAborted();
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) {
            final progress = (received / total).clamp(0.0, 1.0);
            final previous = pending
                ? _pendingDownloadProgress
                : _downloadProgress;
            if (progress - previous >= 0.01) {
              if (pending) {
                _pendingDownloadProgress = progress;
              } else {
                _downloadProgress = progress;
              }
              _notify();
            }
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (_aborted(downloadId, pending)) return;
      if (await target.exists()) await target.delete();
      final completed = await partial.rename(target.path);

      _cachedVersion = version;
      _cachedPath = completed.path;
      _cachedName = name;
      final readyTrack = TrackInfo(
        name: name,
        path: completed.path,
        version: version,
        size: expectedSize > 0 ? expectedSize : received,
      );
      await _saveCache();

      if (pending) {
        _pendingDownloadProgress = 1;
        _songs.stage(readyTrack);
        await _ensurePendingPlayer(completed.path);
        _markPendingReady(version);
      } else {
        _downloadProgress = 1;
        _songs.setCurrent(readyTrack);
        await _preparePlayer(completed.path);
        if (downloadId != _downloadId || _leaving || _disposed) return;
        _status = GuestStatus.ready;
        _notify();
        _sendReady(version, _lastCommandSeq);
      }
    } on _DownloadAborted {
      await _deleteQuietly(partial);
    } catch (error) {
      await _deleteQuietly(partial);
      if (_aborted(downloadId, pending)) return;
      _errorMessage = pending
          ? 'Could not download the next song: $error. Reconnecting; the current song keeps playing.'
          : 'Could not download the song: $error';
      if (pending) {
        // Reconnect to ask the host again, but never pause current playback.
        _reconnectForPending();
      } else {
        _status = GuestStatus.disconnected;
      }
      _notify();
      if (!pending) _onSocketClosed();
    }
  }

  bool _aborted(int downloadId, bool pending) {
    return downloadId != (pending ? _pendingDownloadId : _downloadId) ||
        _leaving ||
        _disposed;
  }

  void _markPendingReady(int version) {
    if (_leaving || _disposed) return;
    final pending = _songs.pending;
    if (pending == null || pending.version != version) return;
    _stagedReadySent = true;
    _notify();
    _sendReady(version, _lastCommandSeq);
  }

  void _sendReady(int version, int seq) {
    _send(<String, Object?>{'t': 'ready', 'v': version, 'seq': seq});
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
    _debug(
      'clock offset=${clock.offsetMs}ms rtt=${clock.roundTripTimeMs}ms '
      'jitter=${clock.jitterMs}ms',
    );
  }

  Future<void> _handlePlayMessage(Map<String, dynamic> message) async {
    final commandId = ++_playbackCommandId;
    final startAtHostMs = _asInt(message['at']);
    final positionMs = _asInt(message['pos']) ?? 0;
    final version = _asInt(message['v']);
    if (startAtHostMs == null || version == null) return;

    final current = _songs.current;
    final pending = _songs.pending;
    final bool isPending;
    if (current != null && version == current.version) {
      isPending = false;
    } else if (pending != null && version == pending.version) {
      isPending = true;
    } else {
      // Never switch to a song this guest has not been offered.
      return;
    }

    await clock.waitForFirstSample();
    if (commandId != _playbackCommandId ||
        _leaving ||
        _disposed ||
        !clock.hasSample) {
      return;
    }

    _cancelStartTimer();
    _cancelWarmTimer();
    try {
      if (isPending) {
        await _schedulePendingPlayback(
          startAtHostMs: startAtHostMs,
          positionMs: positionMs,
          commandId: commandId,
        );
      } else {
        final path = current?.path;
        if (path == null || path.isEmpty) return; // Still downloading.
        final player = await _ensureLoadedPlayer(path);
        await _schedulePlayback(
          player: player,
          startAtHostMs: startAtHostMs,
          positionMs: positionMs,
          commandId: commandId,
        );
      }
    } catch (error) {
      _errorMessage = 'Playback failed: $error';
      _notify();
    }
  }

  Future<void> _schedulePlayback({
    required AudioPlayer player,
    required int startAtHostMs,
    required int positionMs,
    required int commandId,
  }) async {
    final targetLocalMs = localStartMsFor(
      startAtHostMs: startAtHostMs,
      offsetMs: clock.offsetMs,
      trimMs: _delayTrimMs,
    );
    await player.pause();
    await player.seek(Duration(milliseconds: positionMs < 0 ? 0 : positionMs));
    await player.setVolume(0);
    _driftController.reset();
    _speedResetTimer?.cancel();
    await player.setSpeed(1.0);

    final warmWaitMs =
        targetLocalMs - PartySyncProtocol.warmStartLead.inMilliseconds - _nowMs;
    _warmStartTimer = Timer(
      Duration(milliseconds: warmWaitMs > 0 ? warmWaitMs : 0),
      () {
        _warmStartTimer = null;
        if (commandId != _playbackCommandId || _leaving || _disposed) return;
        unawaited(
          player.play().catchError((Object error) {
            _errorMessage = 'Playback failed: $error';
            _notify();
          }),
        );
      },
    );

    final waitMs = targetLocalMs - _nowMs;
    _status = GuestStatus.playing;
    _notify();
    _startTimer = Timer(
      Duration(milliseconds: waitMs > 0 ? waitMs : 0),
      () {
        _startTimer = null;
        if (commandId != _playbackCommandId || _leaving || _disposed) return;
        unawaited(_beginPlaying(player));
      },
    );
  }

  Future<void> _schedulePendingPlayback({
    required int startAtHostMs,
    required int positionMs,
    required int commandId,
  }) async {
    final staged = _songs.pending;
    if (staged == null || staged.path.isEmpty) return;
    final player = await _ensurePendingPlayer(staged.path);
    final targetLocalMs = localStartMsFor(
      startAtHostMs: startAtHostMs,
      offsetMs: clock.offsetMs,
      trimMs: _delayTrimMs,
    );
    await player.pause();
    await player.seek(Duration(milliseconds: positionMs < 0 ? 0 : positionMs));
    await player.setVolume(0);
    _driftController.reset();
    await player.setSpeed(1.0);

    final warmWaitMs =
        targetLocalMs - PartySyncProtocol.warmStartLead.inMilliseconds - _nowMs;
    _pendingWarmStartTimer = Timer(
      Duration(milliseconds: warmWaitMs > 0 ? warmWaitMs : 0),
      () {
        _pendingWarmStartTimer = null;
        if (commandId != _playbackCommandId || _leaving || _disposed) return;
        unawaited(
          player.play().catchError((Object error) {
            _errorMessage = 'Playback failed: $error';
            _notify();
          }),
        );
      },
    );

    final waitMs = targetLocalMs - _nowMs;
    _status = GuestStatus.playing;
    _notify();
    _pendingUnmuteTimer = Timer(
      Duration(milliseconds: waitMs > 0 ? waitMs : 0),
      () {
        _pendingUnmuteTimer = null;
        if (commandId != _playbackCommandId || _leaving || _disposed) return;
        unawaited(_promotePending(player));
      },
    );
  }

  Future<void> _promotePending(AudioPlayer nextPlayer) async {
    try {
      await nextPlayer.setVolume(_muted ? 0 : _volume);
      final previous = _player;
      final oldPath = _loadedPath;
      final nextPath = _songs.pending?.path;
      _player = nextPlayer;
      _pendingPlayer = previous;
      _loadedPath = nextPath;
      _pendingLoadedPath = oldPath;
      if (previous != null) {
        await previous.pause();
        await previous.seek(Duration.zero);
        await previous.setVolume(0);
      }
      _bindCurrentPlayer(nextPlayer);
      _songs.promotePending();
      _pendingDownloadProgress = 0;
      _stagedReadySent = false;
      _pendingWarmStartTimer?.cancel();
      _pendingWarmStartTimer = null;
      await _beginPlaying(nextPlayer);
    } catch (error) {
      _errorMessage = 'Could not switch to the new song: $error';
      _notify();
    }
  }

  Future<void> _beginPlaying(AudioPlayer player) async {
    _status = GuestStatus.playing;
    _driftMs = 0;
    _startStatTimer();
    unawaited(_setWakelock(true));
    _notify();
    _debug('start offset=${clock.offsetMs}ms trim=${_delayTrimMs.round()}ms');
  }

  Future<void> _handlePauseMessage() async {
    _playbackCommandId++;
    _cancelStartTimer();
    _cancelWarmTimer();
    _stopStatTimer();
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
    final version = _asInt(message['v']);
    if (positionMs == null) return;
    final current = _songs.current;
    if (version != null && current != null && version != current.version) {
      return;
    }
    final path = current?.path;
    if (path == null || path.isEmpty) return;

    final at = _asInt(message['at']);
    _cancelStartTimer();
    _cancelWarmTimer();
    try {
      final player = await _ensureLoadedPlayer(path);
      _seeking = true;
      await player.pause();
      await player.seek(
        Duration(milliseconds: positionMs < 0 ? 0 : positionMs),
      );
      _seeking = false;
      if (at != null) {
        await clock.waitForFirstSample();
        if (commandId != _playbackCommandId ||
            _leaving ||
            _disposed ||
            !clock.hasSample) {
          return;
        }
        await _schedulePlayback(
          player: player,
          startAtHostMs: at,
          positionMs: positionMs,
          commandId: commandId,
        );
      } else {
        _status = GuestStatus.paused;
        _notify();
      }
    } catch (error) {
      _seeking = false;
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
    // Never correct during a start, seek, or warm pre-roll.
    if (_startTimer != null ||
        _warmStartTimer != null ||
        _pendingUnmuteTimer != null ||
        _pendingWarmStartTimer != null ||
        _seeking) {
      return;
    }

    final expectedMs = expectedPositionMsFor(
      hostMs: hostMs,
      hostPositionMs: positionMs,
      localNowMs: _nowMs,
      offsetMs: clock.offsetMs,
      trimMs: _delayTrimMs,
    );
    final actualMs = player.position.inMilliseconds;
    final driftMs = actualMs - expectedMs;
    _driftMs = driftMs;
    _debug('drift=${driftMs}ms');

    final decision = _driftController.evaluate(
      driftMs: driftMs,
      canChangeSpeed: _speedResetTimer == null,
      smoothThresholdMs: PartySyncProtocol.driftThresholdMs,
      seekThresholdMs: PartySyncProtocol.driftSeekThresholdMs,
    );
    switch (decision.type) {
      case DriftActionType.none:
        return;
      case DriftActionType.smooth:
        await player.setSpeed(decision.speed);
        _speedResetTimer?.cancel();
        _speedResetTimer = Timer(const Duration(seconds: 2), () {
          _speedResetTimer = null;
          unawaited(player.setSpeed(1.0));
        });
        _debug('speed=${decision.speed.toStringAsFixed(3)}');
      case DriftActionType.seek:
        _speedResetTimer?.cancel();
        _speedResetTimer = null;
        _seeking = true;
        await player.setSpeed(1.0);
        await player.seek(
          Duration(milliseconds: expectedMs < 0 ? 0 : expectedMs),
        );
        _seeking = false;
        _debug('seek to=${expectedMs}ms');
    }
    _notify();
  }

  /// Host is not playing: park this device at the current position.
  Future<void> _handleStateMessage(Map<String, dynamic> message) async {
    final commandId = ++_playbackCommandId;
    final positionMs = _asInt(message['pos']);
    final version = _asInt(message['v']);
    final current = _songs.current;
    if (positionMs == null || current == null) return;
    if (version != null && version != current.version) return;
    final path = current.path;
    if (path.isEmpty) return;

    _cancelStartTimer();
    _cancelWarmTimer();
    try {
      final player = await _ensureLoadedPlayer(path);
      _seeking = true;
      await player.pause();
      await player.seek(
        Duration(milliseconds: positionMs < 0 ? 0 : positionMs),
      );
      _seeking = false;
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
          await _schedulePlayback(
            player: player,
            startAtHostMs: at,
            positionMs: positionMs,
            commandId: commandId,
          );
          return;
        }
      }
      _status = GuestStatus.paused;
      _stopStatTimer();
      _notify();
    } catch (error) {
      _seeking = false;
      _errorMessage = 'Could not sync the playback position: $error';
      _notify();
    }
  }

  Future<void> _handleCancelPending(Map<String, dynamic> message) async {
    final pending = _songs.pending;
    if (pending == null) return;
    final version = _asInt(message['v']);
    if (version != null && version != pending.version) return;
    _pendingDownloadId++;
    _pendingWarmStartTimer?.cancel();
    _pendingWarmStartTimer = null;
    _pendingUnmuteTimer?.cancel();
    _pendingUnmuteTimer = null;
    try {
      await _pendingPlayer?.pause();
      await _pendingPlayer?.setVolume(0);
    } catch (_) {
      // Nothing staged.
    }
    _songs.cancelPending();
    _pendingDownloadProgress = 0;
    _stagedReadySent = false;
    _notify();
  }

  Future<void> _handleCalibrateMessage(Map<String, dynamic> message) async {
    final at = _asInt(message['at']);
    final clicks = _asInt(message['clicks']) ?? ClickTrack.calibrationClicks;
    if (at == null) return;
    await _calibrate(at: at, clicks: clicks);
  }

  void _handleTestBeatMessage() {
    if (_errorMessage != null) {
      _errorMessage = null;
      _notify();
    }
  }

  Future<void> _calibrate({required int at, required int clicks}) async {
    await _dismissSpeakerHint();
    final previousTrim = _delayTrimMs;
    final recorder = _micRecorder ??= MicRecorder();
    try {
      final directory = await getTemporaryDirectory();
      final path =
          '${directory.path}${Platform.pathSeparator}party_sync_calibration_${clock.nowMs()}.wav';
      final started = await recorder.start(path);
      if (!started) {
        _errorMessage =
            'Microphone permission is needed to calibrate. Your saved delay was kept.';
        _routeChanged = true;
        _notify();
        return;
      }

      final localAt = localStartMsFor(
        startAtHostMs: at,
        offsetMs: clock.offsetMs,
        trimMs: 0,
      );
      final waitMs = localAt - _nowMs;
      _calibrationTimer?.cancel();
      _calibrationStopTimer?.cancel();
      _calibrationTimer = Timer(
        Duration(milliseconds: waitMs > 0 ? waitMs : 0),
        () {
          _calibrationTimer = null;
          final stopAfter = Duration(
            milliseconds: clicks * ClickTrack.spacingMs + 800,
          );
          _calibrationStopTimer = Timer(stopAfter, () async {
            _calibrationStopTimer = null;
            final recording = await recorder.stop();
            if (recording == null) {
              _calibrationFailed(previousTrim);
              return;
            }
            final expected = List<int>.generate(
              clicks,
              (index) => index * ClickTrack.spacingMs,
            );
            final delay = ClickAnalysis.delayMs(
              recordingPath: recording,
              expectedOffsetsMs: expected,
            );
            if (delay == null) {
              _calibrationFailed(previousTrim);
              return;
            }
            final clamped = delay
                .toDouble()
                .clamp(
                  PartySyncProtocol.minTrimMs,
                  PartySyncProtocol.maxTrimMs,
                )
                .toDouble();
            await setDelayTrim(clamped, persist: true);
            _routeChanged = false;
            _errorMessage = null;
            _notify();
          });
        },
      );
    } catch (error) {
      await recorder.cancel();
      _calibrationFailed(previousTrim, error: error);
    }
  }

  void _calibrationFailed(double previousTrim, {Object? error}) {
    _delayTrimMs = previousTrim;
    _routeChanged = true;
    _errorMessage =
        'Calibration needs at least 5 clear clicks. Your saved delay was kept.';
    if (error != null) _errorMessage = 'Calibration failed: $error. Your saved delay was kept.';
    _notify();
  }

  /// Asks the host to play a calibration beat for this device only.
  Future<void> calibrateThisDevice() async {
    await _dismissSpeakerHint();
    if (_socket == null) {
      _errorMessage = 'Connect to a room before calibrating.';
      _notify();
      return;
    }
    _send(<String, Object?>{
      't': 'calibrateRequest',
      'seq': ++_outgoingSeq,
      'v': _songs.current?.version,
    });
  }

  Future<void> _dismissSpeakerHint() async {
    if (_speakerHintShown) return;
    _speakerHintShown = true;
    _notify();
    try {
      await _prefs.setBool(_speakerHintKey, true);
    } catch (_) {
      // The hint is a one-time convenience only.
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

  Future<AudioPlayer> _ensurePendingPlayer(String path) async {
    final player = _pendingPlayer ??= AudioPlayer();
    if (_pendingLoadedPath != path) {
      await player.setFilePath(path);
      _pendingLoadedPath = path;
    }
    await player.setVolume(0);
    return player;
  }

  Future<void> _preparePlayer(String path) async {
    try {
      final player = await _ensureLoadedPlayer(path);
      await player.setVolume(_muted ? 0 : _volume);
    } catch (error) {
      _errorMessage = 'The downloaded song could not be opened: $error';
      _notify();
    }
  }

  void _applyMasterVolume(Map<String, dynamic> message) {
    final value = message['v'];
    if (value is! num) return;
    unawaited(_applySystemVolume(value.toDouble().clamp(0.0, 1.0)));
  }

  Future<void> _applySystemVolume(double value) async {
    try {
      await VolumeController.instance.setVolume(value);
    } catch (error) {
      _errorMessage = 'Could not change the system volume: $error';
      _notify();
    }
  }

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
    _bindCurrentPlayer(player);
    return player;
  }

  void _bindCurrentPlayer(AudioPlayer player) {
    unawaited(_playerStateSubscription?.cancel() ?? Future<void>.value());
    _playerStateSubscription = player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed &&
          _status == GuestStatus.playing) {
        _cancelStartTimer();
        _cancelWarmTimer();
        _status = GuestStatus.ready;
        _stopStatTimer();
        unawaited(_setWakelock(false));
        _notify();
      }
    });
  }

  void _startStatTimer() {
    _statTimer?.cancel();
    _statTimer = Timer.periodic(PartySyncProtocol.statInterval, (_) {
      if (_status != GuestStatus.playing) return;
      _send(<String, Object?>{'t': 'stat', 'drift': _driftMs});
    });
  }

  void _stopStatTimer() {
    _statTimer?.cancel();
    _statTimer = null;
  }

  void _startRouteTimer() {
    _routeTimer?.cancel();
    _routeTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_refreshRoute(remeasure: true));
    });
  }

  Future<void> _refreshRoute({required bool remeasure}) async {
    var route = 'default';
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        route = await _routeChannel.invokeMethod<String>('currentRoute') ??
            'default';
      }
    } catch (_) {
      // Route detection is a nice-to-have; 'default' still has its own trim.
    }
    final key = '$_deviceName|$route';
    if (key == _routeKey) return;
    final hadRoute = _routeKey.isNotEmpty;
    _routeKey = key;
    _outputRoute = route;
    if (hadRoute) {
      _routeChanged = true;
      await _loadTrimForRoute();
      if (remeasure) _remeasureClock();
    } else {
      await _loadTrimForRoute();
    }
    _notify();
  }

  void _remeasureClock() {
    if (_leaving || _disposed || _socket == null) return;
    clock.stop(keepSample: false);
    clock.reset();
    clock.start((localMs) {
      _send(<String, Object?>{'t': 'ping', 'c': localMs});
    });
    _debug('clock re-measured after route/network change');
  }

  void _onSocketClosed() {
    _playbackCommandId++;
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    clock.stop();
    unawaited(_socketSubscription?.cancel() ?? Future<void>.value());
    _socketSubscription = null;
    _socket = null;

    if (_leaving || _disposed) return;
    if (_reconnectingForPending) {
      // The current song (and its start timer) must keep running while the
      // next song's download is retried.
      _scheduleReconnect();
      return;
    }
    _cancelStartTimer();
    _cancelWarmTimer();
    unawaited(_pauseForDisconnect());
    _status = GuestStatus.disconnected;
    _notify();
    _scheduleReconnect();
  }

  void _reconnectForPending() {
    if (_leaving || _disposed) return;
    _reconnectingForPending = true;
    clock.stop(keepSample: false);
    final subscription = _socketSubscription;
    _socketSubscription = null;
    unawaited(subscription?.cancel() ?? Future<void>.value());
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        unawaited(socket.close());
      } catch (_) {
        // Already closed.
      }
    }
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
      _cachedVersion = await _prefs.getInt(_cacheVersionKey);
      _cachedPath = await _prefs.getString(_cachePathKey);
      _cachedName = await _prefs.getString(_cacheNameKey);
    } catch (_) {
      // Ignore - a missing cache just means a fresh download.
    }
    try {
      _speakerHintShown =
          await _prefs.getBool(_speakerHintKey) ?? false;
    } catch (_) {
      // One-time hint is optional.
    }
  }

  String _trimKey() {
    return _routeKey.isEmpty ? _delayTrimKey : '${_delayTrimKey}_$_routeKey';
  }

  Future<void> _loadTrimForRoute() async {
    try {
      var trim = await _prefs.getDouble(_trimKey());
      trim ??= await _prefs.getDouble(_delayTrimKey);
      if (trim != null) {
        _delayTrimMs = trim
            .clamp(
              PartySyncProtocol.minTrimMs,
              PartySyncProtocol.maxTrimMs,
            )
            .toDouble();
        _notify();
      }
    } catch (_) {
      // Preferences are optional; the slider still works for this session.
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

  /// Delay trim in milliseconds, clamped to +/-1000 ms in 5 ms steps.
  /// Persisted per device and audio route when [persist] is true.
  Future<void> setDelayTrim(double value, {bool persist = false}) async {
    final step = PartySyncProtocol.trimStepMs;
    final clamped = (value / step).round() * step;
    final bounded = clamped
        .clamp(
          PartySyncProtocol.minTrimMs,
          PartySyncProtocol.maxTrimMs,
        )
        .toDouble();
    if (_delayTrimMs == bounded && !persist) return;
    _delayTrimMs = bounded;
    _notify();
    if (persist) {
      try {
        await _prefs.setDouble(_trimKey(), bounded);
      } catch (error) {
        _errorMessage = 'Could not save the delay trim: $error';
        _notify();
      }
    }
  }

  void toggleDebugSync() {
    _debugSync = !_debugSync;
    if (!_debugSync) _debugLog.clear();
    _notify();
  }

  void _debug(String message) {
    if (!_debugSync) return;
    _debugLog.add('${_nowMs} ms: $message');
    if (_debugLog.length > 100) _debugLog.removeAt(0);
    _notify();
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  void _cancelStartTimer() {
    _startTimer?.cancel();
    _startTimer = null;
  }

  void _cancelWarmTimer() {
    _warmStartTimer?.cancel();
    _warmStartTimer = null;
  }

  void _cancelAllTimers() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    _cancelStartTimer();
    _cancelWarmTimer();
    _pendingWarmStartTimer?.cancel();
    _pendingWarmStartTimer = null;
    _pendingUnmuteTimer?.cancel();
    _pendingUnmuteTimer = null;
    _stopStatTimer();
    _routeTimer?.cancel();
    _routeTimer = null;
    _calibrationTimer?.cancel();
    _calibrationTimer = null;
    _calibrationStopTimer?.cancel();
    _calibrationStopTimer = null;
    _speedResetTimer?.cancel();
    _speedResetTimer = null;
  }

  /// Closes the connection and stops playback. Safe to call repeatedly.
  Future<void> leave() async {
    if (_leaving && _disposed) return;
    _leaving = true;
    _playbackCommandId++;
    _downloadId++;
    _pendingDownloadId++;
    _cancelAllTimers();
    _reconnectingForPending = false;
    clock.stop();

    await _closeSocket();

    await _stopMic();
    await _disposePlayer(_player);
    _player = null;
    await _disposePlayer(_pendingPlayer);
    _pendingPlayer = null;
    await _playerStateSubscription?.cancel();
    _playerStateSubscription = null;

    _httpClient?.close(force: true);
    _httpClient = null;

    _status = GuestStatus.disconnected;
    _room = null;
    _songs.clear();
    _downloadProgress = 0;
    _pendingDownloadProgress = 0;
    _stagedReadySent = false;
    _loadedPath = null;
    _pendingLoadedPath = null;
    _errorMessage = null;
    await _setWakelock(false);
    unawaited(BackgroundPlayback.stop());
    _notify();
  }

  /// Compatibility alias used when a room is stopped rather than left.
  Future<void> stop() => leave();

  Future<void> _stopMic() async {
    final recorder = _micRecorder;
    _micRecorder = null;
    if (recorder == null) return;
    try {
      await recorder.cancel();
    } catch (_) {
      // Nothing recording.
    }
    recorder.dispose();
  }

  Future<void> _disposePlayer(AudioPlayer? player) async {
    if (player == null) return;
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Screen off/background can freeze timers; re-measure before playing on.
      _remeasureClock();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposed = true;
    _leaving = true;
    _cancelAllTimers();
    _songs.clear();
    _debugLog.clear();
    clock.stop();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      unawaited(socket.close());
    }
    final player = _player;
    _player = null;
    final pending = _pendingPlayer;
    _pendingPlayer = null;
    unawaited(_disposePlayer(player));
    unawaited(_disposePlayer(pending));
    unawaited(_playerStateSubscription?.cancel() ?? Future<void>.value());
    _playerStateSubscription = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    final recorder = _micRecorder;
    _micRecorder = null;
    recorder?.dispose();
    unawaited(_setWakelock(false));
    unawaited(BackgroundPlayback.stop());
    super.dispose();
  }
}

class _DownloadAborted implements Exception {
  const _DownloadAborted();
}
