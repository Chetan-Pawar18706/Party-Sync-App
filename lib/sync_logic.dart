/// Pure timing helpers shared by the guest scheduler and its unit tests.
///
/// The host is the single source of truth for time and playback position. A
/// guest converts a host-clock instant into its own local clock with the offset
/// measured by `SyncClock`, then optionally shifts it by the user's delay trim.
library;

/// Local wall-clock time (ms) at which this device should call `play()`.
///
/// [startAtHostMs] is the shared instant on the host clock, [offsetMs] is
/// `hostClock - localClock`, and [trimMs] is the per-device delay trim
/// (`-300..+300`). A positive trim starts this device earlier, so its sound
/// reaches the listeners sooner.
int localStartMsFor({
  required int startAtHostMs,
  required int offsetMs,
  required double trimMs,
}) {
  return startAtHostMs - offsetMs - trimMs.round();
}

/// Position (ms) this device should be at locally, given a host sample.
///
/// [hostMs] and [hostPositionMs] are the host's clock and song position at the
/// moment the sample was taken; [localNowMs] is the guest's clock now.
int expectedPositionMsFor({
  required int hostMs,
  required int hostPositionMs,
  required int localNowMs,
  required int offsetMs,
  required double trimMs,
}) {
  final hostElapsedMs = localNowMs + offsetMs - hostMs;
  return hostPositionMs + hostElapsedMs + trimMs.round();
}

/// Whether the local player is far enough from the expected position to need a
/// corrective seek. Drift up to and including [thresholdMs] is tolerated.
bool needsDriftCorrection({
  required int actualPositionMs,
  required int expectedMs,
  required int thresholdMs,
}) {
  return (actualPositionMs - expectedMs).abs() > thresholdMs;
}
