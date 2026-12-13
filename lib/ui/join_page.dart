import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../discovery.dart';
import '../guest_service.dart';
import '../models.dart';
import '../sync_clock.dart';
import 'guest_page.dart';
import 'widgets.dart';

/// Discovers rooms on the local network or joins one by IP address.
class JoinPage extends StatefulWidget {
  const JoinPage({
    super.key,
    required this.discovery,
    required this.guest,
    required this.clock,
    required this.deviceName,
  });

  final DiscoveryService discovery;
  final GuestService guest;
  final SyncClock clock;
  final String deviceName;

  @override
  State<JoinPage> createState() => _JoinPageState();
}

class _JoinPageState extends State<JoinPage> {
  final TextEditingController _ipController = TextEditingController();
  bool _joining = false;
  bool _rescanning = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.discovery.start());
  }

  @override
  void dispose() {
    unawaited(widget.discovery.stop());
    _ipController.dispose();
    super.dispose();
  }

  void _join(RoomInfo room) {
    if (_joining) return;
    setState(() => _joining = true);

    unawaited(widget.guest.connect(room, deviceName: widget.deviceName));
    unawaited(widget.discovery.stop());

    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => GuestPage(
                guest: widget.guest,
                clock: widget.clock,
                room: room,
              ),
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
        const SnackBar(
          content: Text(
            'Enter a valid IPv4 address, for example 192.168.1.24.',
          ),
        ),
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

  Future<void> _rescan() async {
    setState(() => _rescanning = true);
    await widget.discovery.rescan();
    if (!mounted) return;
    setState(() => _rescanning = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.discovery,
      builder: (context, _) {
        final discovery = widget.discovery;
        final rooms = discovery.rooms;
        final error = discovery.errorMessage;

        return Scaffold(
          appBar: AppBar(title: const PartySyncTitle(title: 'Join a room')),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    SectionCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SectionTitle(
                            title: 'Connect with an IP address',
                            icon: Icons.lan_rounded,
                            subtitle:
                                'Use this when the host room does not appear '
                                'in the list below.',
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _ipController,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _joinManual(),
                            decoration: const InputDecoration(
                              labelText: 'Host IP address',
                              hintText: '192.168.1.24',
                              prefixIcon: Icon(Icons.lan_outlined),
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _joining ? null : _joinManual,
                            icon: const Icon(Icons.login),
                            label: const Text('Join with IP'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(52),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    SectionCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionTitle(
                            title: 'Rooms on your Wi-Fi',
                            icon: Icons.wifi_tethering_rounded,
                            subtitle: discovery.isScanning
                                ? 'Listening for hosts on UDP port '
                                      '${PartySyncProtocol.discoveryPort}.'
                                : 'Discovery is stopped.',
                            trailing: TextButton.icon(
                              onPressed: _rescanning ? null : _rescan,
                              icon: _rescanning
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.refresh),
                              label: const Text('Scan again'),
                            ),
                          ),
                          if (error != null) ...[
                            const SizedBox(height: 12),
                            ErrorBanner(
                              message: error,
                              onDismiss: discovery.clearError,
                            ),
                          ],
                          const SizedBox(height: 8),
                          if (rooms.isEmpty)
                            const EmptyState(
                              icon: Icons.wifi_find,
                              title: 'No rooms found yet',
                              message:
                                  'Ask the host to create a room on the same '
                                  'Wi-Fi, then tap Scan again. Rooms disappear '
                                  'after 4 seconds without a heartbeat.',
                            )
                          else
                            for (final room in rooms)
                              _RoomTile(
                                room: room,
                                onTap: _joining ? null : () => _join(room),
                              ),
                        ],
                      ),
                    ),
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

class _RoomTile extends StatelessWidget {
  const _RoomTile({required this.room, required this.onTap});

  final RoomInfo room;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(top: 10),
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        leading: CircleAvatar(
          backgroundColor: scheme.primaryContainer,
          child: Icon(
            Icons.graphic_eq_rounded,
            color: scheme.onPrimaryContainer,
          ),
        ),
        title: Text(
          room.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          'Host: ${room.hostName} · ${room.hostIp}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
