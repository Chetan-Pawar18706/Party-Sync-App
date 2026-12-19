import 'dart:async';

import 'package:flutter/foundation.dart';

/// NTP-style clock synchronisation with the host.
///
/// All scheduling and offset math uses a single monotonic [Stopwatch]. Wall
/// clock time is never used to decide when audio starts.
///
/// Protocol:
/// - guest sends `{"t":"ping","c":localMs}`
/// - host replies `{"t":"pong","c":c,"s":hostMs}`
/// - `offset = hostMs + rtt/2 - receivedLocalMs` (hostClock - localClock)
///
/// On [start] and then every [roundInterval] the guest fires a burst of
/// [pingsPerRound] pings spaced [pingSpacing] apart. Samples whose round trip
/// is more than twice the fastest sample in the burst are discarded; the
/// remaining offsets are ranked by round trip and the median of the best three
/// becomes the offset estimate.
class SyncClock extends ChangeNotifier {
  SyncClock({
    this.roundInterval = const Duration(seconds: 10),
    this.pingSpacing = const Duration(milliseconds: 80),
    this.pingsPerRound = 12,
    Stopwatch? stopwatch,
    DateTime Function()? now,
    int Function()? nowMs,
  }) : _stopwatch = stopwatch ?? (Stopwatch()..start()) {
    final int Function()? injectedNow =
        nowMs ?? (now == null ? null : () => now().millisecondsSinceEpoch);
    _readNowMs = injectedNow ?? (() => _stopwatch.elapsedMilliseconds);
  }

  /// How often a new burst of pings is sent.
  final Duration roundInterval;

  /// Delay between two pings inside a burst.
  final Duration pingSpacing;

  /// Number of pings per burst.
  final int pingsPerRound;

  final Stopwatch _stopwatch;
  late final int Function() _readNowMs;

  /// Fractionally precise offset for one completed round trip.
  ///
  /// `offset = hostMs + rtt / 2 - receivedLocalMs`, where
  /// `rtt = receivedLocalMs - sentLocalMs`. The host timestamp is assumed to be
  /// taken halfway through the round trip. Kept as a [Duration] for API
  /// compatibility with the first version of the app.
  static Duration offsetFromSample({
    required int hostMs,
    required int roundTripMs,
    required int receivedLocalMs,
  }) {
    final offsetMs = hostMs + (roundTripMs / 2) - receivedLocalMs;
    return Duration(microseconds: (offsetMs * 1000).round());
  }

  /// Integer-millisecond variant used by the sync engine.
  static int offsetMsFromSample({
    required int hostMs,
    required int roundTripMs,
    required int receivedLocalMs,
  }) {
    return (offsetFromSample(
      hostMs: hostMs,
      roundTripMs: roundTripMs,
      receivedLocalMs: receivedLocalMs,
    ).inMicroseconds / 1000).round();
  }

  /// Kept for callers written against the old "best sample" API.
  static bool isBetterSample({
    required int roundTripMs,
    required int? bestRoundTripMs,
  }) {
    if (roundTripMs < 0) return false;
    return bestRoundTripMs == null || roundTripMs < bestRoundTripMs;
  }

  /// A sample with more than twice the burst's minimum round trip is noise.
  static bool isUsableRtt({
    required int roundTripMs,
    required int minRoundTripMs,
  }) {
    if (roundTripMs < 0 || minRoundTripMs <= 0) return false;
    return roundTripMs <= minRoundTripMs * 2;
  }

  /// Median of the three samples with the lowest round trip.
  static int medianOfBest3(List<int> offsets, List<int> rtts) {
    if (offsets.isEmpty) return 0;
    final pairs = <({int offset, int rtt})>[];
    for (var i = 0; i < offsets.length && i < rtts.length; i++) {
      pairs.add((offset: offsets[i], rtt: rtts[i]));
    }
    pairs.sort((a, b) => a.rtt.compareTo(b.rtt));
    final best = pairs.take(3).map((e) => e.offset).toList()..sort();
    final mid = best.length ~/ 2;
    if (best.length.isOdd) return best[mid];
    return ((best[mid - 1] + best[mid]) / 2).round();
  }

  Duration _offset = Duration.zero;
  Duration _roundTripTime = Duration.zero;
  int _jitterMs = 0;

  void Function(int localMs)? _sendPing;
  Timer? _roundTimer;
  Timer? _pingTimer;
  final Map<int, int> _pendingPings = <int, int>{};
  final List<int> _roundOffsets = <int>[];
  final List<int> _roundRtts = <int>[];
  int _pingsRemaining = 0;
  bool _running = false;
  bool _disposed = false;
  bool _hasSample = false;
  Completer<void> _firstSampleCompleter = Completer<void>();

  /// `hostClock - localClock`.
  Duration get offset => _offset;

  /// Integer-millisecond form of [offset].
  int get offsetMs => _offset.inMilliseconds;

  /// Round-trip time of the fastest usable sample in the last burst.
  Duration get roundTripTime => _roundTripTime;

  int get roundTripTimeMs => _roundTripTime.inMilliseconds;

  /// Spread between the fastest and slowest usable sample in the last burst.
  int get jitterMs => _jitterMs;

  bool get isRunning => _running;

  /// Whether this clock run has received a valid pong sample.
  bool get hasSample => _hasSample;

  /// Monotonic milliseconds from the single app stopwatch.
  int nowMs() => _readNowMs();

  /// Best guess of the current host time, as monotonic milliseconds.
  int hostNowMs() => nowMs() + offsetMs;

  /// Compatibility helper. The returned [DateTime] is built from monotonic
  /// milliseconds; scheduling never uses it.
  DateTime hostNow() =>
      DateTime.fromMillisecondsSinceEpoch(hostNowMs(), isUtc: true);

  /// Completes after the first valid pong in the current run, or after
  /// [timeout] so a room that ignores pings cannot block playback forever.
  Future<bool> waitForFirstSample({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_hasSample) return true;
    try {
      await _firstSampleCompleter.future.timeout(timeout);
    } on TimeoutException {
      return _hasSample;
    }
    return _hasSample;
  }

  /// Starts (or restarts) the periodic burst sender. [sendPing] must encode
  /// the given local timestamp into a `{"t":"ping","c":localMs}` message.
  void start(void Function(int localMs) sendPing) {
    if (_disposed) return;
    stop(keepSample: false);
    _sendPing = sendPing;
    _running = true;
    _hasSample = false;
    _firstSampleCompleter = Completer<void>();
    _startBurst();
    _roundTimer = Timer.periodic(roundInterval, (_) => _startBurst());
  }

  void _startBurst() {
    if (!_running || _disposed) return;
    _pingTimer?.cancel();
    _pendingPings.clear();
    _roundOffsets.clear();
    _roundRtts.clear();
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
    final localMs = nowMs();
    _pendingPings[localMs] = (_pendingPings[localMs] ?? 0) + 1;
    _sendPing?.call(localMs);
  }

  /// Handles a `{"t":"pong","c":...,"s":...}` from the host.
  void handlePong(int clientMs, int hostMs) {
    if (!_running || _disposed) return;
    final outstanding = _pendingPings[clientMs];
    if (outstanding == null || outstanding <= 0) return;
    if (outstanding == 1) {
      _pendingPings.remove(clientMs);
    } else {
      _pendingPings[clientMs] = outstanding - 1;
    }

    final localNowMs = nowMs();
    final rttMs = localNowMs - clientMs;
    if (rttMs < 0) return;

    _roundOffsets.add(
      offsetMsFromSample(
        hostMs: hostMs,
        roundTripMs: rttMs,
        receivedLocalMs: localNowMs,
      ),
    );
    _roundRtts.add(rttMs);

    final minRtt = _roundRtts.reduce((a, b) => a < b ? a : b);
    final usableOffsets = <int>[];
    final usableRtts = <int>[];
    for (var i = 0; i < _roundRtts.length; i++) {
      if (isUsableRtt(
        roundTripMs: _roundRtts[i],
        minRoundTripMs: minRtt,
      )) {
        usableOffsets.add(_roundOffsets[i]);
        usableRtts.add(_roundRtts[i]);
      }
    }
    if (usableOffsets.isEmpty) return;

    _offset = Duration(milliseconds: medianOfBest3(usableOffsets, usableRtts));
    final sortedRtts = List<int>.from(usableRtts)..sort();
    _roundTripTime = Duration(milliseconds: sortedRtts.first);
    _jitterMs = sortedRtts.last - sortedRtts.first;
    if (!_hasSample) {
      _hasSample = true;
      if (!_firstSampleCompleter.isCompleted) {
        _firstSampleCompleter.complete();
      }
    }
    _notify();
  }

  /// Stops pinging. By default the last offset/RTT is kept for playback.
  void stop({bool keepSample = true}) {
    _running = false;
    _roundTimer?.cancel();
    _roundTimer = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    _pendingPings.clear();
    _roundOffsets.clear();
    _roundRtts.clear();
    _pingsRemaining = 0;
    _sendPing = null;
    if (!keepSample) {
      _hasSample = false;
      _firstSampleCompleter = Completer<void>();
    } else if (!_firstSampleCompleter.isCompleted) {
      _firstSampleCompleter.complete();
    }
  }

  void reset() {
    _offset = Duration.zero;
    _roundTripTime = Duration.zero;
    _jitterMs = 0;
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
    stop(keepSample: false);
    super.dispose();
  }
}
