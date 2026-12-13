import 'package:flutter_test/flutter_test.dart';
import 'package:party_sync/sync_logic.dart';

void main() {
  group('localStartMsFor', () {
    test('subtracts the measured host offset', () {
      expect(
        localStartMsFor(startAtHostMs: 10000, offsetMs: 1500, trimMs: 0),
        8500,
      );
    });

    test('a positive trim starts this device earlier', () {
      expect(
        localStartMsFor(startAtHostMs: 10000, offsetMs: 1500, trimMs: 120),
        8380,
      );
    });

    test('a negative trim starts this device later', () {
      expect(
        localStartMsFor(startAtHostMs: 10000, offsetMs: 1500, trimMs: -80),
        8580,
      );
    });

    test('works with a guest clock that is ahead of the host', () {
      // offset = host - local = -400, so local time is 400 ms ahead.
      expect(
        localStartMsFor(startAtHostMs: 10000, offsetMs: -400, trimMs: 0),
        10400,
      );
    });

    test('rounds fractional trims to the nearest millisecond', () {
      expect(
        localStartMsFor(startAtHostMs: 10000, offsetMs: 0, trimMs: 12.6),
        9987,
      );
    });
  });

  group('expectedPositionMsFor', () {
    test('advances the host position by the elapsed host time', () {
      // Host reported position 2000 at host time 50000. 1500 ms later locally,
      // with a +250 ms offset, the host clock reads 51750.
      final expected = expectedPositionMsFor(
        hostMs: 50000,
        hostPositionMs: 2000,
        localNowMs: 51500,
        offsetMs: 250,
        trimMs: 0,
      );
      expect(expected, 3750);
    });

    test('a positive trim expects the device to be ahead', () {
      final expected = expectedPositionMsFor(
        hostMs: 50000,
        hostPositionMs: 2000,
        localNowMs: 50000,
        offsetMs: 0,
        trimMs: 120,
      );
      expect(expected, 2120);
    });

    test('a negative trim expects the device to be behind', () {
      final expected = expectedPositionMsFor(
        hostMs: 50000,
        hostPositionMs: 2000,
        localNowMs: 50000,
        offsetMs: 0,
        trimMs: -75,
      );
      expect(expected, 1925);
    });

    test('a device at its scheduled start matches the host sample', () {
      const at = 1000000;
      const offset = -400;
      const trim = 75.0;

      final localStart = localStartMsFor(
        startAtHostMs: at,
        offsetMs: offset,
        trimMs: trim,
      );
      final expected = expectedPositionMsFor(
        hostMs: at,
        hostPositionMs: 5000,
        localNowMs: localStart,
        offsetMs: offset,
        trimMs: trim,
      );

      expect(expected, 5000);
    });
  });

  group('needsDriftCorrection', () {
    test('tolerates drift up to the threshold', () {
      expect(
        needsDriftCorrection(
          actualPositionMs: 10040,
          expectedMs: 10000,
          thresholdMs: 40,
        ),
        isFalse,
      );
      expect(
        needsDriftCorrection(
          actualPositionMs: 9960,
          expectedMs: 10000,
          thresholdMs: 40,
        ),
        isFalse,
      );
    });

    test('corrects drift beyond the threshold in both directions', () {
      expect(
        needsDriftCorrection(
          actualPositionMs: 10041,
          expectedMs: 10000,
          thresholdMs: 40,
        ),
        isTrue,
      );
      expect(
        needsDriftCorrection(
          actualPositionMs: 9959,
          expectedMs: 10000,
          thresholdMs: 40,
        ),
        isTrue,
      );
    });
  });
}
