import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../discovery.dart';
import '../guest_service.dart';
import '../host_service.dart';
import '../models.dart';
import '../sync_clock.dart';
import 'host_page.dart';
import 'join_page.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.hostService,
    required this.guestService,
    required this.discoveryService,
    required this.syncClock,
  });

  final HostService hostService;
  final GuestService guestService;
  final DiscoveryService discoveryService;
  final SyncClock syncClock;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _nameController = TextEditingController();
  bool _resolvingName = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDeviceName());
    unawaited(widget.discoveryService.start());
  }

  Future<void> _loadDeviceName() async {
    final name = await DeviceIdentity.resolveName();
    if (!mounted) return;
    setState(() {
      _nameController.text = name;
      _nameController.selection = TextSelection.collapsed(offset: name.length);
      _resolvingName = false;
    });
  }

  @override
  void dispose() {
    unawaited(widget.discoveryService.stop());
    _nameController.dispose();
    super.dispose();
  }

  String get _deviceName {
    final value = _nameController.text.trim();
    return value.isEmpty ? 'My device' : value;
  }

  void _createRoom() {
    HapticFeedback.lightImpact();
    final name = _deviceName;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HostPage(
          host: widget.hostService,
          roomName: "$name's Party",
          hostName: name,
        ),
      ),
    );
  }

  void _joinRoom([RoomInfo? room]) {
    HapticFeedback.lightImpact();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => JoinPage(
          discovery: widget.discoveryService,
          guest: widget.guestService,
          clock: widget.syncClock,
          deviceName: _deviceName,
          initialRoom: room,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 12),
                  const Center(child: PartySyncMark(size: 88)),
                  const SizedBox(height: 20),
                  Text(
                    'Party Sync',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Play the same song on every device, perfectly in sync.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  _ActionCard(
                    icon: Icons.add_circle_outline_rounded,
                    title: 'Create room',
                    subtitle: 'Host music and control every connected device.',
                    color: scheme.primary,
                    filled: true,
                    onTap: _createRoom,
                  ),
                  const SizedBox(height: 12),
                  _ActionCard(
                    icon: Icons.wifi_tethering_rounded,
                    title: 'Join room',
                    subtitle: 'Connect to a nearby room and listen in sync.',
                    color: scheme.primary,
                    filled: false,
                    onTap: () => _joinRoom(),
                  ),
                  const SizedBox(height: 20),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SectionLabel(
                          title: 'Your device',
                          subtitle: 'This name is shown to the host and other guests.',
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _nameController,
                          textInputAction: TextInputAction.done,
                          decoration: InputDecoration(
                            labelText: 'Device name',
                            hintText: 'e.g. Living room laptop',
                            prefixIcon: const Icon(Icons.badge_outlined),
                            suffixIcon: _resolvingName
                                ? const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  SectionLabel(
                    title: 'Rooms nearby',
                    subtitle: 'Discovered automatically on your Wi-Fi or hotspot.',
                    trailing: TextButton.icon(
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        unawaited(widget.discoveryService.rescan());
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Scan'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  ListenableBuilder(
                    listenable: widget.discoveryService,
                    builder: (context, _) {
                      final rooms = widget.discoveryService.rooms;
                      if (rooms.isEmpty) {
                        return const AppCard(
                          child: EmptyState(
                            icon: Icons.wifi_find_rounded,
                            title: 'No rooms found',
                            message: 'Make sure you are on the same Wi-Fi or hotspot, or join by IP.',
                          ),
                        );
                      }
                      return Column(
                        children: [
                          for (final room in rooms) ...[
                            _RoomCard(room: room, onTap: () => _joinRoom(room)),
                            const SizedBox(height: 12),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.filled,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final bool filled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = filled ? scheme.primary : scheme.surface;
    final fg = filled ? scheme.onPrimary : scheme.onSurface;
    final sub = filled ? scheme.onPrimary.withValues(alpha: 0.82) : scheme.onSurfaceVariant;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: filled ? scheme.primary : scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: filled ? scheme.onPrimary.withValues(alpha: 0.16) : scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: filled ? scheme.onPrimary : scheme.primary),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: fg)),
                    const SizedBox(height: 4),
                    Text(subtitle, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: sub)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(Icons.chevron_right_rounded, color: sub),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoomCard extends StatelessWidget {
  const _RoomCard({required this.room, required this.onTap});

  final RoomInfo room;
  final VoidCallback onTap;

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
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.speaker_group_outlined, color: scheme.secondary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(room.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      '${room.hostName} ? ${room.hostIp}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusChip(label: 'Live', color: scheme.secondary, background: scheme.secondaryContainer, icon: Icons.circle),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
