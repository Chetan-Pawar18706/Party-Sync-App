import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

abstract final class PartySyncProtocol {
  static const int httpPort = 8080;
  static const int discoveryPort = 45454;
  static const String beaconPrefix = 'PARTYSYNC1';

  static const Duration advertiseInterval = Duration(seconds: 1);
  static const Duration roomTimeout = Duration(seconds: 4);
  static const Duration reconnectDelay = Duration(seconds: 2);

  /// Pre-roll between a transport command and the moment audio should start.
  static const Duration playLeadIn = Duration(milliseconds: 2000);
  static const Duration warmStartLead = Duration(milliseconds: 350);

  /// How often the host broadcasts a drift-correction sample while playing.
  static const Duration syncInterval = Duration(seconds: 2);
  static const Duration syncIntervalFast = Duration(seconds: 1);
  static const Duration syncFastWindow = Duration(seconds: 8);
  static const Duration statInterval = Duration(seconds: 2);

  /// Seek this device only when it drifts further than this from the host.
  static const int driftThresholdMs = 15;
  static const int driftSeekThresholdMs = 250;
  static const int driftRedMs = 80;
  static const int driftAmberMs = 30;
  static const Duration driftRedResyncAfter = Duration(seconds: 5);

  static const double minTrimMs = -1000;
  static const double maxTrimMs = 1000;
  static const double trimStepMs = 5;

  static const String kickedCloseReason = 'Removed by the host';
  static const String roomClosedCloseReason = 'Room closed';

  static String beacon({
    required int port,
    required String roomName,
    required String hostName,
  }) {
    return '$beaconPrefix|$port|${sanitizeToken(roomName)}|${sanitizeToken(hostName)}';
  }

  static String sanitizeToken(String value) {
    return value.replaceAll('|', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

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

class TrackInfo {
  const TrackInfo({
    required this.name,
    required this.path,
    required this.version,
    required this.size,
  });

  final String name;
  final String path;
  final int version;
  final int size;

  bool get hasLocalFile => path.isNotEmpty;
}

class PeerDevice {
  const PeerDevice({
    required this.id,
    required this.name,
    required this.remoteAddress,
    required this.ready,
    required this.volume,
    required this.muted,
    this.pendingReady = false,
    this.driftMs,
    this.lastSeenMs,
  });

  final String id;
  final String name;
  final String remoteAddress;
  final bool ready;
  final bool pendingReady;
  final double volume;
  final bool muted;
  final int? driftMs;
  final int? lastSeenMs;

  PeerDevice copyWith({
    String? name,
    bool? ready,
    bool? pendingReady,
    double? volume,
    bool? muted,
    int? driftMs,
    int? lastSeenMs,
  }) {
    return PeerDevice(
      id: id,
      name: name ?? this.name,
      remoteAddress: remoteAddress,
      ready: ready ?? this.ready,
      pendingReady: pendingReady ?? this.pendingReady,
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
      driftMs: driftMs ?? this.driftMs,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
    );
  }
}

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
    } catch (_) {}
    try {
      if (!kIsWeb) {
        final hostName = Platform.localHostname.trim();
        if (hostName.isNotEmpty) return hostName;
      }
    } catch (_) {}
    return 'My device';
  }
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
