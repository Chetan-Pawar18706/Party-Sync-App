import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../guest_service.dart';
import '../models.dart';
import '../sync_clock.dart';
import 'widgets.dart';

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
    HapticFeedback.lightImpact();
    unawaited(widget.guest.leave());
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text('Connected to ${widget.room.name}', overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListenableBuilder(
              listenable: _listenable,
              builder: (context, _) {
                final guest = widget.guest;
                final status = guest.status;
                final error = guest.errorMessage;
                final statusColor = _statusColor(status, scheme);
                final statusIcon = _statusIcon(status);
                final showEqualizer = status == GuestStatus.playing;

                return ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (error != null) ...[
                      ErrorBanner(message: error, onDismiss: guest.clearError),
                      const SizedBox(height: 12),
                    ],
                    AppCard(
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text('Session status', style: theme.textTheme.titleMedium),
                              ),
                              StatusChip(
                                label: status.label,
                                icon: statusIcon,
                                color: statusColor,
                                background: statusColor.withValues(alpha: 0.10),
                              ),
                            ],
                          ),
                          const SizedBox(height: 24),
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 250),
                            curve: Curves.easeOut,
                            width: 160,
                            height: 160,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: statusColor.withValues(alpha: 0.08),
                              border: Border.all(color: statusColor, width: 3),
                            ),
                            child: Center(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 250),
                                child: status == GuestStatus.downloading
                                    ? Column(
                                        key: const ValueKey('downloading'),
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.downloading_rounded, color: statusColor, size: 34),
                                          const SizedBox(height: 8),
                                          Text('${(guest.downloadProgress * 100).round()}%', style: theme.textTheme.titleMedium?.copyWith(color: statusColor)),
                                        ],
                                      )
                                    : Column(
                                        key: ValueKey(status.name),
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          EqualizerBars(active: showEqualizer, color: statusColor, minHeight: 10, maxHeight: 36, width: 6, gap: 5),
                                          const SizedBox(height: 12),
                                          Text(
                                            showEqualizer ? 'In sync' : status.label,
                                            style: theme.textTheme.labelLarge?.copyWith(color: statusColor),
                                          ),
                                        ],
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            guest.songName ?? 'Waiting for the host to pick a song',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _statusMessage(status, guest, widget.room),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Offset ${formatSignedMs(widget.clock.offset.inMilliseconds)} ? RTT ${widget.clock.roundTripTime.inMilliseconds} ms',
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          if (status == GuestStatus.downloading) ...[
                            const SizedBox(height: 16),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(value: guest.downloadProgress, minHeight: 8),
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Text('${(guest.downloadProgress * 100).round()}%', style: theme.textTheme.labelMedium),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: SectionLabel(
                                  title: 'Delay trim',
                                  subtitle: 'Adjust this device if it sounds early or late.',
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: scheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  formatSignedMs(guest.delayTrimMs),
                                  style: theme.textTheme.labelMedium?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: guest.delayTrimMs,
                            min: -300,
                            max: 300,
                            divisions: 120,
                            label: formatSignedMs(guest.delayTrimMs),
                            onChanged: (v) => unawaited(guest.setDelayTrim(v)),
                            onChangeEnd: (v) => unawaited(guest.setDelayTrim(v, persist: true)),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('-300 ms', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                              Text('0', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                              Text('+300 ms', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Positive starts this device earlier. Negative starts it later. The value is saved on this device.',
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () {
                                HapticFeedback.lightImpact();
                                unawaited(guest.setDelayTrim(0, persist: true));
                              },
                              icon: const Icon(Icons.restart_alt_rounded, size: 18),
                              label: const Text('Reset to 0'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    AppCard(
                      padding: EdgeInsets.zero,
                      child: Theme(
                        data: theme.copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          tilePadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                          childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                          leading: Icon(Icons.info_outline_rounded, color: scheme.primary),
                          title: const Text('Details'),
                          subtitle: Text('Connection and sync info', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                          children: [
                            InfoRow(label: 'Room', value: widget.room.name),
                            InfoRow(label: 'Host', value: '${widget.room.hostName} (${widget.room.hostIp}:${widget.room.port})'),
                            InfoRow(label: 'This device', value: guest.deviceName),
                            InfoRow(label: 'Clock offset', value: formatSignedMs(widget.clock.offset.inMilliseconds)),
                            InfoRow(label: 'Round-trip time', value: '${widget.clock.roundTripTime.inMilliseconds} ms'),
                            InfoRow(label: 'Song version', value: guest.track?.version.toString() ?? '?'),
                            InfoRow(label: 'Cached copy', value: guest.cachedVersion == guest.track?.version && guest.track != null ? 'Yes' : 'No'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    SecondaryButton(
                      label: 'Leave room',
                      icon: Icons.logout_rounded,
                      danger: true,
                      onPressed: _leave,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Color _statusColor(GuestStatus status, ColorScheme scheme) {
    return switch (status) {
      GuestStatus.playing => scheme.secondary,
      GuestStatus.ready => scheme.secondary,
      GuestStatus.paused => scheme.primary,
      GuestStatus.connecting => scheme.tertiary,
      GuestStatus.syncingClock => scheme.tertiary,
      GuestStatus.downloading => scheme.tertiary,
      GuestStatus.disconnected => scheme.error,
    };
  }

  IconData _statusIcon(GuestStatus status) {
    return switch (status) {
      GuestStatus.connecting => Icons.wifi_tethering_rounded,
      GuestStatus.syncingClock => Icons.sync_rounded,
      GuestStatus.downloading => Icons.download_rounded,
      GuestStatus.ready => Icons.check_circle_outline_rounded,
      GuestStatus.playing => Icons.graphic_eq_rounded,
      GuestStatus.paused => Icons.pause_circle_outline_rounded,
      GuestStatus.disconnected => Icons.link_off_rounded,
    };
  }

  String _statusMessage(GuestStatus status, GuestService guest, RoomInfo room) {
    return switch (status) {
      GuestStatus.connecting => 'Reaching ${room.hostName} at ${room.hostIp}:${room.port}?',
      GuestStatus.syncingClock => 'Measuring clock offset with the host?',
      GuestStatus.downloading => '${guest.songName ?? 'Song'} ? ${(guest.downloadProgress * 100).round()}%',
      GuestStatus.ready => 'Song ready. Waiting for the host to press play.',
      GuestStatus.playing => 'Playing in sync with ${room.hostName}.',
      GuestStatus.paused => 'The host paused playback.',
      GuestStatus.disconnected => 'Connection lost. Reconnecting every ${PartySyncProtocol.reconnectDelay.inSeconds} seconds?',
    };
  }
}
