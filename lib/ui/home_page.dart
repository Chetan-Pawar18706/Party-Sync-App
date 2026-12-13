import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../discovery.dart';
import '../guest_service.dart';
import '../host_service.dart';
import '../models.dart';
import '../sync_clock.dart';
import 'host_page.dart';
import 'join_page.dart';
import 'widgets.dart';

/// Landing screen: pick a device name, then host or join a room.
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
    _nameController.dispose();
    super.dispose();
  }

  String get _deviceName {
    final value = _nameController.text.trim();
    return value.isEmpty ? 'My device' : value;
  }

  void _createRoom() {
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

  void _joinRoom() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => JoinPage(
          discovery: widget.discoveryService,
          guest: widget.guestService,
          clock: widget.syncClock,
          deviceName: _deviceName,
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
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: PartySyncMark(size: 96)),
                  const SizedBox(height: 18),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 16,
                            color: scheme.onSecondaryContainer,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            'MUSIC, IN PERFECT SYNC',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSecondaryContainer,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Party Sync',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'One song. Every speaker. Perfectly together over Wi-Fi.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SectionCard(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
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
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                        ),
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed: _createRoom,
                          icon: const Icon(Icons.graphic_eq_rounded),
                          label: const Text('Create Room (Host)'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(64),
                            textStyle: theme.textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: _joinRoom,
                          icon: const Icon(Icons.headphones_rounded),
                          label: const Text('Join Room'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(64),
                            textStyle: theme.textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 16,
                    runSpacing: 8,
                    children: [
                      _Feature(icon: Icons.wifi, label: 'Local Wi-Fi'),
                      _Feature(icon: Icons.cloud_off, label: 'No internet'),
                      _Feature(icon: Icons.lock_outline, label: 'No accounts'),
                    ],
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

class _Feature extends StatelessWidget {
  const _Feature({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: theme.colorScheme.secondary),
          const SizedBox(width: 7),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
