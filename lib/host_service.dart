import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'audio_calibration.dart';
import 'background_playback.dart';
import 'discovery.dart';
import 'models.dart';
import 'sync_logic.dart';

/// Host side of a party room.
///
/// Owns the HTTP/WebSocket server (`/ws`, `/song`), the UDP beacon, the list
/// of connected guests and the local audio player. Every state change is
/// pushed to the UI through [ChangeNotifier].
///
/// A second [AudioPlayer] holds a staged song so picking a new file never
/// interrupts the song that is already playing. All scheduling uses a single
/// monotonic stopwatch.
class HostService extends ChangeNotifier {
  final Map<String, _ConnectedGuest> _guests = <String, _ConnectedGuest>{};
  final StagedSongState<TrackInfo> _songs = StagedSongState<TrackInfo>();
  final Stopwatch _monotonic = Stopwatch()..start();

  HttpServer? _server;
  RoomAdvertiser? _advertiser;
  AudioPlayer? _player;
  AudioPlayer? _pendingPlayer;
  AudioPlayer? _effectPlayer;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  Timer? _scheduledStartTimer;
  Timer? _warmStartTimer;
  Timer? _pendingWarmStartTimer;
  Timer? _pendingUnmuteTimer;
  Timer? _effectWarmTimer;
  Timer? _effectUnmuteTimer;
  Timer? _syncTimer;
  Timer? _statWatchTimer;
  Timer? _networkTimer;
  int? _scheduledStartAtMs;
  int? _scheduledStartPosMs;
  int _syncStartedAtMs = 0;
  int _commandSeq = 0;
  int _lastVersionMs = 0;
  int? _currentSongSeq;
  int? _pendingSongSeq;

  String _roomName = 'Party Room';
  String _hostName = 'Host';
  String? _localIp;
  String? _errorMessage;
  Duration? _duration;
  Duration _position = Duration.zero;
  bool _isPlaying = false;
  bool _isRunning = false;
  bool _completed = false;
  double _masterVolume = 0.8;
  int _nextGuestId = 1;
  bool _disposed = false;

  int _nowMs() => _monotonic.elapsedMilliseconds;

  String get roomName => _roomName;
  String get hostName => _hostName;
  String? get localIp => _localIp;
  String? get errorMessage => _errorMessage;
  TrackInfo? get track => _songs.current;

  /// The staged song. It is downloadable by guests but is not audible until
  /// [startPending] is called.
  TrackInfo? get pendingTrack => _songs.pending;
  bool get hasTrack => _songs.current != null;
  bool get hasPending => _songs.hasPending;
  int get pendingReadyCount => _songs.pendingReadyCount(_guests.keys);
  bool get canStartPending => _songs.canStartPending(_guests.keys);
  Duration? get duration => _duration;
  Duration get position => _position;
  bool get isPlaying => _isPlaying;
  bool get isRunning => _isRunning;
  bool get hasLocalNetwork => _localIp != null;
  double get masterVolume => _masterVolume;

  List<PeerDevice> get devices {
    return _guests.values
        .map(
          (guest) => PeerDevice(
            id: guest.id,
            name: guest.displayName,
            remoteAddress: guest.remoteAddress,
            ready: guest.ready,
            pendingReady:
                _pendingSongSeq != null && _songs.hasPendingFor(guest.id),
            volume: guest.volume,
            muted: guest.muted,
            driftMs: guest.driftMs,
            lastSeenMs: guest.lastSeenMs,
          ),
        )
        .toList(growable: false);
  }

  int get readyCount => _guests.values.where((guest) => guest.ready).length;

  /// Starts serving the room. Errors are surfaced through [errorMessage]
  /// instead of throwing so the UI can always show a clear message.
  Future<void> start({
    required String roomName,
    required String hostName,
  }) async {
    if (_disposed || _isRunning) return;

    _roomName = PartySyncProtocol.sanitizeToken(roomName).isEmpty
        ? 'Party Room'
        : PartySyncProtocol.sanitizeToken(roomName);
    _hostName = PartySyncProtocol.sanitizeToken(hostName).isEmpty
        ? 'Host'
        : PartySyncProtocol.sanitizeToken(hostName);
    _errorMessage = null;

    try {
      final server = await HttpServer.bind(
        InternetAddress.anyIPv4,
        PartySyncProtocol.httpPort,
      );
      server.autoCompress = false;
      _server = server;
      server.listen(
        (request) => unawaited(_handleRequest(request)),
        onError: (Object error) => _setError('Server error: $error'),
      );

      final advertiser = RoomAdvertiser(
        roomName: _roomName,
        hostName: _hostName,
      );
      _advertiser = advertiser;
      await advertiser.start();
      if (advertiser.errorMessage != null) {
        _errorMessage = advertiser.errorMessage;
      }

      _localIp = await _findLocalIp();
      await _loadSystemVolume();
      _isRunning = true;
      unawaited(BackgroundPlayback.start());
      _networkTimer?.cancel();
      _networkTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => unawaited(_refreshNetwork()),
      );
      _statWatchTimer?.cancel();
      _statWatchTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        _watchGuestHealth();
      });
      _notify();
    } catch (error) {
      _isRunning = false;
      _advertiser?.stop();
      _advertiser = null;
      final server = _server;
      _server = null;
      if (server != null) {
        try {
          await server.close(force: true);
        } catch (_) {
          // Already closed.
        }
      }
      _setError(
        'Could not start the room on port ${PartySyncProtocol.httpPort}. '
        'Close any app that is already using that port and try again. '
        'Details: $error',
      );
    }
  }

  Future<String?> _findLocalIp() async {
    final addresses = <String>[];
    try {
      final wifiIp = await NetworkInfo().getWifiIP();
      if (wifiIp != null && wifiIp.isNotEmpty) addresses.add(wifiIp);
    } catch (_) {
      // No Wi-Fi plugin support (e.g. Ethernet-only desktop): try interfaces.
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) addresses.add(address.address);
        }
      }
    } catch (_) {
      // Leave the address unknown; it is only informational.
    }
    for (final address in addresses) {
      if (_isPrivateIpv4(address)) return address;
    }
    return addresses.isEmpty ? null : addresses.first;
  }

  bool _isPrivateIpv4(String address) {
    final octets = address.split('.').map(int.tryParse).toList();
    if (octets.length != 4 || octets.any((octet) => octet == null)) {
      return false;
    }
    final first = octets[0]!;
    final second = octets[1]!;
    return first == 10 ||
        (first == 192 && second == 168) ||
        (first == 172 && second >= 16 && second <= 31);
  }

  Future<void> _loadSystemVolume() async {
    try {
      final volume = await VolumeController.instance.getVolume();
      _masterVolume = volume.clamp(0.0, 1.0).toDouble();
    } catch (_) {
      // Not every platform/desktop session can report the system volume.
    }
  }

  Future<void> _refreshNetwork() async {
    if (_disposed || !_isRunning) return;
    final ip = await _findLocalIp();
    if (ip == _localIp) return;
    _localIp = ip;
    _notify();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/ws') {
        await _handleWebSocket(request);
      } else if (path == '/song') {
        await _serveSong(request);
      } else {
        request.response.statusCode = HttpStatus.notFound;
        request.response.write('Party Sync: unknown path $path');
        await request.response.close();
      }
    } catch (error) {
      _setError('Request error: $error');
      try {
        await request.response.close();
      } catch (_) {
        // The response may already be closed.
      }
    }
  }

  Future<void> _handleWebSocket(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('Party Sync: expected a WebSocket upgrade.');
      await request.response.close();
      return;
    }
    final socket = await WebSocketTransformer.upgrade(request);
    _registerGuest(socket, request);
  }

  void _registerGuest(WebSocket socket, HttpRequest request) {
    final id = 'guest-${_nextGuestId++}';
    final remoteAddress =
        request.connectionInfo?.remoteAddress.address ?? 'unknown address';
    final guest = _ConnectedGuest(
      id: id,
      socket: socket,
      remoteAddress: remoteAddress,
      volume: 1.0,
    );
    _guests[id] = guest;

    socket.listen(
      (dynamic data) => _onGuestMessage(guest, data),
      onDone: () => _removeGuest(guest.id),
      onError: (Object error) {
        _setError('Connection from $remoteAddress failed: $error');
        _removeGuest(guest.id);
      },
      cancelOnError: true,
    );

    _sendPlaybackState(guest);
    _sendTo(guest, <String, Object?>{'t': 'vol', 'v': _masterVolume});
    _sendTo(guest, <String, Object?>{
      't': 'devvol',
      'id': guest.id,
      'v': guest.muted ? 0.0 : guest.volume,
    });
    _notify();
  }

  void _onGuestMessage(_ConnectedGuest guest, dynamic data) {
    if (data is! String) return;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) return;
      final message = decoded.cast<String, dynamic>();
      final type = message['t'];
      guest.lastSeenMs = _nowMs();

      if (type == 'hello') {
        final name = message['name'];
        if (name is String) {
          guest.name = PartySyncProtocol.sanitizeToken(name);
          _notify();
        }
      } else if (type == 'ping') {
        final clientMs = _asInt(message['c']);
        if (clientMs != null) {
          _sendTo(guest, <String, Object?>{
            't': 'pong',
            'c': clientMs,
            's': _nowMs(),
          });
        }
      } else if (type == 'ready') {
        final version = _asInt(message['v']);
        final seq = _asInt(message['seq']);
        final current = _songs.current;
        final pending = _songs.pending;
        if (version != null && current != null && version == current.version) {
          if (seq == null ||
              _currentSongSeq == null ||
              seq >= _currentSongSeq) {
            guest.ready = true;
            _sendTransportState(guest);
          }
        } else if (version != null &&
            pending != null &&
            version == pending.version) {
          if (seq == null || _pendingSongSeq == null || seq >= _pendingSongSeq) {
            _songs.markPendingReady(guest.id);
          }
        }
        _notify();
      } else if (type == 'stat') {
        final drift = _asInt(message['drift']);
        if (drift != null) _updateGuestHealth(guest, drift);
      } else if (type == 'calibrateRequest') {
        unawaited(calibrateDevice(guest.id));
      }
    } on FormatException {
      _setError('Ignored a malformed message from ${guest.displayName}.');
    } catch (error) {
      _setError(
        'Could not handle a message from ${guest.displayName}: $error',
      );
    }
  }

  void _updateGuestHealth(_ConnectedGuest guest, int driftMs) {
    guest.driftMs = driftMs;
    guest.lastSeenMs = _nowMs();
    if (driftMs.abs() > PartySyncProtocol.driftRedMs) {
      guest.redSinceMs ??= _nowMs();
    } else {
      guest.redSinceMs = null;
    }
    _notify();
  }

  void _watchGuestHealth() {
    for (final guest in _guests.values.toList(growable: false)) {
      final redSince = guest.redSinceMs;
      if (redSince == null) continue;
      if (_nowMs() - redSince <
          PartySyncProtocol.driftRedResyncAfter.inMilliseconds) {
        continue;
      }
      guest.redSinceMs = null;
      unawaited(resyncDevice(guest.id));
    }
  }

  int _nextSeq() => ++_commandSeq;

  int _nextVersion() {
    final now = _nowMs();
    _lastVersionMs = now > _lastVersionMs ? now : _lastVersionMs + 1;
    return _lastVersionMs;
  }

  void _sendTo(_ConnectedGuest guest, Map<String, Object?> message) {
    try {
      guest.socket.add(jsonEncode(message));
    } catch (error) {
      _setError('Could not message ${guest.displayName}: $error');
      _removeGuest(guest.id);
    }
  }

  void _broadcast(Map<String, Object?> message) {
    for (final guest in _guests.values.toList(growable: false)) {
      _sendTo(guest, message);
    }
  }

  /// Sends the current song plus its transport state to one guest.
  void _sendPlaybackState(_ConnectedGuest guest) {
    final track = _songs.current;
    if (track == null) return;
    final seq = _nextSeq();
    _currentSongSeq = seq;
    _sendTo(guest, <String, Object?>{
      't': 'song',
      'name': track.name,
      'v': track.version,
      'size': track.size,
      'seq': seq,
    });
    _sendTransportState(guest, seq: _nextSeq(), version: track.version);

    final pending = _songs.pending;
    if (pending != null) {
      final pendingSeq = _nextSeq();
      _pendingSongSeq = pendingSeq;
      _sendTo(guest, <String, Object?>{
        't': 'song',
        'name': pending.name,
        'v': pending.version,
        'size': pending.size,
        'pending': true,
        'seq': pendingSeq,
      });
    }
  }

  /// Sends only the transport state, used after the guest reports `ready` so
  /// it is not asked to download the same song again.
  void _sendTransportState(
    _ConnectedGuest guest, {
    int? seq,
    int? version,
  }) {
    final track = _songs.current;
    if (track == null) return;
    final commandSeq = seq ?? _nextSeq();
    final message = <String, Object?>{
      'v': version ?? track.version,
      'seq': commandSeq,
    };
    final position = _player?.position ?? _position;
    if (!_isPlaying) {
      message
        ..['t'] = 'state'
        ..['playing'] = false
        ..['pos'] = position.inMilliseconds;
      _sendTo(guest, message);
      return;
    }

    final leadInMs = PartySyncProtocol.playLeadIn.inMilliseconds;
    final pendingAt = _scheduledStartAtMs;
    final pendingPos = _scheduledStartPosMs;
    final int startAt;
    final int startPos;
    if (pendingAt != null && pendingPos != null && pendingAt > _nowMs()) {
      startAt = pendingAt;
      startPos = pendingPos;
    } else {
      startAt = _nowMs() + leadInMs;
      startPos = position.inMilliseconds + leadInMs;
    }
    message
      ..['t'] = 'play'
      ..['at'] = startAt
      ..['pos'] = startPos;
    _sendTo(guest, message);
  }

  void _removeGuest(String id) {
    final guest = _guests.remove(id);
    if (guest == null) return;
    _songs.removeDevice(id);
    _notify();
  }

  /// Closes that guest's socket and forgets the device.
  void kickDevice(String deviceId) {
    final guest = _guests.remove(deviceId);
    if (guest == null) return;
    _songs.removeDevice(deviceId);
    try {
      unawaited(
        guest.socket.close(
          WebSocketStatus.normalClosure,
          PartySyncProtocol.kickedCloseReason,
        ),
      );
    } catch (_) {
      // The socket may already be dead.
    }
    _notify();
  }

  Future<void> _serveSong(HttpRequest request) async {
    final requestedVersion = _asInt(request.uri.queryParameters['v']);
    TrackInfo? track;
    if (requestedVersion != null) {
      if (requestedVersion == _songs.pending?.version) {
        track = _songs.pending;
      } else if (requestedVersion == _songs.current?.version) {
        track = _songs.current;
      }
    } else {
      track = _songs.current;
    }
    if (track == null || track.path.isEmpty) {
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('Party Sync: that song is no longer available.');
      await request.response.close();
      return;
    }

    final file = File(track.path);
    if (!await file.exists()) {
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('Party Sync: the song file is no longer available.');
      await request.response.close();
      return;
    }

    final response = request.response;
    try {
      response.headers.contentType = _contentTypeFor(track.name);
      response.contentLength = await file.length();
      await response.addStream(file.openRead());
      await response.close();
    } catch (error) {
      _setError('Could not send the song to a guest: $error');
      try {
        await response.close();
      } catch (_) {
        // Ignore double-close.
      }
    }
  }

  ContentType _contentTypeFor(String fileName) {
    final dot = fileName.lastIndexOf('.');
    final extension = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
    return switch (extension) {
      'mp3' => ContentType('audio', 'mpeg'),
      'm4a' || 'mp4' => ContentType('audio', 'mp4'),
      'aac' => ContentType('audio', 'aac'),
      'wav' => ContentType('audio', 'wav'),
      'flac' => ContentType('audio', 'flac'),
      'ogg' || 'opus' => ContentType('audio', 'ogg'),
      _ => ContentType('application', 'octet-stream'),
    };
  }

  /// Lets the host pick an audio file.
  ///
  /// The first song loads immediately. Every later song is staged: guests
  /// download it in the background while the current song keeps playing.
  Future<void> pickSong() async {
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: 'Pick a song',
        type: FileType.audio,
      );
      if (picked == null) return;

      final path = picked.path;
      if (path == null || path.isEmpty) {
        _setError('That file cannot be read from local storage.');
        return;
      }

      final file = File(path);
      final size = await picked.length() ?? await file.length();
      final track = TrackInfo(
        name: picked.name,
        path: file.path,
        version: _nextVersion(),
        size: size,
      );
      _errorMessage = null;

      if (_songs.current == null) {
        _songs.setCurrent(track);
        _position = Duration.zero;
        _duration = null;
        _isPlaying = false;
        _completed = false;
        _cancelPlaybackTimers();
        await _setWakelock(false);
        for (final guest in _guests.values) {
          guest.ready = false;
        }
        try {
          final player = _ensurePlayer();
          _duration = await player.setFilePath(file.path);
          await player.setVolume(1.0);
        } catch (error) {
          _setError('The song could not be opened on this device: $error');
        }
        final seq = _nextSeq();
        _currentSongSeq = seq;
        _broadcast(<String, Object?>{
          't': 'song',
          'name': track.name,
          'v': track.version,
          'size': track.size,
          'seq': seq,
        });
      } else {
        _songs.stage(track);
        final seq = _nextSeq();
        _pendingSongSeq = seq;
        unawaited(_preparePendingPlayer(track));
        _broadcast(<String, Object?>{
          't': 'song',
          'name': track.name,
          'v': track.version,
          'size': track.size,
          'pending': true,
          'seq': seq,
        });
      }
      _notify();
    } catch (error) {
      _setError('Could not pick a song: $error');
    }
  }

  Future<void> _preparePendingPlayer(TrackInfo track) async {
    try {
      final player = _pendingPlayer ??= AudioPlayer();
      await player.stop();
      await player.setFilePath(track.path);
      await player.seek(Duration.zero);
      await player.setVolume(0);
    } catch (error) {
      _setError('The next song could not be opened here: $error');
    }
  }

  /// Drops the staged song. The current song is never touched.
  Future<void> cancelPending() async {
    final pending = _songs.pending;
    if (pending == null) return;
    final seq = _nextSeq();
    _songs.cancelPending();
    _pendingSongSeq = null;
    _pendingWarmStartTimer?.cancel();
    _pendingWarmStartTimer = null;
    _pendingUnmuteTimer?.cancel();
    _pendingUnmuteTimer = null;
    try {
      await _pendingPlayer?.stop();
      await _pendingPlayer?.setVolume(0);
    } catch (_) {
      // Nothing to stop.
    }
    _broadcast(<String, Object?>{
      't': 'cancelPending',
      'v': pending.version,
      'seq': seq,
    });
    _notify();
  }

  /// Switches every device to the staged song at one shared instant.
  Future<void> startPending() async {
    final next = _songs.pending;
    if (next == null || !canStartPending) return;

    final startAtMs = _nowMs() + PartySyncProtocol.playLeadIn.inMilliseconds;
    final seq = _nextSeq();
    _scheduledStartAtMs = startAtMs;
    _scheduledStartPosMs = 0;
    _songs.promotePending();
    _pendingSongSeq = null;
    _currentSongSeq = seq;

    _broadcast(<String, Object?>{
      't': 'play',
      'at': startAtMs,
      'pos': 0,
      'v': next.version,
      'seq': seq,
    });

    final pendingPlayer = _pendingPlayer;
    if (pendingPlayer == null) {
      _setError('The next song is not ready on this device.');
      return;
    }

    _pendingWarmStartTimer?.cancel();
    _pendingUnmuteTimer?.cancel();
    try {
      await pendingPlayer.seek(Duration.zero);
      await pendingPlayer.setVolume(0);
      final warmDelayMs =
          startAtMs - PartySyncProtocol.warmStartLead.inMilliseconds - _nowMs();
      _pendingWarmStartTimer = Timer(
        Duration(milliseconds: warmDelayMs > 0 ? warmDelayMs : 0),
        () {
          _pendingWarmStartTimer = null;
          unawaited(
            pendingPlayer.play().catchError((Object error) {
              _setError('Playback failed: $error');
            }),
          );
        },
      );
      final unmuteDelayMs = startAtMs - _nowMs();
      _pendingUnmuteTimer = Timer(
        Duration(milliseconds: unmuteDelayMs > 0 ? unmuteDelayMs : 0),
        () {
          _pendingUnmuteTimer = null;
          unawaited(_finishPendingStart(pendingPlayer));
        },
      );
    } catch (error) {
      _setError('Could not start the next song: $error');
    }

    _position = Duration.zero;
    _isPlaying = true;
    _completed = false;
    _notify();
  }

  Future<void> _finishPendingStart(AudioPlayer nextPlayer) async {
    try {
      await nextPlayer.setVolume(1.0);
      final previous = _player;
      _player = nextPlayer;
      _pendingPlayer = previous;
      if (previous != null) {
        await previous.pause();
        await previous.seek(Duration.zero);
        await previous.setVolume(0);
      }
      _bindCurrentPlayer(nextPlayer);
      _duration = await nextPlayer.duration;
      _position = Duration.zero;
      _scheduledStartAtMs = null;
      _scheduledStartPosMs = null;
      unawaited(_setWakelock(true));
      _startSyncBroadcast();
    } catch (error) {
      _setError('Could not finish the song change: $error');
    }
    _notify();
  }

  Future<void> play() => _schedulePlayback(position: _position);

  Future<void> resume() => _schedulePlayback(position: _position);

  Future<void> restart() => _schedulePlayback(position: Duration.zero);

  /// Seeks every device to [position] and starts playback at a shared instant
  /// on the host's monotonic clock, [PartySyncProtocol.playLeadIn] from now.
  Future<void> _schedulePlayback({required Duration position}) async {
    final track = _songs.current;
    if (track == null) {
      _setError('Pick a song before pressing play.');
      return;
    }

    var target = position;
    if (target < Duration.zero) target = Duration.zero;
    final duration = _duration;
    if (duration != null && target > duration) target = duration;
    if (_completed ||
        (duration != null &&
            duration > const Duration(milliseconds: 100) &&
            target >= duration - const Duration(milliseconds: 100))) {
      target = Duration.zero;
    }

    try {
      _cancelPlaybackTimers();
      final player = _ensurePlayer();
      await player.pause();
      await player.seek(target);
      // Muted pre-roll: the decoder runs early, but nothing is audible until
      // the shared start instant.
      await player.setVolume(0);
      _completed = false;

      final startAtMs =
          _nowMs() + PartySyncProtocol.playLeadIn.inMilliseconds;
      final seq = _nextSeq();

      _position = target;
      _isPlaying = true;
      _broadcast(<String, Object?>{
        't': 'play',
        'at': startAtMs,
        'pos': target.inMilliseconds,
        'v': track.version,
        'seq': seq,
      });
      _scheduleLocalPlayback(startAtMs);
      _scheduledStartAtMs = startAtMs;
      _scheduledStartPosMs = target.inMilliseconds;
      _notify();
    } catch (error) {
      _setError('Playback failed: $error');
    }
  }

  /// The host follows exactly the same warm-start schedule it sent to guests.
  void _scheduleLocalPlayback(int startAtMs) {
    _scheduledStartTimer?.cancel();
    _warmStartTimer?.cancel();
    final warmDelayMs =
        startAtMs - PartySyncProtocol.warmStartLead.inMilliseconds - _nowMs();
    _warmStartTimer = Timer(
      Duration(milliseconds: warmDelayMs > 0 ? warmDelayMs : 0),
      () {
        _warmStartTimer = null;
        final player = _player;
        if (player == null) return;
        unawaited(
          player.play().catchError((Object error) {
            _setError('Playback failed: $error');
          }),
        );
      },
    );

    final delayMs = startAtMs - _nowMs();
    _scheduledStartTimer = Timer(
      Duration(milliseconds: delayMs < 0 ? 0 : delayMs),
      () {
        _scheduledStartTimer = null;
        _scheduledStartAtMs = null;
        _scheduledStartPosMs = null;
        final player = _player;
        if (player == null) return;
        unawaited(player.setVolume(1.0));
        unawaited(_setWakelock(true));
        _startSyncBroadcast();
      },
    );
  }

  /// Sends a clock/position sample every second for the first eight seconds,
  /// then every two seconds.
  void _startSyncBroadcast() {
    _syncTimer?.cancel();
    _syncStartedAtMs = _nowMs();
    _scheduleNextSync();
  }

  void _scheduleNextSync() {
    final elapsed = _nowMs() - _syncStartedAtMs;
    final interval = elapsed < PartySyncProtocol.syncFastWindow.inMilliseconds
        ? PartySyncProtocol.syncIntervalFast
        : PartySyncProtocol.syncInterval;
    _syncTimer = Timer(interval, () {
      final player = _player;
      if (!_isPlaying || player == null) {
        _syncTimer = null;
        return;
      }
      _broadcast(<String, Object?>{
        't': 'sync',
        'host': _nowMs(),
        'pos': player.position.inMilliseconds,
        'v': _songs.current?.version,
        'seq': _nextSeq(),
      });
      _scheduleNextSync();
    });
  }

  void _cancelPlaybackTimers() {
    _scheduledStartTimer?.cancel();
    _scheduledStartTimer = null;
    _warmStartTimer?.cancel();
    _warmStartTimer = null;
    _pendingWarmStartTimer?.cancel();
    _pendingWarmStartTimer = null;
    _pendingUnmuteTimer?.cancel();
    _pendingUnmuteTimer = null;
    _scheduledStartAtMs = null;
    _scheduledStartPosMs = null;
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  Future<void> pause() async {
    if (_songs.current == null) return;
    _cancelPlaybackTimers();
    try {
      await _ensurePlayer().pause();
      _isPlaying = false;
      await _setWakelock(false);
      _broadcast(<String, Object?>{
        't': 'pause',
        'v': _songs.current?.version,
        'seq': _nextSeq(),
      });
      _notify();
    } catch (error) {
      _setError('Could not pause: $error');
    }
  }

  Future<void> seek(Duration target) async {
    if (_songs.current == null) return;
    var position = target;
    if (position < Duration.zero) position = Duration.zero;
    final duration = _duration;
    if (duration != null && position > duration) position = duration;

    if (_isPlaying) {
      await _schedulePlayback(position: position);
      return;
    }

    _position = position;
    try {
      await _ensurePlayer().seek(position);
    } catch (error) {
      _setError('Could not seek: $error');
    }
    _broadcast(<String, Object?>{
      't': 'seek',
      'pos': position.inMilliseconds,
      'v': _songs.current?.version,
      'seq': _nextSeq(),
    });
    _notify();
  }

  /// Re-sends one fresh transport command to a single unhealthy device.
  Future<void> resyncDevice(String deviceId) async {
    final guest = _guests[deviceId];
    if (guest == null) return;
    guest.driftMs = null;
    guest.redSinceMs = null;
    _sendTransportState(guest, seq: _nextSeq());
    _notify();
  }

  /// Plays a short calibration click track on every guest and starts its mic.
  Future<void> calibrateAll() async {
    await _startCalibration(_guests.values.toList(growable: false));
  }

  Future<void> calibrateDevice(String deviceId) async {
    final guest = _guests[deviceId];
    if (guest == null) return;
    await _startCalibration(<_ConnectedGuest>[guest]);
  }

  /// Plays the test beat without starting microphone calibration.
  Future<void> testBeat() async {
    await _playClickTrack(
      clicks: ClickTrack.testBeatClicks,
      recipients: _guests.values.toList(growable: false),
      calibrate: false,
    );
  }

  Future<void> _startCalibration(List<_ConnectedGuest> recipients) async {
    await _playClickTrack(
      clicks: ClickTrack.calibrationClicks,
      recipients: recipients,
      calibrate: true,
    );
  }

  Future<void> _playClickTrack({
    required int clicks,
    required List<_ConnectedGuest> recipients,
    required bool calibrate,
  }) async {
    if (recipients.isEmpty) return;
    try {
      final file = await ClickTrack.file(clicks: clicks);
      final at = _nowMs() + PartySyncProtocol.playLeadIn.inMilliseconds;
      final seq = _nextSeq();
      for (final guest in recipients) {
        _sendTo(guest, <String, Object?>{
          't': calibrate ? 'calibrate' : 'testbeat',
          'at': at,
          'clicks': clicks,
          'seq': seq,
          'v': _songs.current?.version,
        });
      }

      final player = _effectPlayer ??= AudioPlayer();
      _effectWarmTimer?.cancel();
      _effectUnmuteTimer?.cancel();
      await player.stop();
      await player.setFilePath(file.path);
      await player.seek(Duration.zero);
      await player.setVolume(0);
      final warmDelayMs =
          at - PartySyncProtocol.warmStartLead.inMilliseconds - _nowMs();
      _effectWarmTimer = Timer(
        Duration(milliseconds: warmDelayMs > 0 ? warmDelayMs : 0),
        () {
          _effectWarmTimer = null;
          unawaited(player.play());
        },
      );
      final unmuteDelayMs = at - _nowMs();
      _effectUnmuteTimer = Timer(
        Duration(milliseconds: unmuteDelayMs > 0 ? unmuteDelayMs : 0),
        () {
          _effectUnmuteTimer = null;
          unawaited(player.setVolume(_masterVolume));
        },
      );
    } catch (error) {
      _setError('Could not play the click track: $error');
    }
  }

  void setMasterVolume(double value) {
    _masterVolume = value.clamp(0.0, 1.0).toDouble();
    unawaited(_applySystemVolume(_masterVolume));
    _broadcast(<String, Object?>{'t': 'vol', 'v': _masterVolume});
    _notify();
  }

  Future<void> _applySystemVolume(double value) async {
    try {
      await VolumeController.instance.setVolume(value);
    } catch (error) {
      _setError('Could not change the system volume: $error');
    }
  }

  void setMaxVolumeForAll() {
    setMasterVolume(1.0);
    for (final guest in _guests.values) {
      guest.volume = 1.0;
      guest.muted = false;
      _sendDeviceVolume(guest);
    }
    _notify();
  }

  /// Per-device volume is applied with the player volume on that guest, so it
  /// attenuates independently of the system-wide master volume.
  void setDeviceVolume(String deviceId, double value) {
    final guest = _guests[deviceId];
    if (guest == null) return;
    guest.volume = value.clamp(0.0, 1.0).toDouble();
    guest.muted = guest.volume <= 0;
    _sendDeviceVolume(guest);
    _notify();
  }

  void toggleDeviceMute(String deviceId) {
    final guest = _guests[deviceId];
    if (guest == null) return;
    guest.muted = !guest.muted;
    if (!guest.muted && guest.volume <= 0) {
      guest.volume = 1.0;
    }
    _sendDeviceVolume(guest);
    _notify();
  }

  void _sendDeviceVolume(_ConnectedGuest guest) {
    _sendTo(guest, <String, Object?>{
      't': 'devvol',
      'id': guest.id,
      'v': guest.muted ? 0.0 : guest.volume,
    });
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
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
    unawaited(_positionSubscription?.cancel() ?? Future<void>.value());
    unawaited(_playerStateSubscription?.cancel() ?? Future<void>.value());
    _positionSubscription = player.positionStream.listen((position) {
      _position = position;
      _notify();
    });
    _playerStateSubscription = player.playerStateStream.listen((state) {
      if (state.playing) _completed = false;
      if (state.processingState == ProcessingState.completed) {
        _completed = true;
        _cancelPlaybackTimers();
        unawaited(_setWakelock(false));
        if (_isPlaying) {
          _isPlaying = false;
          _notify();
        }
        return;
      }
      // Ignore state noise during the pre-roll; `_isPlaying` is already true
      // and the scheduled timer starts the player.
      if (_scheduledStartTimer != null || _pendingUnmuteTimer != null) {
        return;
      }
      final playing = state.playing;
      if (playing != _isPlaying) {
        _isPlaying = playing;
        _notify();
      }
    });
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      await WakelockPlus.toggle(enable: enable);
    } catch (_) {
      // Screen wake locks are a nice-to-have on every platform.
    }
  }

  void _setError(String message) {
    _errorMessage = message;
    _notify();
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _releaseTimers() {
    _cancelPlaybackTimers();
    _effectWarmTimer?.cancel();
    _effectWarmTimer = null;
    _effectUnmuteTimer?.cancel();
    _effectUnmuteTimer = null;
    _statWatchTimer?.cancel();
    _statWatchTimer = null;
    _networkTimer?.cancel();
    _networkTimer = null;
  }

  Future<void> _disposeEffectPlayer() async {
    await _effectPlayer?.stop();
    await _effectPlayer?.dispose();
    _effectPlayer = null;
  }

  Future<void> _disposePendingPlayer() async {
    await _pendingPlayer?.stop();
    await _pendingPlayer?.dispose();
    _pendingPlayer = null;
  }

  /// Stops the room and releases every socket, timer and player.
  Future<void> stop() async {
    _isRunning = false;
    _releaseTimers();
    _advertiser?.stop();
    _advertiser = null;

    for (final guest in _guests.values.toList(growable: false)) {
      try {
        await guest.socket.close(
          WebSocketStatus.goingAway,
          PartySyncProtocol.roomClosedCloseReason,
        );
      } catch (_) {
        // Already closed.
      }
    }
    _guests.clear();
    _songs.clear();
    _currentSongSeq = null;
    _pendingSongSeq = null;

    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {
        // Already closed.
      }
    }

    await _positionSubscription?.cancel();
    _positionSubscription = null;
    await _playerStateSubscription?.cancel();
    _playerStateSubscription = null;

    final player = _player;
    _player = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {
        // Nothing left to release.
      }
    }
    await _disposePendingPlayer();
    await _disposeEffectPlayer();

    await _setWakelock(false);
    unawaited(BackgroundPlayback.stop());
    _duration = null;
    _position = Duration.zero;
    _isPlaying = false;
    _localIp = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _releaseTimers();
    _advertiser?.stop();
    _advertiser = null;
    for (final guest in _guests.values) {
      try {
        unawaited(guest.socket.close());
      } catch (_) {
        // Ignore.
      }
    }
    _guests.clear();
    _songs.clear();
    unawaited(_server?.close(force: true) ?? Future<void>.value());
    _server = null;
    unawaited(_positionSubscription?.cancel() ?? Future<void>.value());
    _positionSubscription = null;
    unawaited(_playerStateSubscription?.cancel() ?? Future<void>.value());
    _playerStateSubscription = null;
    final player = _player;
    _player = null;
    unawaited(player?.dispose() ?? Future<void>.value());
    final pending = _pendingPlayer;
    _pendingPlayer = null;
    unawaited(pending?.dispose() ?? Future<void>.value());
    final effect = _effectPlayer;
    _effectPlayer = null;
    unawaited(effect?.dispose() ?? Future<void>.value());
    unawaited(_setWakelock(false));
    unawaited(BackgroundPlayback.stop());
    super.dispose();
  }
}

class _ConnectedGuest {
  _ConnectedGuest({
    required this.id,
    required this.socket,
    required this.remoteAddress,
    required this.volume,
  });

  final String id;
  final WebSocket socket;
  final String remoteAddress;
  String? name;
  bool ready = false;
  double volume;
  bool muted = false;
  int? driftMs;
  int? lastSeenMs;
  int? redSinceMs;

  String get displayName {
    final value = name;
    if (value == null || value.isEmpty) return 'Guest ($remoteAddress)';
    return value;
  }
}
