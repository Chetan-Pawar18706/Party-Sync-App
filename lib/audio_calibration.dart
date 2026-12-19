import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

/// Generates the short click track used by calibration and test-beat.
///
/// The file is a plain 16-bit PCM WAV so it can be served over HTTP and
/// decoded by every audio backend without an encoder dependency.
abstract final class ClickTrack {
  static const int sampleRate = 44100;
  static const int clickLengthMs = 25;
  static const int spacingMs = 1000;
  static const int calibrationClicks = 6;
  static const int testBeatClicks = 8;

  static Future<File> file({int clicks = calibrationClicks}) async {
    final directory = await getTemporaryDirectory();
    final file = File(
      '${directory.path}${Platform.pathSeparator}party_sync_click_$clicks.wav',
    );
    if (await file.exists() && await file.length() > 44) return file;
    await file.writeAsBytes(bytes(clicks: clicks), flush: true);
    return file;
  }

  static Uint8List bytes({int clicks = calibrationClicks}) {
    final clickSamples = (sampleRate * clickLengthMs / 1000).round();
    final spacingSamples = (sampleRate * spacingMs / 1000).round();
    final totalSamples = spacingSamples * (clicks - 1) + clickSamples + sampleRate ~/ 2;
    final pcm = ByteData(totalSamples * 2);

    for (var click = 0; click < clicks; click++) {
      final start = click * spacingSamples;
      for (var i = 0; i < clickSamples; i++) {
        final envelope = math.sin(math.pi * i / clickSamples);
        final sample = math.sin(
              2 * math.pi * 880 * i / sampleRate,
            ) *
            envelope *
            0.9;
        pcm.setInt16(8 + (start + i) * 2, (sample * 32767).round(), Endian.little);
      }
    }

    final output = BytesBuilder(copy: false)
      ..add(ascii.encode('RIFF'))
      ..add(_uint32(36 + pcm.lengthInBytes))
      ..add(ascii.encode('WAVE'))
      ..add(ascii.encode('fmt '))
      ..add(_uint32(16))
      ..add(_uint16(1))
      ..add(_uint16(1))
      ..add(_uint32(sampleRate))
      ..add(_uint32(sampleRate * 2))
      ..add(_uint16(2))
      ..add(_uint16(16))
      ..add(ascii.encode('data'))
      ..add(_uint32(pcm.lengthInBytes))
      ..add(pcm.buffer.asUint8List());
    return output.takeBytes();
  }

  static Uint8List _uint16(int value) {
    final data = ByteData(2)..setUint16(0, value, Endian.little);
    return data.buffer.asUint8List();
  }

  static Uint8List _uint32(int value) {
    final data = ByteData(4)..setUint32(0, value, Endian.little);
    return data.buffer.asUint8List();
  }
}

/// Finds the delay between expected click instants and the loudest sound in a
/// microphone recording. Returns `null` when fewer than five trustworthy
/// clicks were found.
abstract final class ClickAnalysis {
  static int? delayMs({
    required String recordingPath,
    required List<int> expectedOffsetsMs,
    int searchWindowMs = 220,
  }) {
    final samples = _readPcm16(recordingPath);
    if (samples == null || samples.isEmpty) return null;

    final window = math.max(1, (ClickTrack.sampleRate * 0.005).round());
    final envelope = <int>[];
    for (var i = 0; i < samples.length; i += window) {
      var peak = 0;
      final end = math.min(i + window, samples.length);
      for (var j = i; j < end; j++) {
        final value = samples[j].abs();
        if (value > peak) peak = value;
      }
      envelope.add(peak);
    }

    final noise = _percentile(envelope, 0.75);
    final threshold = math.max(noise * 3, 1200);
    final measured = <int>[];

    for (final expected in expectedOffsetsMs) {
      final center = (expected / 5).round();
      final radius = (searchWindowMs / 5).round();
      final start = math.max(0, center - radius);
      final end = math.min(envelope.length - 1, center + radius);
      var best = start;
      for (var i = start; i <= end; i++) {
        if (envelope[i] > envelope[best]) best = i;
      }
      if (envelope[best] >= threshold) measured.add(best * 5);
    }

    if (measured.length < 5) return null;
    measured.sort();
    final median = _median(measured);
    final trusted = measured
        .where((value) => (value - median).abs() <= 80)
        .toList();
    if (trusted.length < 5) return null;

    final mean = trusted.reduce((a, b) => a + b) / trusted.length;
    return mean.round();
  }

  static List<int>? _readPcm16(String path) {
    final data = File(path).readAsBytesSync();
    if (data.length < 44) return null;
    var offset = 12;
    var sampleRate = ClickTrack.sampleRate;
    var bits = 16;
    var channels = 1;
    var dataOffset = -1;
    var dataLength = 0;
    final bytes = ByteData.sublistView(data);
    while (offset + 8 <= data.length) {
      final id = String.fromCharCodes(data, offset, offset + 4);
      final length = bytes.getUint32(offset + 4, Endian.little);
      if (id == 'fmt ' && offset + 16 <= data.length) {
        channels = bytes.getUint16(offset + 10, Endian.little);
        sampleRate = bytes.getUint32(offset + 12, Endian.little);
        bits = bytes.getUint16(offset + 22, Endian.little);
      } else if (id == 'data') {
        dataOffset = offset + 8;
        dataLength = length;
        break;
      }
      offset += 8 + length + (length.isOdd ? 1 : 0);
    }
    if (dataOffset < 0 || bits != 16 || sampleRate != ClickTrack.sampleRate) {
      return null;
    }
    final samples = <int>[];
    final end = math.min(dataOffset + dataLength, data.length);
    for (var i = dataOffset; i + 1 < end; i += 2) {
      samples.add(bytes.getInt16(i, Endian.little));
    }
    // Downmix to mono if the recorder produced stereo.
    if (channels > 1) {
      final mono = <int>[];
      for (var i = 0; i + channels < samples.length; i += channels) {
        mono.add(((samples[i] + samples[i + 1]) / 2).round());
      }
      return mono;
    }
    return samples;
  }

  static int _median(List<int> values) {
    final sorted = List<int>.from(values)..sort();
    final mid = sorted.length ~/ 2;
    return sorted.length.isOdd ? sorted[mid] : ((sorted[mid - 1] + sorted[mid]) / 2).round();
  }

  static int _percentile(List<int> values, double fraction) {
    if (values.isEmpty) return 0;
    final sorted = List<int>.from(values)..sort();
    final index = (sorted.length * fraction).floor().clamp(0, sorted.length - 1);
    return sorted[index];
  }
}

/// Thin wrapper around the microphone recorder with an explicit permission
/// step and a clear failure path.
class MicRecorder {
  MicRecorder() : _recorder = AudioRecorder();

  final AudioRecorder _recorder;
  bool _disposed = false;

  Future<bool> ensurePermission() async {
    final status = await Permission.microphone.request();
    return status.isGranted;
  }

  Future<bool> start(String path) async {
    if (_disposed) return false;
    if (!await ensurePermission()) return false;
    try {
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: ClickTrack.sampleRate,
          numChannels: 1,
        ),
        path: path,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> stop() async {
    if (_disposed) return null;
    try {
      return await _recorder.stop();
    } catch (_) {
      return null;
    }
  }

  Future<void> cancel() async {
    if (_disposed) return;
    try {
      await _recorder.cancel();
    } catch (_) {
      // Nothing to cancel.
    }
  }

  void dispose() {
    _disposed = true;
    try {
      _recorder.dispose();
    } catch (_) {
      // Already disposed.
    }
  }
}
