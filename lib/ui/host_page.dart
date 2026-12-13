import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../host_service.dart';
import '../models.dart';
import 'widgets.dart';

/// Host dashboard: song, transport, master volume and connected devices.
class HostPage extends StatefulWidget {
  const HostPage({
    super.key,
    required this.host,
    required this.roomName,
    required this.hostName,
  });

  final HostService host;
  final String roomName;
  final String hostName;

  @override
  State<HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<HostPage> {
  @override
  void initState() {
    super.initState();
    unawaited(
      widget.host.start(roomName: widget.roomName, hostName: widget.hostName),
    );
  }

  @override
  void dispose() {
    unawaited(widget.host.stop());
    super.dispose();
  }

  Future<void> _retry() {
    return widget.host.start(
      roomName: widget.roomName,
      hostName: widget.hostName,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.host,
      builder: (context, _) {
        final host = widget.host;
        final error = host.errorMessage;
        final leftColumn = <Widget>[
          if (error != null) ...[
            ErrorBanner(message: error, onDismiss: host.clearError),
            const SizedBox(height: 12),
          ],
          if (host.isRunning && !host.hasLocalNetwork) ...[
            const WarningBanner(
              message:
                  'No Wi-Fi or LAN network detected. Connect this device to '
                  'the same Wi-Fi/hotspot as the guests so they can find and '
                  'reach this room.',
            ),
            const SizedBox(height: 12),
          ],
          if (!host.isRunning && error != null) ...[
            SectionCard(
              child: Row(
                children: [
                  const Icon(Icons.wifi_off_outlined),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text('The room is not running right now.'),
                  ),
                  TextButton(
                    onPressed: () => unawaited(_retry()),
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (!host.isRunning && error == null) ...[
            const SectionCard(
              child: Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 12),
                  Expanded(child: Text('Starting the room on port 8080…')),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          _NowPlayingCard(host: host),
        ];

        return Scaffold(
          appBar: AppBar(
            title: Text(host.roomName, overflow: TextOverflow.ellipsis),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1180),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 940;
                    if (!wide) {
                      return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          ...leftColumn,
                          const SizedBox(height: 16),
                          _DevicesCard(host: host),
                          const SizedBox(height: 24),
                        ],
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 5,
                            child: ListView(
                              padding: EdgeInsets.zero,
                              children: [
                                ...leftColumn,
                                const SizedBox(height: 16),
                              ],
                            ),
                          ),
                          const SizedBox(width: 24),
                          Expanded(
                            flex: 6,
                            child: ListView(
                              padding: EdgeInsets.zero,
                              children: [_DevicesCard(host: host)],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _NowPlayingCard extends StatelessWidget {
  const _NowPlayingCard({required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = host.track;
    final duration = host.duration;
    final durationMs = duration?.inMilliseconds ?? 0;
    final sliderMax = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final sliderValue = durationMs > 0
        ? host.position.inMilliseconds.clamp(0, durationMs).toDouble()
        : 0.0;
    final hasTrack = host.hasTrack;
    final ip = host.localIp;

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(
            title: 'Now playing',
            subtitle: host.isRunning
                ? 'Hosted by ${host.hostName}${ip == null ? '' : ' · $ip'}'
                : 'Starting the room…',
          ),
          const SizedBox(height: 16),
          Text(
            track?.name ?? 'No song selected yet',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            track == null
                ? 'Pick an audio file from this device. Guests download it automatically.'
                : '${formatBytes(track.size)} · ${host.devices.length} device(s) connected',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => unawaited(host.pickSong()),
            icon: const Icon(Icons.library_music_outlined),
            label: const Text('Pick song'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
          ),
          const SizedBox(height: 16),
          Slider(
            value: sliderValue,
            max: sliderMax,
            onChanged: durationMs > 0
                ? (value) => unawaited(
                    host.seek(Duration(milliseconds: value.round())),
                  )
                : null,
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                formatDuration(host.position),
                style: theme.textTheme.bodySmall,
              ),
              Text(
                formatDuration(duration ?? Duration.zero),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: hasTrack && !host.isPlaying
                    ? () => unawaited(host.play())
                    : null,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play'),
              ),
              OutlinedButton.icon(
                onPressed: host.isPlaying
                    ? () => unawaited(host.pause())
                    : null,
                icon: const Icon(Icons.pause),
                label: const Text('Pause'),
              ),
              OutlinedButton.icon(
                onPressed: hasTrack && !host.isPlaying
                    ? () => unawaited(host.resume())
                    : null,
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('Resume'),
              ),
              OutlinedButton.icon(
                onPressed: hasTrack
                    ? () => unawaited(host.restart())
                    : null,
                icon: const Icon(Icons.replay),
                label: const Text('Restart'),
              ),
            ],
          ),
          const Divider(height: 32),
          Row(
            children: [
              const Icon(Icons.volume_up, size: 20),
              const SizedBox(width: 8),
              Text('Master volume', style: theme.textTheme.titleSmall),
              const Spacer(),
              Text(
                '${(host.masterVolume * 100).round()}%',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          Slider(
            value: host.masterVolume,
            onChanged: host.setMasterVolume,
          ),
          FilledButton.tonalIcon(
            onPressed: host.setMaxVolumeForAll,
            icon: const Icon(Icons.volume_up),
            label: const Text('Max volume for all'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        ],
      ),
    );
  }
}

class _DevicesCard extends StatelessWidget {
  const _DevicesCard({required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final devices = host.devices;
    final total = devices.length;
    final ready = host.readyCount;

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(
            title: 'Devices',
            subtitle: '$ready of $total ready',
            trailing: Icon(
              Icons.groups_outlined,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : ready / total,
              minHeight: 8,
            ),
          ),
          const SizedBox(height: 12),
          if (devices.isEmpty)
            const EmptyState(
              icon: Icons.devices_other,
              title: 'No devices yet',
              message:
                  'Guests who join this room will appear here with their '
                  'own volume and mute controls.',
            )
          else
            for (var index = 0; index < devices.length; index++) ...[
              if (index > 0) const Divider(height: 24),
              _DeviceTile(host: host, device: devices[index]),
            ],
        ],
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.host, required this.device});

  final HostService host;
  final PeerDevice device;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final initial = device.name.isEmpty
        ? '?'
        : device.name.characters.first.toUpperCase();
    final percent = (device.volume * 100).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: device.ready
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              child: Text(
                initial,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: device.ready
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: device.ready
                              ? Colors.green
                              : scheme.outline,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '${device.ready ? 'Ready' : 'Connecting…'}'
                          ' · ${device.remoteAddress}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Kick ${device.name}',
              onPressed: () => host.kickDevice(device.id),
              icon: const Icon(Icons.person_remove_outlined),
            ),
          ],
        ),
        Row(
          children: [
            IconButton(
              tooltip: device.muted ? 'Unmute' : 'Mute',
              onPressed: () => host.toggleDeviceMute(device.id),
              icon: Icon(
                device.muted ? Icons.volume_off : Icons.volume_up,
              ),
            ),
            Expanded(
              child: Slider(
                value: device.volume.clamp(0.0, 1.0).toDouble(),
                onChanged: (value) => host.setDeviceVolume(device.id, value),
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(
                '$percent%',
                textAlign: TextAlign.end,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
