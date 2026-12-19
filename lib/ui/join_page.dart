import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../discovery.dart';
import '../guest_service.dart';
import '../models.dart';
import '../sync_clock.dart';
import 'guest_page.dart';
import 'widgets.dart';

class JoinPage extends StatefulWidget {
  const JoinPage({
    super.key,
    required this.discovery,
    required this.guest,
    required this.clock,
    required this.deviceName,
    this.initialRoom,
  });

  final DiscoveryService discovery;
  final GuestService guest;
  final SyncClock clock;
  final String deviceName;
  final RoomInfo? initialRoom;

  @override
  State<JoinPage> createState() => _JoinPageState();
}

class _JoinPageState extends State<JoinPage> {
  final TextEditingController _ipController = TextEditingController();
  bool _joining = false;
  bool _showManual = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.discovery.start());
    final initial = widget.initialRoom;
    if (initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _join(initial);
      });
    }
  }

  @override
  void dispose() {
    unawaited(widget.discovery.stop());
    _ipController.dispose();
    super.dispose();
  }

  void _join(RoomInfo room) {
    if (_joining) return;
    HapticFeedback.lightImpact();
    setState(() => _joining = true);
    unawaited(widget.guest.connect(room, deviceName: widget.deviceName));
    unawaited(widget.discovery.stop());
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => GuestPage(guest: widget.guest, clock: widget.clock, room: room),
            ),
          )
          .then((_) {
        if (!mounted) return;
        setState(() => _joining = false);
        unawaited(widget.discovery.start());
      }),
    );
  }

  void _joinManual() {
    final ip = _ipController.text.trim();
    if (!_isValidIpv4(ip)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid IPv4 address, for example 192.168.1.24.')),
      );
      return;
    }
    _join(
      RoomInfo(
        id: 'manual:$ip',
        name: 'Manual room',
        hostName: 'Host at $ip',
        hostIp: ip,
        port: PartySyncProtocol.httpPort,
        lastSeen: DateTime.now(),
      ),
    );
  }

  bool _isValidIpv4(String value) {
    final parts = value.split('.');
    if (parts.length != 4) return false;
    for (final part in parts) {
      final number = int.tryParse(part);
      if (number == null || number < 0 || number > 255) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Join room'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton.icon(
              onPressed: () {
                HapticFeedback.lightImpact();
                unawaited(widget.discovery.rescan());
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Scan again'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListenableBuilder(
              listenable: widget.discovery,
              builder: (context, _) {
                final rooms = widget.discovery.rooms;
                final error = widget.discovery.errorMessage;
                return ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (error != null) ...[
                      ErrorBanner(message: error, onDismiss: widget.discovery.clearError),
                      const SizedBox(height: 12),
                    ],
                    const SectionLabel(
                      title: 'Available rooms',
                      subtitle: 'Tap a room to join. Rooms appear automatically on the same network.',
                    ),
                    const SizedBox(height: 12),
                    if (rooms.isEmpty)
                      const AppCard(
                        child: EmptyState(
                          icon: Icons.speaker_group_outlined,
                          title: 'No rooms found',
                          message: 'Make sure you are on the same Wi-Fi or hotspot. You can also enter the host IP manually below.',
                        ),
                      )
                    else
                      for (final room in rooms) ...[
                        _RoomTile(room: room, onTap: _joining ? null : () => _join(room)),
                        const SizedBox(height: 12),
                      ],
                    const SizedBox(height: 8),
                    AppCard(
                      padding: EdgeInsets.zero,
                      child: Theme(
                        data: theme.copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          initiallyExpanded: _showManual,
                          onExpansionChanged: (v) => setState(() => _showManual = v),
                          tilePadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                          childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                          leading: Icon(Icons.lan_outlined, color: scheme.primary),
                          title: const Text('Enter host IP'),
                          subtitle: Text('Use this if discovery does not find the room.', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                          children: [
                            TextField(
                              controller: _ipController,
                              autocorrect: false,
                              enableSuggestions: false,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _joinManual(),
                              decoration: const InputDecoration(
                                labelText: 'Host IP address',
                                hintText: '192.168.1.24',
                                prefixIcon: Icon(Icons.router_outlined),
                              ),
                            ),
                            const SizedBox(height: 12),
                            PrimaryButton(
                              label: 'Join with IP',
                              icon: Icons.login_rounded,
                              onPressed: _joining ? null : _joinManual,
                            ),
                          ],
                        ),
                      ),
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
}

class _RoomTile extends StatelessWidget {
  const _RoomTile({required this.room, required this.onTap});

  final RoomInfo room;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.music_note_rounded, color: scheme.primary),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(room.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text('Host: ${room.hostName}', maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Text(room.hostIp, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              StatusChip(label: 'Live', icon: Icons.circle, color: scheme.secondary, background: scheme.secondaryContainer),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
