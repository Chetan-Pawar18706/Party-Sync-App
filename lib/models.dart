import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// Networking constants shared by the host and the guests.
///
/// The whole app talks over the local network only: one HTTP/WebSocket server
/// on the host, one UDP beacon port for discovery.
abstract final class PartySyncProtocol {
  /// Host HTTP + WebSocket port (`/ws`, `/song`).
  static const int httpPort = 8080;

  /// UDP port used by the host to announce a room and by guests to listen.
  static const int discoveryPort = 45454;

  /// Prefix of the UDP beacon payload.
  static const String beaconPrefix = 'PARTYSYNC1';

  static const Duration advertiseInterval = Duration(seconds: 1);
  static const Duration roomTimeout = Duration(seconds: 4);
  static const Duration reconnectDelay = Duration(seconds: 2);

  /// Pre-roll between a transport command and the moment audio should start.
  static const Duration playLeadIn = Duration(milliseconds: 1500);

  /// How often the host broadcasts a drift-correction sample while playing.
  static const Duration syncInterval = Duration(seconds: 3);

  /// Seek this device only when it drifts further than this from the host.
  static const int driftThresholdMs = 90;

  /// WebSocket close reasons. They let a guest tell an intentional removal or
  /// room shutdown apart from a network drop, so it only auto-reconnects after
  /// a real connection failure.
  static const String kickedCloseReason = 'Removed by the host';
  static const String roomClosedCloseReason = 'Room closed';

  /// `PARTYSYNC1|8080|RoomName|HostName`
  static String beacon({
    required int port,
    required String roomName,
    required String hostName,
  }) {
    return '$beaconPrefix|$port|${sanitizeToken(roomName)}|${sanitizeToken(hostName)}';
  }

  /// Keeps the pipe-separated beacon format intact.
  static String sanitizeToken(String value) {
    return value.replaceAll('|', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

/// Lifecycle of a guest connection, mirrored by the guest page status text.
enum GuestStatus {
  connecting,
  syncingClock,
  downloading,
  ready,
  playing,
  paused,
  disconnected,
}

extension GuestStatusInfo on GuestStatus {
  String get label {
    return switch (this) {
      GuestStatus.connecting => 'Connecting',
      GuestStatus.syncingClock => 'Syncing clock',
      GuestStatus.downloading => 'Downloading song',
      GuestStatus.ready => 'Ready',
      GuestStatus.playing => 'Playing',
      GuestStatus.paused => 'Paused',
      GuestStatus.disconnected => 'Disconnected',
    };
  }

  bool get isBusy {
    return this == GuestStatus.connecting ||
        this == GuestStatus.syncingClock ||
        this == GuestStatus.downloading;
  }
}

/// A room announced by a host and discovered by a guest.
class RoomInfo {
  const RoomInfo({
    required this.id,
    required this.name,
    required this.hostName,
    required this.hostIp,
    required this.lastSeen,
    this.port = PartySyncProtocol.httpPort,
  });

  final String id;
  final String name;
  final String hostName;
  final String hostIp;
  final int port;

  /// Last time a beacon for this room was received (used for stale pruning).
  final DateTime lastSeen;

  String get webSocketUrl => 'ws://$hostIp:$port/ws';

  RoomInfo copyWith({
    String? name,
    String? hostName,
    String? hostIp,
    int? port,
    DateTime? lastSeen,
  }) {
    return RoomInfo(
      id: id,
      name: name ?? this.name,
      hostName: hostName ?? this.hostName,
      hostIp: hostIp ?? this.hostIp,
      port: port ?? this.port,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}

/// Metadata for the song the host is currently sharing.
class TrackInfo {
  const TrackInfo({
    required this.name,
    required this.path,
    required this.version,
    required this.size,
  });

  /// File name including extension, e.g. `midnight-city.mp3`.
  final String name;

  /// Local absolute path. Empty on a guest until the download completes.
  final String path;

  /// Monotonic version chosen by the host (milliseconds since epoch).
  final int version;

  /// File size in bytes.
  final int size;

  bool get hasLocalFile => path.isNotEmpty;
}

/// One guest connected to the host.
class PeerDevice {
  const PeerDevice({
    required this.id,
    required this.name,
    required this.remoteAddress,
    required this.ready,
    required this.volume,
    required this.muted,
  });

  final String id;
  final String name;
  final String remoteAddress;
  final bool ready;
  final double volume;
  final bool muted;

  PeerDevice copyWith({
    String? name,
    bool? ready,
    double? volume,
    bool? muted,
  }) {
    return PeerDevice(
      id: id,
      name: name ?? this.name,
      remoteAddress: remoteAddress,
      ready: ready ?? this.ready,
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
    );
  }
}

/// Resolves a friendly default device name for the name field.
abstract final class DeviceIdentity {
  static Future<String> resolveName() async {
    try {
      final plugin = DeviceInfoPlugin();
      if (!kIsWeb) {
        if (Platform.isWindows) {
          final name = (await plugin.windowsInfo).computerName.trim();
          if (name.isNotEmpty) return name;
        }
        if (Platform.isAndroid) {
          final name = (await plugin.androidInfo).model.trim();
          if (name.isNotEmpty) return name;
        }
        if (Platform.isLinux) {
          final name = (await plugin.linuxInfo).prettyName.trim();
          if (name.isNotEmpty) return name;
        }
        if (Platform.isMacOS) {
          final name = (await plugin.macOsInfo).computerName.trim();
          if (name.isNotEmpty) return name;
        }
        if (Platform.isIOS) {
          final name = (await plugin.iosInfo).name.trim();
          if (name.isNotEmpty) return name;
        }
      }
    } catch (_) {
      // Device info is a convenience only - fall back to the host name.
    }
    try {
      if (!kIsWeb) {
        final hostName = Platform.localHostname.trim();
        if (hostName.isNotEmpty) return hostName;
      }
    } catch (_) {
      // Ignore and use the generic name below.
    }
    return 'My device';
  }
}

/// What a guest should do after its WebSocket closes.
enum GuestDisconnectAction {
  /// Network drop or host crash: retry automatically.
  reconnect,

  /// The host kicked this device: stop retrying.
  removedByHost,

  /// The host closed the room: stop retrying.
  roomClosed,
}

/// Classifies a WebSocket close into the correct reconnect behaviour.
GuestDisconnectAction classifyGuestDisconnect({
  int? closeCode,
  String? closeReason,
}) {
  if (closeReason == PartySyncProtocol.kickedCloseReason) {
    return GuestDisconnectAction.removedByHost;
  }
  if (closeReason == PartySyncProtocol.roomClosedCloseReason) {
    return GuestDisconnectAction.roomClosed;
  }
  return GuestDisconnectAction.reconnect;
}

String formatDuration(Duration value) {
  final totalSeconds = value.inSeconds < 0 ? 0 : value.inSeconds;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

String formatSignedMs(num milliseconds) {
  final rounded = milliseconds.round();
  final sign = rounded > 0 ? '+' : '';
  return '$sign$rounded ms';
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kilobytes = bytes / 1024;
  if (kilobytes < 1024) return '${kilobytes.toStringAsFixed(1)} KB';
  final megabytes = kilobytes / 1024;
  return '${megabytes.toStringAsFixed(1)} MB';
}
