import 'package:flutter_test/flutter_test.dart';
import 'package:party_sync/sync_clock.dart';

class _FakeMonotonicClock {
  _FakeMonotonicClock(this.ms);
  int ms;
}

void main() {
  group('SyncClock.offsetFromSample', () {
    test('zero round trip returns host minus local', () {
      expect(
        SyncClock.offsetFromSample(
          hostMs: 10500,
          roundTripMs: 0,
          receivedLocalMs: 10000,
        ),
        const Duration(milliseconds: 500),
      );
    });

    test('adds half the round trip to the host timestamp', () {
      expect(
        SyncClock.offsetFromSample(
          hostMs: 6010,
          roundTripMs: 20,
          receivedLocalMs: 1020,
        ),
        const Duration(seconds: 5),
      );
    });

    test('supports a guest clock that is ahead of the host', () {
      expect(
        SyncClock.offsetFromSample(
          hostMs: 7000,
          roundTripMs: 10,
          receivedLocalMs: 10005,
        ),
        const Duration(seconds: -3),
      );
    });

    test('keeps sub-millisecond precision for odd round trips', () {
      expect(
        SyncClock.offsetFromSample(
          hostMs: 2000,
          roundTripMs: 3,
          receivedLocalMs: 1003,
        ),
        const Duration(microseconds: 998500),
      );
      expect(
        SyncClock.offsetMsFromSample(
          hostMs: 2000,
          roundTripMs: 3,
          receivedLocalMs: 1003,
        ),
        999,
      );
    });
  });

  group('SyncClock.isBetterSample', () {
    test('accepts the first valid sample', () {
      expect(
        SyncClock.isBetterSample(roundTripMs: 50, bestRoundTripMs: null),
        isTrue,
      );
    });

    test('rejects equal, worse, or negative samples', () {
      expect(
        SyncClock.isBetterSample(roundTripMs: 50, bestRoundTripMs: 50),
        isFalse,
      );
      expect(
        SyncClock.isBetterSample(roundTripMs: 80, bestRoundTripMs: 50),
        isFalse,
      );
      expect(
        SyncClock.isBetterSample(roundTripMs: -1, bestRoundTripMs: null),
        isFalse,
      );
    });
  });

  group('SyncClock V2 sampling', () {
    test('rejects round trips over twice the minimum', () {
      expect(
        SyncClock.isUsableRtt(roundTripMs: 180, minRoundTripMs: 90),
        isTrue,
      );
      expect(
        SyncClock.isUsableRtt(roundTripMs: 220, minRoundTripMs: 90),
        isFalse,
      );
    });

    test('median of best three ignores slow outliers', () {
      final offset = SyncClock.medianOfBest3(
        [100, 105, 102, 900, 950],
        [50, 52, 51, 400, 420],
      );
      expect(offset, 102);
    });

    test('median works with two usable samples', () {
      expect(
        SyncClock.medianOfBest3([100, 200], [40, 60]),
        150,
      );
    });

    test('monotonic scheduling never reads the wall clock', () async {
      final fake = _FakeMonotonicClock(1000);
      final clock = SyncClock(nowMs: () => fake.ms);
      addTearDown(clock.dispose);

      expect(clock.nowMs(), 1000);
      fake.ms = 8000;
      expect(clock.nowMs(), 8000);
      expect(clock.hostNowMs(), 8000);
    });

    test('waits for the first valid clock sample', () async {
      final fake = _FakeMonotonicClock(1000);
      final clock = SyncClock(nowMs: () => fake.ms);
      final sent = <int>[];
      clock.start(sent.add);
      addTearDown(clock.dispose);

      expect(clock.hasSample, isFalse);
      expect(
        await clock.waitForFirstSample(
          timeout: const Duration(milliseconds: 10),
        ),
        isFalse,
      );

      fake.ms += 20;
      clock.handlePong(sent.single, sent.single + 5010);
      expect(clock.hasSample, isTrue);
      expect(clock.offsetMs, 5000);
      expect(clock.roundTripTimeMs, 20);
      expect(clock.jitterMs, 0);
    });

    test('ignores a pong for a ping it never sent', () {
      final fake = _FakeMonotonicClock(1000);
      final clock = SyncClock(nowMs: () => fake.ms);
      clock.start((_) {});
      addTearDown(clock.dispose);

      fake.ms += 10;
      clock.handlePong(999999, 10010);

      expect(clock.hasSample, isFalse);
      expect(clock.offset, Duration.zero);
      expect(clock.roundTripTime, Duration.zero);
    });
  });
}
