import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:material_ui/material_ui.dart';

import 'discovery.dart';
import 'guest_service.dart';
import 'host_service.dart';
import 'sync_clock.dart';
import 'ui/home_page.dart';
import 'ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // just_audio uses media_kit (libmpv) on desktop. Android keeps ExoPlayer.
  JustAudioMediaKit.ensureInitialized();

  runApp(const PartySyncApp());
}

class PartySyncApp extends StatefulWidget {
  const PartySyncApp({super.key});

  @override
  State<PartySyncApp> createState() => _PartySyncAppState();
}

class _PartySyncAppState extends State<PartySyncApp> {
  late final HostService _hostService;
  late final GuestService _guestService;
  late final DiscoveryService _discoveryService;
  late final SyncClock _syncClock;

  @override
  void initState() {
    super.initState();
    _syncClock = SyncClock();
    _hostService = HostService();
    // The guest service drives the clock; the UI reads the same instance.
    _guestService = GuestService(clock: _syncClock);
    _discoveryService = DiscoveryService();
  }

  @override
  void dispose() {
    _hostService.dispose();
    _guestService.dispose();
    _discoveryService.dispose();
    _syncClock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Party Sync',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      home: HomePage(
        hostService: _hostService,
        guestService: _guestService,
        discoveryService: _discoveryService,
        syncClock: _syncClock,
      ),
    );
  }
}
