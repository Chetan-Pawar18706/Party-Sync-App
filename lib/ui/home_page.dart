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
                  Center(
                    child: Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(28),
                      ),
                      child: Icon(
                        Icons.speaker_group_rounded,
                        size: 44,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Party Sync',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Play the same song on every device — in sync, '
                    'over your Wi-Fi.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 28),
                  SectionCard(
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
                          icon: const Icon(Icons.wifi_tethering),
                          label: const Text('Create Room (Host)'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(64),
                            textStyle: theme.textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: _joinRoom,
                          icon: const Icon(Icons.group_add_outlined),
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
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 5),
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
