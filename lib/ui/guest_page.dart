import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../guest_service.dart';
import '../models.dart';
import '../sync_clock.dart';
import 'widgets.dart';

/// Guest view: connection status, current song, delay trim and diagnostics.
class GuestPage extends StatefulWidget {
  const GuestPage({
    super.key,
    required this.guest,
    required this.clock,
    required this.room,
  });

  final GuestService guest;
  final SyncClock clock;
  final RoomInfo room;

  @override
  State<GuestPage> createState() => _GuestPageState();
}

class _GuestPageState extends State<GuestPage> {
  late final Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = Listenable.merge([widget.guest, widget.clock]);
  }

  @override
  void dispose() {
    unawaited(widget.guest.leave());
    super.dispose();
  }

  void _leave() {
    unawaited(widget.guest.leave());
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final guest = widget.guest;
        final error = guest.errorMessage;
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.room.name, overflow: TextOverflow.ellipsis),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (error != null) ...[
                      ErrorBanner(
                        message: error,
                        onDismiss: guest.clearError,
                      ),
                      const SizedBox(height: 12),
                    ],
                    _StatusCard(guest: guest, room: widget.room),
                    const SizedBox(height: 16),
                    _SongCard(guest: guest),
                    const SizedBox(height: 16),
                    _DelayTrimCard(guest: guest),
                    const SizedBox(height: 16),
                    _DetailsCard(
                      guest: guest,
                      clock: widget.clock,
                      room: widget.room,
                    ),
                    const SizedBox(height: 20),
                    FilledButton.tonalIcon(
                      onPressed: _leave,
                      icon: const Icon(Icons.logout),
                      label: const Text('Leave room'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(56),
                        textStyle: theme.textTheme.titleMedium,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.guest, required this.room});

  final GuestService guest;
  final RoomInfo room;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = guest.status;
    final color = switch (status) {
      GuestStatus.playing || GuestStatus.ready => scheme.primary,
      GuestStatus.disconnected => scheme.error,
      _ => scheme.tertiary,
    };
    final icon = switch (status) {
      GuestStatus.connecting => Icons.cable,
      GuestStatus.syncingClock => Icons.sync,
      GuestStatus.downloading => Icons.download,
      GuestStatus.ready => Icons.check_circle_outline,
      GuestStatus.playing => Icons.play_circle_outline,
      GuestStatus.paused => Icons.pause_circle_outline,
      GuestStatus.disconnected => Icons.link_off,
    };

    final message = switch (status) {
      GuestStatus.connecting =>
        'Reaching ${room.hostName} at ${room.hostIp}:${room.port}…',
      GuestStatus.syncingClock => 'Measuring the clock offset with the host…',
      GuestStatus.downloading =>
        '${guest.songName ?? 'Song'} — '
            '${(guest.downloadProgress * 100).round()}%',
      GuestStatus.ready => 'Song ready. Waiting for the host to press play.',
      GuestStatus.playing => 'Playing in sync with ${room.hostName}.',
      GuestStatus.paused => 'The host paused playback.',
      GuestStatus.disconnected =>
        'Connection lost. Reconnecting every '
            '${PartySyncProtocol.reconnectDelay.inSeconds} seconds…',
    };

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Icon(icon, size: 30, color: color),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status.label,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      message,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (status == GuestStatus.downloading) ...[
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: guest.downloadProgress,
                minHeight: 10,
              ),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                '${(guest.downloadProgress * 100).round()}%',
                style: theme.textTheme.labelMedium,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SongCard extends StatelessWidget {
  const _SongCard({required this.guest});

  final GuestService guest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = guest.track;

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle(title: 'Song'),
          const SizedBox(height: 12),
          Text(
            track?.name ?? 'No song shared yet',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            track == null
                ? 'The host has not picked a song for this room.'
                : '${formatBytes(track.size)} · version ${track.version}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _DelayTrimCard extends StatelessWidget {
  const _DelayTrimCard({required this.guest});

  final GuestService guest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final value = guest.delayTrimMs;

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(
            title: 'Delay trim',
            subtitle:
                'Positive values start this device earlier (useful when it '
                'sounds behind); negative values start it later.',
            trailing: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                formatSignedMs(value),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          Slider(
            value: value,
            min: -300,
            max: 300,
            divisions: 120,
            label: formatSignedMs(value),
            onChanged: (next) => unawaited(guest.setDelayTrim(next)),
            onChangeEnd: (next) => unawaited(
              guest.setDelayTrim(next, persist: true),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('-300 ms', style: theme.textTheme.bodySmall),
              Text('0', style: theme.textTheme.bodySmall),
              Text('+300 ms', style: theme.textTheme.bodySmall),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Saved on this device with shared_preferences.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailsCard extends StatelessWidget {
  const _DetailsCard({
    required this.guest,
    required this.clock,
    required this.room,
  });

  final GuestService guest;
  final SyncClock clock;
  final RoomInfo room;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SectionCard(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        title: const Text('Details'),
        subtitle: Text(
          'Clock offset, round-trip time and connection info',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        children: [
          InfoRow(
            label: 'Clock offset',
            value: formatSignedMs(clock.offset.inMilliseconds),
          ),
          InfoRow(
            label: 'Round-trip time',
            value: '${clock.roundTripTime.inMilliseconds} ms',
          ),
          InfoRow(
            label: 'Host',
            value: '${room.hostName} (${room.hostIp}:${room.port})',
          ),
          InfoRow(label: 'This device', value: guest.deviceName),
          InfoRow(
            label: 'Song version',
            value: guest.track?.version.toString() ?? '—',
          ),
          InfoRow(
            label: 'Cached copy',
            value: guest.cachedVersion == guest.track?.version
                ? 'Yes'
                : 'No',
          ),
        ],
      ),
    );
  }
}
