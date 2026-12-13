import 'dart:async';

import 'package:flutter/foundation.dart';

/// NTP-style clock synchronisation with the host.
///
/// Protocol:
/// - guest sends `{"t":"ping","c":localMs}`
/// - host replies `{"t":"pong","c":c,"s":hostMs}`
/// - `offset = hostMs + rtt/2 - localNow` (i.e. hostClock - localClock)
///
/// On [start] and then every [roundInterval] the guest fires a burst of
/// [pingsPerRound] pings spaced [pingSpacing] apart. Within a burst only the
/// sample with the lowest round-trip time is used.
class SyncClock extends ChangeNotifier {
  SyncClock({
    this.roundInterval = const Duration(seconds: 30),
    this.pingSpacing = const Duration(milliseconds: 100),
    this.pingsPerRound = 10,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// How often a new burst of pings is sent.
  final Duration roundInterval;

  /// Delay between two pings inside a burst.
  final Duration pingSpacing;

  /// Number of pings per burst.
  final int pingsPerRound;

  /// Injectable wall clock, so tests can control the round-trip timing.
  final DateTime Function() _now;

  /// Offset estimate (`hostClock - localClock`) for one completed round trip.
  ///
  /// `offset = hostMs + rtt / 2 - receivedLocalMs`, where
  /// `rtt = receivedLocalMs - sentLocalMs`. The host timestamp is assumed to be
  /// taken halfway through the round trip.
  static Duration offsetFromSample({
    required int hostMs,
    required int roundTripMs,
    required int receivedLocalMs,
  }) {
    final offsetMs = hostMs + (roundTripMs / 2) - receivedLocalMs;
    return Duration(microseconds: (offsetMs * 1000).round());
  }

  /// Whether a pong with [roundTripMs] should replace the current best sample.
  ///
  /// Negative round trips are impossible and are ignored; equal or worse
  /// samples are discarded so the burst keeps only its lowest-latency sample.
  static bool isBetterSample({
    required int roundTripMs,
    required int? bestRoundTripMs,
  }) {
    if (roundTripMs < 0) return false;
    return bestRoundTripMs == null || roundTripMs < bestRoundTripMs;
  }

  Duration _offset = Duration.zero;
  Duration _roundTripTime = Duration.zero;
  int? _bestRttMs;

  void Function(int localMs)? _sendPing;
  Timer? _roundTimer;
  Timer? _pingTimer;
  final Set<int> _pendingPings = <int>{};
  int _pingsRemaining = 0;
  bool _running = false;
  bool _disposed = false;
  bool _hasSample = false;
  Completer<void> _firstSampleCompleter = Completer<void>();

  /// `hostClock - localClock`.
  Duration get offset => _offset;

  /// Round-trip time of the best sample of the last burst.
  Duration get roundTripTime => _roundTripTime;

  bool get isRunning => _running;

  /// Whether this clock run has received a valid pong sample.
  bool get hasSample => _hasSample;

  /// Completes after the first valid pong in the current run.
  Future<void> waitForFirstSample() async {
    if (_hasSample) return;
    await _firstSampleCompleter.future;
  }

  /// Best guess of the current host time.
  DateTime hostNow() => _now().add(_offset);

  /// Starts (or restarts) the periodic burst sender. [sendPing] must encode
  /// the given local timestamp into a `{"t":"ping","c":localMs}` message.
  void start(void Function(int localMs) sendPing) {
    if (_disposed) return;
    stop();
    _hasSample = false;
    _firstSampleCompleter = Completer<void>();
    _sendPing = sendPing;
    _running = true;
    _startBurst();
    _roundTimer = Timer.periodic(roundInterval, (_) => _startBurst());
  }

  void _startBurst() {
    if (!_running || _disposed) return;
    _pingTimer?.cancel();
    _pendingPings.clear();
    _bestRttMs = null;
    _pingsRemaining = pingsPerRound;
    _sendPingNow();
    _pingTimer = Timer.periodic(pingSpacing, (_) => _sendPingNow());
  }

  void _sendPingNow() {
    if (!_running || _disposed) return;
    if (_pingsRemaining <= 0) {
      _pingTimer?.cancel();
      _pingTimer = null;
      return;
    }
    _pingsRemaining--;
    final localMs = _now().millisecondsSinceEpoch;
    _pendingPings.add(localMs);
    _sendPing?.call(localMs);
  }

  /// Handles a `{"t":"pong","c":...,"s":...}` from the host.
  void handlePong(int clientMs, int hostMs) {
    if (!_running || _disposed) return;
    if (!_pendingPings.remove(clientMs)) return;

    final localNowMs = _now().millisecondsSinceEpoch;
    final rttMs = localNowMs - clientMs;
    if (!SyncClock.isBetterSample(
      roundTripMs: rttMs,
      bestRoundTripMs: _bestRttMs,
    )) {
      return;
    }

    _bestRttMs = rttMs;
    _offset = SyncClock.offsetFromSample(
      hostMs: hostMs,
      roundTripMs: rttMs,
      receivedLocalMs: localNowMs,
    );
    if (!_hasSample) {
      _hasSample = true;
      _firstSampleCompleter.complete();
    }
    _roundTripTime = Duration(milliseconds: rttMs);
    _notify();
  }

  /// Stops pinging but keeps the last offset/RTT (useful while reconnecting).
  void stop() {
    _running = false;
    _hasSample = false;
    if (!_firstSampleCompleter.isCompleted) {
      _firstSampleCompleter.complete();
    }
    _roundTimer?.cancel();
    _roundTimer = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    _pendingPings.clear();
    _pingsRemaining = 0;
    _bestRttMs = null;
    _sendPing = null;
  }

  void reset() {
    _offset = Duration.zero;
    _roundTripTime = Duration.zero;
    _bestRttMs = null;
    _hasSample = false;
    _firstSampleCompleter = Completer<void>();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
