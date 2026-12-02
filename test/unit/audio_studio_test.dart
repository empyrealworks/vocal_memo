import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_memo/models/audio_effects.dart';
import 'package:vocal_memo/services/audio_analysis_service.dart';
import 'package:vocal_memo/services/audio_editor_service.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('studio'));
  tearDown(() => dir.deleteSync(recursive: true));

  String pcm(int count, double Function(int i) sample) {
    final data = ByteData(count * 2);
    for (var i = 0; i < count; i++) {
      data.setInt16(i * 2, (sample(i) * 32767).round(), Endian.little);
    }
    final path = '${dir.path}/a.pcm';
    File(path).writeAsBytesSync(data.buffer.asUint8List());
    return path;
  }

  test('no effects means no filters; a boost ends in the limiter', () {
    expect(AudioEffects.none.isActive, false);
    expect(const AudioEffects(gainDb: 6).filterChain,
        'volume=6.0dB,alimiter=limit=0.891:level=false');
  });

  test('switching an effect off removes it', () {
    const fx = AudioEffects(gateDb: -40);
    expect(fx.filterChain, contains('agate=threshold=0.01000'));
    expect(fx.copyWith(gateDb: () => null).isActive, false);
  });

  test('a preview renders only the requested part', () {
    expect(
      AudioEditorService.effectsCommand(
        inputPath: '/in.m4a',
        outputPath: '/out.m4a',
        effects: const AudioEffects(gainDb: 3),
        start: const Duration(milliseconds: 1500),
        length: const Duration(seconds: 15),
      ),
      '-y -ss 1.5 -t 15.0 -i "/in.m4a" -vn '
      '-af "volume=3.0dB,alimiter=limit=0.891:level=false" '
      '-c:a aac -b:a 192k "/out.m4a"',
    );
  });

  test('stereo peaks keep left and right apart', () {
    final peaks = measurePeaks((pcm(16000, (i) => i.isEven ? 0.5 : 0), 2));
    expect(peaks.length, 2);
    expect(peaks[0].every((p) => (p - 0.5).abs() < 0.01), true);
    expect(peaks[1].every((p) => p == 0), true);
  });

  test('a 1 kHz tone peaks in the 1 kHz band near full scale', () {
    final s = measureSpectrum(
        pcm(44100, (i) => math.sin(2 * math.pi * 1000 * i / 44100)));
    final frame = s.at(const Duration(milliseconds: 500))!;
    final loudest = frame.indexOf(frame.reduce(math.max));
    expect(Spectrum.bandHz(loudest), closeTo(1000, 80));
    expect(frame[loudest], greaterThan(245));
    expect(frame[0], lessThan(60));
  });

  test('a file shorter than one FFT window gives no frames', () {
    expect(measureSpectrum(pcm(100, (_) => 0)).frames, isEmpty);
  });
}
