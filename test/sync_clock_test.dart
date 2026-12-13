import 'package:flutter_test/flutter_test.dart';
import 'package:party_sync/sync_clock.dart';

void main() {
  group('SyncClock.offsetFromSample', () {
    test('zero round trip returns host minus local', () {
      final offset = SyncClock.offsetFromSample(
        hostMs: 10500,
        roundTripMs: 0,
        receivedLocalMs: 10000,
      );
      expect(offset, const Duration(milliseconds: 500));
    });

    test('adds half the round trip to the host timestamp', () {
      // Ping left at local 1000, reply arrived at local 1020, and the host
      // stamped it at host 6010 (host is 5 s ahead, 10 ms into the trip).
      final offset = SyncClock.offsetFromSample(
        hostMs: 6010,
        roundTripMs: 20,
        receivedLocalMs: 1020,
      );
      expect(offset, const Duration(seconds: 5));
    });

    test('supports a guest clock that is ahead of the host', () {
      final offset = SyncClock.offsetFromSample(
        hostMs: 7000,
        roundTripMs: 10,
        receivedLocalMs: 10005,
      );
      // 7000 + 5 - 10005 = -3000 ms.
      expect(offset, const Duration(seconds: -3));
    });

    test('keeps sub-millisecond precision for odd round trips', () {
      final offset = SyncClock.offsetFromSample(
        hostMs: 2000,
        roundTripMs: 3,
        receivedLocalMs: 1003,
      );
      // 2000 + 1.5 - 1003 = 998.5 ms.
      expect(offset, const Duration(microseconds: 998500));
    });
  });

  group('SyncClock.isBetterSample', () {
    test('accepts the first valid sample', () {
      expect(
        SyncClock.isBetterSample(roundTripMs: 50, bestRoundTripMs: null),
        isTrue,
      );
    });

    test('accepts a lower round trip', () {
      expect(
        SyncClock.isBetterSample(roundTripMs: 20, bestRoundTripMs: 50),
        isTrue,
      );
    });

    test('rejects equal or worse samples', () {
      expect(
        SyncClock.isBetterSample(roundTripMs: 50, bestRoundTripMs: 50),
        isFalse,
      );
      expect(
        SyncClock.isBetterSample(roundTripMs: 80, bestRoundTripMs: 50),
        isFalse,
      );
    });

    test('rejects negative round trips', () {
      expect(
        SyncClock.isBetterSample(roundTripMs: -1, bestRoundTripMs: null),
        isFalse,
      );
    });
  });

  group('SyncClock.handlePong', () {
    test('waits for the first valid clock sample', () async {
      final start = DateTime.utc(2026, 1, 1, 12);
      var now = start;
      final clock = SyncClock(now: () => now);
      final sent = <int>[];
      clock.start(sent.add);
      addTearDown(clock.dispose);

      var completed = false;
      final waiting = clock.waitForFirstSample().then((_) {
        completed = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);

      now = start.add(const Duration(milliseconds: 20));
      clock.handlePong(sent.single, sent.single + 5010);
      await waiting;

      expect(clock.hasSample, isTrue);
      expect(completed, isTrue);
    });

    test('applies the offset and round-trip time from a real ping', () {
      final start = DateTime.utc(2026, 1, 1, 12);
      var now = start;
      final clock = SyncClock(now: () => now);
      final sent = <int>[];
      clock.start(sent.add);
      addTearDown(clock.dispose);

      expect(sent, hasLength(1));
      final clientMs = sent.single;

      // 20 ms round trip, host clock exactly 5 s ahead, host timestamped
      // 10 ms after the ping left the guest.
      now = start.add(const Duration(milliseconds: 20));
      clock.handlePong(clientMs, clientMs + 5000 + 10);

      expect(clock.offset, const Duration(seconds: 5));
      expect(clock.roundTripTime, const Duration(milliseconds: 20));
      expect(clock.hostNow(), now.add(const Duration(seconds: 5)));
    });

    test('ignores a pong for a ping it never sent', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final clock = SyncClock(now: () => now);
      clock.start((_) {});
      addTearDown(clock.dispose);

      now = now.add(const Duration(milliseconds: 10));
      clock.handlePong(999999, now.millisecondsSinceEpoch);

      expect(clock.offset, Duration.zero);
      expect(clock.roundTripTime, Duration.zero);
    });
  });
}
