/// Pure timing/helpers for sync and staged-song logic.
library;

int localStartMsFor({
  required int startAtHostMs,
  required int offsetMs,
  required double trimMs,
}) {
  return startAtHostMs - offsetMs - trimMs.round();
}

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

bool needsDriftCorrection({
  required int actualPositionMs,
  required int expectedMs,
  required int thresholdMs,
}) {
  return (actualPositionMs - expectedMs).abs() > thresholdMs;
}

enum DriftActionType { none, smooth, seek }

class DriftDecision {
  const DriftDecision(this.type, {this.speed = 1.0});
  final DriftActionType type;
  final double speed;
}

class DriftController {
  double _speed = 1.0;
  int _sameDirectionSamples = 0;
  int _lastSign = 0;

  double get speed => _speed;

  DriftDecision evaluate({
    required int driftMs,
    bool canChangeSpeed = true,
    int smoothThresholdMs = 15,
    int seekThresholdMs = 250,
  }) {
    final abs = driftMs.abs();
    if (abs <= smoothThresholdMs) {
      _sameDirectionSamples = 0;
      _lastSign = 0;
      final changed = _speed != 1.0;
      _speed = 1.0;
      return DriftDecision(changed ? DriftActionType.smooth : DriftActionType.none, speed: 1.0);
    }
    if (abs > seekThresholdMs) {
      _sameDirectionSamples = 0;
      _lastSign = 0;
      _speed = 1.0;
      return const DriftDecision(DriftActionType.seek, speed: 1.0);
    }

    final sign = driftMs > 0 ? 1 : -1;
    if (sign == _lastSign) {
      _sameDirectionSamples++;
    } else {
      _lastSign = sign;
      _sameDirectionSamples = 1;
    }

    if (!canChangeSpeed) {
      if (_sameDirectionSamples >= 2) {
        _sameDirectionSamples = 0;
        return const DriftDecision(DriftActionType.seek, speed: 1.0);
      }
      return const DriftDecision(DriftActionType.none, speed: 1.0);
    }

    // Positive drift means actual is ahead of expected: slow down.
    final magnitude = ((abs - smoothThresholdMs) / (seekThresholdMs - smoothThresholdMs)).clamp(0.0, 1.0);
    final delta = 0.01 + (0.02 * magnitude);
    _speed = (1.0 - (sign * delta)).clamp(0.97, 1.03);
    return DriftDecision(DriftActionType.smooth, speed: _speed);
  }

  void reset() {
    _speed = 1.0;
    _sameDirectionSamples = 0;
    _lastSign = 0;
  }
}

bool isNewerCommand(int incomingSeq, int lastSeq) => incomingSeq > lastSeq;

class StagedSongState<T> {
  T? current;
  T? pending;
  final Set<String> currentReadyIds = <String>{};
  final Set<String> pendingReadyIds = <String>{};

  bool get hasPending => pending != null;

  void setCurrent(T value, {Iterable<String> readyIds = const []}) {
    current = value;
    currentReadyIds
      ..clear()
      ..addAll(readyIds);
  }

  void stage(T value) {
    pending = value;
    pendingReadyIds.clear();
  }

  void markCurrentReady(String id) => currentReadyIds.add(id);
  void markPendingReady(String id) => pendingReadyIds.add(id);

  bool hasCurrentFor(String id) => currentReadyIds.contains(id);
  bool hasPendingFor(String id) => pendingReadyIds.contains(id);

  bool canStartPending(Iterable<String> connectedIds) {
    if (pending == null) return false;
    final ids = connectedIds.toList();
    if (ids.isEmpty) return false;
    for (final id in ids) {
      if (!pendingReadyIds.contains(id)) return false;
    }
    return true;
  }

  int pendingReadyCount(Iterable<String> connectedIds) {
    var count = 0;
    for (final id in connectedIds) {
      if (pendingReadyIds.contains(id)) count++;
    }
    return count;
  }

  T? promotePending() {
    final next = pending;
    if (next == null) return null;
    current = next;
    currentReadyIds
      ..clear()
      ..addAll(pendingReadyIds);
    pending = null;
    pendingReadyIds.clear();
    return next;
  }

  void cancelPending() {
    pending = null;
    pendingReadyIds.clear();
  }

  void removeDevice(String id) {
    currentReadyIds.remove(id);
    pendingReadyIds.remove(id);
  }

  void clear() {
    current = null;
    pending = null;
    currentReadyIds.clear();
    pendingReadyIds.clear();
  }
}
