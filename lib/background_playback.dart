import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the Android app in a foreground service for the whole party session.
///
/// The audio itself is decoded by just_audio's native player. What Android may
/// otherwise do is freeze the Dart isolate (and with it the clock-sync and
/// drift-correction timers) once the screen goes off. Holding a foreground
/// service keeps the process and those timers alive, so playback and sync keep
/// running in the background.
///
/// This is a no-op on every other platform, and failures are always non-fatal:
/// playback works even if the service cannot be started.
class BackgroundPlayback {
  BackgroundPlayback._();

  static const MethodChannel _channel = MethodChannel('party_sync/background');

  static bool _running = false;

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Starts the foreground service once per session. Repeated calls are cheap.
  static Future<void> start() async {
    if (!_isAndroid || _running) return;
    _running = true;
    try {
      await _channel.invokeMethod<bool>('requestNotificationPermission');
      if (!_running) return;
      await _channel.invokeMethod<void>('start');
    } on MissingPluginException {
      _running = false;
    } catch (_) {
      // Best effort: some OEMs refuse foreground services from the background.
      // The audio player keeps working regardless.
      _running = false;
    }
  }

  /// Stops the foreground service when the party session really ends.
  static Future<void> stop() async {
    if (!_isAndroid || !_running) return;
    _running = false;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {
      // Nothing left to clean up.
    }
  }
}
