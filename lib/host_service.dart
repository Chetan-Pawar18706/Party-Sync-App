import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'background_playback.dart';

import 'discovery.dart';
import 'models.dart';

/// Host side of a party room.
///
/// Owns the HTTP/WebSocket server (`/ws`, `/song`), the UDP beacon, the list
/// of connected guests and the local audio player. Every state change is
/// pushed to the UI through [ChangeNotifier].
class HostService extends ChangeNotifier {
  final Map<String, _ConnectedGuest> _guests = <String, _ConnectedGuest>{};

  HttpServer? _server;
  RoomAdvertiser? _advertiser;
  AudioPlayer? _player;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  Timer? _scheduledStartTimer;
  Timer? _syncTimer;
  Timer? _networkTimer;
  int? _scheduledStartAtMs;
  int? _scheduledStartPosMs;

  String _roomName = 'Party Room';
  String _hostName = 'Host';
  String? _localIp;
  String? _errorMessage;
  TrackInfo? _track;
  Duration? _duration;
  Duration _position = Duration.zero;
  bool _isPlaying = false;
  bool _isRunning = false;
  bool _completed = false;
  double _masterVolume = 0.8;
  int _nextGuestId = 1;
  bool _disposed = false;

  String get roomName => _roomName;
  String get hostName => _hostName;
  String? get localIp => _localIp;
  String? get errorMessage => _errorMessage;
  TrackInfo? get track => _track;
  bool get hasTrack => _track != null;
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
            volume: guest.volume,
            muted: guest.muted,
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
      // Only mark the room as running once the network check finished so the
      // "no network" banner cannot flash during startup.
      _isRunning = true;
      // Keep the session (and its timers) alive if the app is backgrounded.
      unawaited(BackgroundPlayback.start());
      _networkTimer?.cancel();
      _networkTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => unawaited(_refreshNetwork()),
      );
      _notify();
    } catch (error) {
      _isRunning = false;
      // Release anything that was created before the failure so a retry can
      // bind port 8080 again instead of hitting "address already in use".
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

  /// Picks up the current system volume so the master slider starts where the
  /// device actually is.
  Future<void> _loadSystemVolume() async {
    try {
      final volume = await VolumeController.instance.getVolume();
      _masterVolume = volume.clamp(0.0, 1.0).toDouble();
    } catch (_) {
      // Not every platform/desktop session can report the system volume.
    }
  }

  /// Re-checks the network every few seconds so the warning banner clears as
  /// soon as Wi-Fi/Ethernet comes back.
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
      // Per-device player volume starts at 100%; the master slider controls
      // the system volume separately.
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

    // Re-send the full room state: song, playback position and both volume
    // layers. Late joiners and reconnecting guests catch up immediately.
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

      if (type == 'hello') {
        final name = message['name'];
        if (name is String) {
          guest.name = PartySyncProtocol.sanitizeToken(name);
          _notify();
        }
      } else if (type == 'ping') {
        // Clock sync: echo the guest timestamp together with the host clock.
        final clientMs = _asInt(message['c']);
        if (clientMs != null) {
          _sendTo(guest, <String, Object?>{
            't': 'pong',
            'c': clientMs,
            's': DateTime.now().millisecondsSinceEpoch,
          });
        }
      } else if (type == 'ready') {
        final version = message['v'];
        if (version is int && version == _track?.version) {
          guest.ready = true;
          // The guest now has the file; align it with the current transport
          // state (playing schedule or paused position).
          _sendTransportState(guest);
          _notify();
        }
      }
    } on FormatException {
      _setError('Ignored a malformed message from ${guest.displayName}.');
    } catch (error) {
      _setError(
        'Could not handle a message from ${guest.displayName}: $error',
      );
    }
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
    final track = _track;
    if (track == null) return;
    _sendTo(guest, <String, Object?>{
      't': 'song',
      'name': track.name,
      'v': track.version,
      'size': track.size,
    });
    _sendTransportState(guest);
  }

  /// Sends only the transport state, used after the guest reports `ready` so
  /// it is not asked to download the same song again.
  void _sendTransportState(_ConnectedGuest guest) {
    if (_track == null) return;
    final position = _player?.position ?? _position;
    if (!_isPlaying) {
      _sendTo(guest, <String, Object?>{
        't': 'state',
        'playing': false,
        'pos': position.inMilliseconds,
      });
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final leadInMs = PartySyncProtocol.playLeadIn.inMilliseconds;
    final pendingAt = _scheduledStartAtMs;
    final pendingPos = _scheduledStartPosMs;
    int startAt;
    int startPos;
    if (pendingAt != null && pendingPos != null && pendingAt > now) {
      // Still inside the shared pre-roll: reuse the exact same start instant.
      startAt = pendingAt;
      startPos = pendingPos;
    } else {
      // Already playing: the host will have advanced by the lead-in when the
      // guest starts, so send that future position.
      startAt = now + leadInMs;
      startPos = position.inMilliseconds + leadInMs;
    }
    _sendTo(guest, <String, Object?>{
      't': 'play',
      'at': startAt,
      'pos': startPos,
    });
  }

  void _removeGuest(String id) {
    final guest = _guests.remove(id);
    if (guest == null) return;
    _notify();
  }

  /// Closes that guest's socket and forgets the device.
  void kickDevice(String deviceId) {
    final guest = _guests.remove(deviceId);
    if (guest == null) return;
    try {
      unawaited(
        guest.socket.close(
          WebSocketStatus.normalClosure,
          'Removed by the host',
        ),
      );
    } catch (_) {
      // The socket may already be dead.
    }
    _notify();
  }

  Future<void> _serveSong(HttpRequest request) async {
    final track = _track;
    if (track == null || track.path.isEmpty) {
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('Party Sync: no song has been picked yet.');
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

  /// Lets the host pick an audio file and announces it to every guest.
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
      final version = DateTime.now().millisecondsSinceEpoch;
      final track = TrackInfo(
        name: picked.name,
        path: file.path,
        version: version,
        size: size,
      );

      _track = track;
      _position = Duration.zero;
      _duration = null;
      _isPlaying = false;
      _completed = false;
      _errorMessage = null;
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

      _broadcast(<String, Object?>{
        't': 'song',
        'name': track.name,
        'v': track.version,
        'size': track.size,
      });
      _notify();
    } catch (error) {
      _setError('Could not pick a song: $error');
    }
  }

  Future<void> play() => _schedulePlayback(position: _position);

  Future<void> resume() => _schedulePlayback(position: _position);

  Future<void> restart() => _schedulePlayback(position: Duration.zero);

  /// Seeks every device to [position] and starts playback at a shared instant
  /// on the host clock, [PartySyncProtocol.playLeadIn] from now.
  Future<void> _schedulePlayback({required Duration position}) async {
    final track = _track;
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
      // Stop anything currently playing so the pre-roll is silent on every
      // device until the shared start instant.
      await player.pause();
      await player.seek(target);
      await player.setVolume(1.0);
      _completed = false;

      final startAtMs =
          DateTime.now().millisecondsSinceEpoch +
          PartySyncProtocol.playLeadIn.inMilliseconds;

      _position = target;
      _isPlaying = true;
      _broadcast(<String, Object?>{
        't': 'play',
        'at': startAtMs,
        'pos': target.inMilliseconds,
      });
      _scheduleLocalPlayback(startAtMs);
      _scheduledStartAtMs = startAtMs;
      _scheduledStartPosMs = target.inMilliseconds;
      _notify();
    } catch (error) {
      _setError('Playback failed: $error');
    }
  }

  /// The host follows exactly the same schedule it sent to the guests.
  void _scheduleLocalPlayback(int startAtMs) {
    _cancelPlaybackTimers();

    final delayMs = startAtMs - DateTime.now().millisecondsSinceEpoch;
    _scheduledStartTimer = Timer(
      Duration(milliseconds: delayMs < 0 ? 0 : delayMs),
      () {
        _scheduledStartTimer = null;
        _scheduledStartAtMs = null;
        _scheduledStartPosMs = null;
        final player = _player;
        if (player == null) return;
        // `play()` completes when playback stops, so never await it.
        unawaited(
          player.play().catchError((Object error) {
            _setError('Playback failed: $error');
          }),
        );
        unawaited(_setWakelock(true));
        _startSyncBroadcast();
      },
    );
  }

  /// Sends a clock/position sample every few seconds so guests can correct
  /// any drift larger than [PartySyncProtocol.driftThresholdMs].
  void _startSyncBroadcast() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(PartySyncProtocol.syncInterval, (_) {
      final player = _player;
      if (player == null || !_isPlaying) return;
      _broadcast(<String, Object?>{
        't': 'sync',
        'host': DateTime.now().millisecondsSinceEpoch,
        'pos': player.position.inMilliseconds,
      });
    });
  }

  void _cancelPlaybackTimers() {
    _scheduledStartTimer?.cancel();
    _scheduledStartTimer = null;
    _scheduledStartAtMs = null;
    _scheduledStartPosMs = null;
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  Future<void> pause() async {
    if (_track == null) return;
    _cancelPlaybackTimers();
    try {
      await _ensurePlayer().pause();
      _isPlaying = false;
      await _setWakelock(false);
      _broadcast(<String, Object?>{'t': 'pause'});
      _notify();
    } catch (error) {
      _setError('Could not pause: $error');
    }
  }

  Future<void> seek(Duration target) async {
    if (_track == null) return;
    var position = target;
    if (position < Duration.zero) position = Duration.zero;
    final duration = _duration;
    if (duration != null && position > duration) position = duration;

    if (_isPlaying) {
      // While playing, a seek is a fresh scheduled start at the new position.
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
    });
    _notify();
  }

  /// Master volume goes to the SYSTEM volume of every device.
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
      if (_scheduledStartTimer != null) return;
      final playing = state.playing;
      if (playing != _isPlaying) {
        _isPlaying = playing;
        _notify();
      }
    });
    return player;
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

  /// Stops the room and releases every socket, timer and player.
  Future<void> stop() async {
    _isRunning = false;
    _cancelPlaybackTimers();
    _networkTimer?.cancel();
    _networkTimer = null;
    _advertiser?.stop();
    _advertiser = null;

    for (final guest in _guests.values.toList(growable: false)) {
      try {
        await guest.socket.close(WebSocketStatus.goingAway, 'Room closed');
      } catch (_) {
        // Already closed.
      }
    }
    _guests.clear();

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

    await _setWakelock(false);
    unawaited(BackgroundPlayback.stop());
    _track = null;
    _duration = null;
    _position = Duration.zero;
    _isPlaying = false;
    _localIp = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelPlaybackTimers();
    _networkTimer?.cancel();
    _networkTimer = null;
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
    unawaited(_server?.close(force: true) ?? Future<void>.value());
    _server = null;
    unawaited(_positionSubscription?.cancel() ?? Future<void>.value());
    _positionSubscription = null;
    unawaited(_playerStateSubscription?.cancel() ?? Future<void>.value());
    _playerStateSubscription = null;
    final player = _player;
    _player = null;
    unawaited(player?.dispose() ?? Future<void>.value());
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

  String get displayName {
    final value = name;
    if (value == null || value.isEmpty) return 'Guest ($remoteAddress)';
    return value;
  }
}
