import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../host_service.dart';
import '../models.dart';
import 'widgets.dart';

class HostPage extends StatefulWidget {
  const HostPage({super.key, required this.host, required this.roomName, required this.hostName});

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
    unawaited(widget.host.start(roomName: widget.roomName, hostName: widget.hostName));
  }

  @override
  void dispose() {
    unawaited(widget.host.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: ListenableBuilder(
          listenable: widget.host,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.host.roomName, overflow: TextOverflow.ellipsis),
              Text(
                widget.host.isRunning ? (widget.host.localIp ?? 'Waiting for network') : 'Starting room…',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: ListenableBuilder(
              listenable: widget.host,
              builder: (context, _) => Center(
                child: StatusChip(
                  label: '${widget.host.devices.length} devices',
                  icon: Icons.devices_rounded,
                  color: scheme.primary,
                  background: scheme.primaryContainer,
                ),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: ListenableBuilder(
              listenable: widget.host,
              builder: (context, _) {
                final host = widget.host;
                final wide = MediaQuery.sizeOf(context).width >= 900;
                final player = _NowPlayingCard(host: host);
                final devices = _DevicesCard(host: host);
                return ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (host.errorMessage != null) ...[
                      ErrorBanner(message: host.errorMessage!, onDismiss: host.clearError),
                      const SizedBox(height: 12),
                    ],
                    if (host.isRunning && !host.hasLocalNetwork) ...[
                      const WarningBanner(message: 'No Wi-Fi or LAN network detected. Connect this device to the same Wi-Fi or hotspot as guests.'),
                      const SizedBox(height: 12),
                    ],
                    if (wide)
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: player), const SizedBox(width: 16), Expanded(child: devices)])
                    else ...[player, const SizedBox(height: 16), devices],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _NowPlayingCard extends StatelessWidget {
  const _NowPlayingCard({required this.host});
  final HostService host;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final track = host.track;
    final duration = host.duration;
    final durationMs = duration?.inMilliseconds ?? 0;
    final sliderMax = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final sliderValue = durationMs > 0 ? host.position.inMilliseconds.clamp(0, durationMs).toDouble() : 0.0;
    final hasTrack = host.hasTrack;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionLabel(title: 'Now playing', subtitle: 'Control playback for every connected device.'),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.12)),
            ),
            child: Row(
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(16)),
                  child: Center(child: EqualizerBars(active: host.isPlaying, color: scheme.onPrimary, minHeight: 10, maxHeight: 34, width: 6, gap: 5)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(track?.name ?? 'No song selected', maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text(track == null ? 'Pick an audio file to get started.' : '${formatBytes(track.size)} · ${host.devices.length} device(s) connected', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ]),
                ),
              ],
            ),
          ),
          if (host.hasPending) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: scheme.secondary.withValues(alpha: 0.2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Next: ${host.pendingTrack?.name ?? ''} - ${host.pendingReadyCount} of ${host.devices.length} devices have it. The current song keeps playing until everyone is ready.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: host.devices.isEmpty
                          ? 0
                          : host.pendingReadyCount / host.devices.length,
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => unawaited(host.cancelPending()),
                        icon: const Icon(Icons.close_rounded, size: 18),
                        label: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: host.canStartPending
                            ? () => unawaited(host.startPending())
                            : null,
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: Text(
                          host.canStartPending
                              ? 'Every device has the new song'
                              : 'Play new song',
                        ),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          SecondaryButton(label: hasTrack ? 'Change song' : 'Pick song', icon: Icons.library_music_outlined, onPressed: () => unawaited(host.pickSong())),
          const SizedBox(height: 12),
          Slider(value: sliderValue, max: sliderMax, onChanged: durationMs > 0 ? (value) => unawaited(host.seek(Duration(milliseconds: value.round()))) : null),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(formatDuration(host.position), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              Text(formatDuration(duration ?? Duration.zero), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ]),
          ),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.outlined(tooltip: 'Restart', onPressed: hasTrack ? () { HapticFeedback.lightImpact(); unawaited(host.restart()); } : null, icon: const Icon(Icons.replay_rounded)),
            const SizedBox(width: 16),
            SizedBox(
              width: 72, height: 72,
              child: FilledButton(
                onPressed: !hasTrack ? null : () {
                  HapticFeedback.lightImpact();
                  if (host.isPlaying) {
                    unawaited(host.pause());
                  } else {
                    unawaited(host.play());
                  }
                },
                style: FilledButton.styleFrom(shape: const CircleBorder(), padding: EdgeInsets.zero),
                child: AnimatedSwitcher(duration: const Duration(milliseconds: 220), child: Icon(host.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, key: ValueKey(host.isPlaying), size: 34)),
              ),
            ),
            const SizedBox(width: 16),
            IconButton.outlined(tooltip: 'Forward 10 seconds', onPressed: hasTrack ? () { HapticFeedback.lightImpact(); unawaited(host.seek(host.position + const Duration(seconds: 10))); } : null, icon: const Icon(Icons.forward_10_rounded)),
          ]),
          const SizedBox(height: 8),
          Center(child: Text(host.isPlaying ? 'Playing on all devices' : (hasTrack ? 'Ready to play' : 'No song loaded'), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
          const SizedBox(height: 20),
          const Divider(height: 1),
          const SizedBox(height: 20),
          const SectionLabel(title: 'Master volume', subtitle: 'Controls the system volume on every device.'),
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.volume_up_rounded, color: scheme.onSurfaceVariant),
            Expanded(child: Slider(value: host.masterVolume, onChanged: (v) { HapticFeedback.selectionClick(); host.setMasterVolume(v); })),
            SizedBox(width: 44, child: Text('${(host.masterVolume * 100).round()}%', textAlign: TextAlign.end, style: theme.textTheme.bodySmall)),
          ]),
          const SizedBox(height: 8),
          SecondaryButton(label: 'Max for all', icon: Icons.volume_up_rounded, onPressed: () { HapticFeedback.lightImpact(); host.setMaxVolumeForAll(); }),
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
    final scheme = Theme.of(context).colorScheme;
    final devices = host.devices;
    final total = devices.length;
    final ready = host.readyCount;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionLabel(
          title: 'Devices',
          subtitle: '$ready of $total ready',
          trailing: StatusChip(label: '$ready/$total', color: ready == total && total > 0 ? scheme.secondary : scheme.primary, background: ready == total && total > 0 ? scheme.secondaryContainer : scheme.primaryContainer),
        ),
        const SizedBox(height: 12),
        ClipRRect(borderRadius: BorderRadius.circular(99), child: LinearProgressIndicator(value: total == 0 ? 0 : ready / total, minHeight: 6)),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: devices.isEmpty
                  ? null
                  : () => unawaited(host.calibrateAll()),
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: const Text('Calibrate all'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: devices.isEmpty
                  ? null
                  : () => unawaited(host.testBeat()),
              icon: const Icon(Icons.graphic_eq_rounded, size: 18),
              label: const Text('Test beat'),
            ),
          ),
        ]),
        const SizedBox(height: 16),
        if (devices.isEmpty)
          const EmptyState(icon: Icons.devices_other_rounded, title: 'No devices yet', message: 'Guests who join this room will appear here with their own volume controls.')
        else
          for (var i = 0; i < devices.length; i++) ...[if (i > 0) const Divider(height: 24), _DeviceTile(host: host, device: devices[i])],
      ]),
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
    final initial = device.name.isEmpty ? '?' : device.name.characters.first.toUpperCase();
    final percent = (device.volume * 100).round();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        CircleAvatar(radius: 22, backgroundColor: device.ready ? scheme.secondaryContainer : scheme.surfaceContainerHighest, child: Text(initial, style: TextStyle(fontWeight: FontWeight.w600, color: device.ready ? scheme.secondary : scheme.onSurfaceVariant))),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Row(children: [
            if (device.ready) Icon(Icons.check_circle_rounded, size: 14, color: scheme.secondary) else SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.tertiary)),
            const SizedBox(width: 6),
            Flexible(child: Text('${device.ready ? 'Ready' : 'Connecting…'} · ${device.remoteAddress}${device.driftMs == null ? '' : ' · ${device.driftMs} ms'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
            if (device.driftMs != null) ...[
              const SizedBox(width: 6),
              Icon(Icons.circle, size: 8, color: _driftColor(device, scheme)),
            ],
          ]),
        ])),
        IconButton(tooltip: device.muted ? 'Unmute ${device.name}' : 'Mute ${device.name}', onPressed: () { HapticFeedback.lightImpact(); host.toggleDeviceMute(device.id); }, icon: Icon(device.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded)),
        IconButton(
          tooltip: 'Kick ${device.name}',
          onPressed: () async {
            HapticFeedback.lightImpact();
            final confirm = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Remove device?'),
                content: Text('${device.name} will be disconnected from this room.'),
                actions: [
                  TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.of(context).pop(true), style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError), child: const Text('Remove')),
                ],
              ),
            );
            if (confirm == true) host.kickDevice(device.id);
          },
          icon: Icon(Icons.person_remove_outlined, color: scheme.error),
        ),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        const SizedBox(width: 52),
        Expanded(child: Slider(value: device.volume.clamp(0.0, 1.0).toDouble(), onChanged: (value) => host.setDeviceVolume(device.id, value))),
        SizedBox(width: 44, child: Text('$percent%', textAlign: TextAlign.end, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
        IconButton(
          tooltip: 'Re-sync ${device.name}',
          onPressed: () => unawaited(host.resyncDevice(device.id)),
          icon: const Icon(Icons.sync_rounded, size: 20),
        ),
      ]),
    ]);
  }

  Color _driftColor(PeerDevice device, ColorScheme scheme) {
    final drift = device.driftMs?.abs() ?? 0;
    if (drift > PartySyncProtocol.driftRedMs) return scheme.error;
    if (drift >= PartySyncProtocol.driftAmberMs) return Colors.orange;
    return scheme.secondary;
  }
}