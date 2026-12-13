import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';

/// Host side of discovery: announces the room over UDP once per second.
///
/// The packet is `PARTYSYNC1|8080|RoomName|HostName`, sent to the broadcast
/// address of every non-loopback IPv4 interface (and 255.255.255.255).
class RoomAdvertiser {
  RoomAdvertiser({
    required this.roomName,
    required this.hostName,
    this.port = PartySyncProtocol.httpPort,
  });

  final String roomName;
  final String hostName;
  final int port;

  RawDatagramSocket? _socket;
  Timer? _timer;
  String? errorMessage;

  Future<void> start() async {
    if (_socket != null) return;
    try {
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      _socket = socket;
      errorMessage = null;
      unawaited(_broadcast());
      _timer = Timer.periodic(
        PartySyncProtocol.advertiseInterval,
        (_) => unawaited(_broadcast()),
      );
    } catch (error) {
      errorMessage = 'Could not advertise the room: $error';
    }
  }

  Future<void> _broadcast() async {
    final socket = _socket;
    if (socket == null) return;

    final payload = utf8.encode(
      PartySyncProtocol.beacon(
        port: port,
        roomName: roomName,
        hostName: hostName,
      ),
    );
    final targets = <String>{'255.255.255.255'};

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (address.isLoopback) continue;
          final octets = address.address.split('.');
          if (octets.length != 4) continue;
          targets.add('${octets[0]}.${octets[1]}.${octets[2]}.255');
        }
      }
    } catch (_) {
      // Interface enumeration is best-effort; the global broadcast still works.
    }

    for (final target in targets) {
      try {
        socket.send(
          payload,
          InternetAddress(target),
          PartySyncProtocol.discoveryPort,
        );
      } catch (_) {
        // One unreachable subnet must not stop the other broadcasts.
      }
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _socket?.close();
    _socket = null;
  }
}

/// Guest side of discovery: listens for room beacons and drops rooms that have
/// not been heard from for [PartySyncProtocol.roomTimeout].
class DiscoveryService extends ChangeNotifier {
  static const MethodChannel _networkChannel = MethodChannel(
    'party_sync/background',
  );

  final Map<String, RoomInfo> _rooms = <String, RoomInfo>{};
  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;
  Timer? _pruneTimer;
  String? _errorMessage;
  bool _isScanning = false;
  bool _disposed = false;
  bool _multicastLockHeld = false;

  List<RoomInfo> get rooms {
    final rooms = _rooms.values.toList(growable: false);
    rooms.sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (byName != 0) return byName;
      return a.hostIp.compareTo(b.hostIp);
    });
    return rooms;
  }

  bool get isScanning => _isScanning;
  String? get errorMessage => _errorMessage;

  Future<void> start() async {
    if (_disposed || _socket != null) return;
    String? multicastLockError;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _networkChannel.invokeMethod<void>('acquireMulticastLock');
        _multicastLockHeld = true;
      } catch (error) {
        multicastLockError = 'Could not enable Wi-Fi room discovery: $error';
      }
    }
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        PartySyncProtocol.discoveryPort,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      _socket = socket;
      _isScanning = true;
      _errorMessage = multicastLockError;
      _subscription = socket.listen(
        _onSocketEvent,
        onError: (Object error) {
          _errorMessage = 'Discovery socket error: $error';
          _notify();
        },
        onDone: () {
          _isScanning = false;
          _notify();
        },
      );
      _pruneTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _pruneStaleRooms(),
      );
      _notify();
    } catch (error) {
      _isScanning = false;
      _errorMessage =
          'Could not listen for rooms on UDP port '
          '${PartySyncProtocol.discoveryPort}: $error';
      await _releaseMulticastLock();
      _notify();
    }
  }

  void _onSocketEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final datagram = _socket?.receive();
    if (datagram == null) return;

    final room = _parseBeacon(
      utf8.decode(datagram.data, allowMalformed: true),
      datagram.address.address,
    );
    if (room == null) return;

    final existing = _rooms[room.id];
    _rooms[room.id] = room;

    if (existing == null ||
        existing.name != room.name ||
        existing.hostName != room.hostName ||
        existing.port != room.port) {
      _notify();
    }
  }

  RoomInfo? _parseBeacon(String payload, String sourceIp) {
    final parts = payload.trim().split('|');
    if (parts.length < 4 || parts.first != PartySyncProtocol.beaconPrefix) {
      return null;
    }
    final port = int.tryParse(parts[1]);
    if (port == null || port <= 0 || port > 65535) return null;
    final roomName = parts[2].trim();
    if (roomName.isEmpty) return null;
    final hostName = parts.sublist(3).join('|').trim();

    return RoomInfo(
      id: '$sourceIp:$port',
      name: roomName,
      hostName: hostName.isEmpty ? 'Unknown host' : hostName,
      hostIp: sourceIp,
      port: port,
      lastSeen: DateTime.now(),
    );
  }

  void _pruneStaleRooms() {
    if (_disposed) return;
    final now = DateTime.now();
    final staleIds = _rooms.entries
        .where(
          (entry) =>
              now.difference(entry.value.lastSeen) >
              PartySyncProtocol.roomTimeout,
        )
        .map((entry) => entry.key)
        .toList(growable: false);
    if (staleIds.isEmpty) return;
    for (final id in staleIds) {
      _rooms.remove(id);
    }
    _notify();
  }

  /// Stops listening without forgetting the rooms found so far.
  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
    _socket?.close();
    _socket = null;
    await _releaseMulticastLock();
    _pruneTimer?.cancel();
    _pruneTimer = null;
    if (_isScanning) {
      _isScanning = false;
      _notify();
    }
  }

  /// Closes and reopens the UDP socket, clearing the previous room list.
  Future<void> rescan() async {
    await stop();
    _rooms.clear();
    _errorMessage = null;
    _notify();
    await start();
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _releaseMulticastLock() async {
    if (!_multicastLockHeld) return;
    _multicastLockHeld = false;
    try {
      await _networkChannel.invokeMethod<void>('releaseMulticastLock');
    } catch (error) {
      _errorMessage = 'Could not release the Wi-Fi discovery lock: $error';
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    unawaited(_subscription?.cancel() ?? Future<void>.value());
    _subscription = null;
    _socket?.close();
    _socket = null;
    unawaited(_releaseMulticastLock());
    super.dispose();
  }
}
