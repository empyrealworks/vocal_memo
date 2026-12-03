// lib/services/audio_analysis_service.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// Frequency content over time. Each frame holds [bands] levels, 0 (-90 dB or
/// quieter) to 255 (full scale), log-spaced from [minHz] to [maxHz].
class Spectrum {
  static const bands = 48;
  static const minHz = 50.0;
  static const maxHz = 16000.0;
  static const framesPerSecond = 20;

  final List<Uint8List> frames;
  const Spectrum(this.frames);

  Uint8List? at(Duration position) {
    if (frames.isEmpty) return null;
    final i = position.inMilliseconds * framesPerSecond ~/ 1000;
    return frames[i.clamp(0, frames.length - 1)];
  }

  /// Centre frequency of [band].
  static double bandHz(num band) =>
      minHz * math.pow(maxHz / minHz, band / (bands - 1)).toDouble();
}

/// Decodes recordings to raw samples with ffmpeg and measures them in a
/// background isolate.
class AudioAnalysisService {
  static const waveformPoints = 400;

  /// Longer recordings are analysed up to here, to bound time and disk use.
  static const maxSpectrum = Duration(minutes: 10);

  static final Map<String, Future<List<Float32List>>> _waveforms = {};

  /// Peak levels (0-1) per channel: one list for mono, left and right for stereo.
  Future<List<Float32List>> waveform(String path, {required int channels}) {
    final key = '$path|$channels';
    final cached = _waveforms[key];
    if (cached != null) return cached;

    final future = _decoded(path, '-ac $channels -ar 8000',
        (raw) => compute(measurePeaks, (raw, channels)));
    _waveforms[key] = future;
    // A failure may be temporary; don't remember it.
    future.then((_) {}, onError: (_) {
      _waveforms.remove(key);
    });
    return future;
  }

  Future<Spectrum> spectrum(String path) => _decoded(
      path,
      '-ac 1 -ar $_rate -t ${maxSpectrum.inSeconds}',
      (raw) => compute(measureSpectrum, raw));

  Future<T> _decoded<T>(
      String path, String options, Future<T> Function(String raw) use) async {
    final dir = await getTemporaryDirectory();
    final raw = '${dir.path}/${const Uuid().v4()}.pcm';
    try {
      final session =
          await FFmpegKit.execute('-y -i "$path" -vn $options -f s16le "$raw"');
      if (!ReturnCode.isSuccess(await session.getReturnCode())) {
        throw StateError('Could not decode audio for analysis');
      }
      return await use(raw);
    } finally {
      final file = File(raw);
      if (await file.exists()) await file.delete();
    }
  }
}

const _rate = 44100;
const _fftSize = 2048;

/// Peaks per channel from interleaved 16-bit samples in the given file.
@visibleForTesting
List<Float32List> measurePeaks((String, int) args) {
  final (path, channels) = args;
  final file = File(path).openSync();
  try {
    final frames = file.lengthSync() ~/ (2 * channels);
    final points = math.min(AudioAnalysisService.waveformPoints, frames);
    final out = List.generate(channels, (_) => Float32List(points));
    for (var p = 0; p < points; p++) {
      final from = frames * p ~/ points;
      final to = frames * (p + 1) ~/ points;
      file.setPositionSync(from * 2 * channels);
      final data = ByteData.sublistView(file.readSync((to - from) * 2 * channels));
      for (var i = 0; i + 1 < data.lengthInBytes; i += 2) {
        final level = data.getInt16(i, Endian.little).abs() / 32768;
        final ch = (i ~/ 2) % channels;
        if (level > out[ch][p]) out[ch][p] = level;
      }
    }
    return out;
  } finally {
    file.closeSync();
  }
}

/// Spectrum of 16-bit mono samples at 44.1 kHz in the given file.
@visibleForTesting
Spectrum measureSpectrum(String path) {
  final file = File(path).openSync();
  try {
    const hop = _rate ~/ Spectrum.framesPerSecond;
    final samples = file.lengthSync() ~/ 2;
    final window = Float64List.fromList([
      for (var i = 0; i < _fftSize; i++)
        0.5 - 0.5 * math.cos(2 * math.pi * i / _fftSize),
    ]);
    // First FFT bin of each band, plus the end of the last one.
    final edges = [
      for (var b = 0; b <= Spectrum.bands; b++)
        (Spectrum.bandHz(b - 0.5) * _fftSize / _rate).round(),
    ];

    final re = Float64List(_fftSize);
    final im = Float64List(_fftSize);
    final frames = <Uint8List>[];
    for (var start = 0; start + _fftSize <= samples; start += hop) {
      file.setPositionSync(start * 2);
      final data = ByteData.sublistView(file.readSync(_fftSize * 2));
      for (var i = 0; i < _fftSize; i++) {
        re[i] = data.getInt16(i * 2, Endian.little) / 32768 * window[i];
        im[i] = 0;
      }
      fft(re, im);

      final frame = Uint8List(Spectrum.bands);
      for (var b = 0; b < Spectrum.bands; b++) {
        var power = 0.0;
        for (var k = edges[b]; k < math.max(edges[b + 1], edges[b] + 1); k++) {
          power = math.max(power, re[k] * re[k] + im[k] * im[k]);
        }
        // A full-scale sine peaks at size/4 with this window.
        final db =
            10 * math.log(power / (_fftSize * _fftSize / 16) + 1e-12) / math.ln10;
        frame[b] = ((db + 90) / 90 * 255).clamp(0, 255).round();
      }
      frames.add(frame);
    }
    return Spectrum(frames);
  } finally {
    file.closeSync();
  }
}

/// In-place radix-2 FFT; the length must be a power of two.
@visibleForTesting
void fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final r = re[i], m = im[i];
      re[i] = re[j];
      im[i] = im[j];
      re[j] = r;
      im[j] = m;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final half = len >> 1;
    for (var k = 0; k < half; k++) {
      final a = -2 * math.pi * k / len;
      final wr = math.cos(a), wi = math.sin(a);
      for (var i = k; i < n; i += len) {
        final j = i + half;
        final xr = re[j] * wr - im[j] * wi;
        final xi = re[j] * wi + im[j] * wr;
        re[j] = re[i] - xr;
        im[j] = im[i] - xi;
        re[i] += xr;
        im[i] += xi;
      }
    }
  }
}
