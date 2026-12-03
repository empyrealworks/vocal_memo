import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_memo/models/audio_effects.dart';
import 'package:vocal_memo/services/audio_analysis_service.dart';
import 'package:vocal_memo/services/audio_studio_service.dart';

void main() {
  group('effects', () {
    const limiter = 'alimiter=limit=0.891:level=false';

    test('no effects means no filters; a boost ends in the limiter', () {
      expect(AudioEffects.none.isActiveFor(2), false);
      expect(const AudioEffects(gainDb: 6).chain(channels: 1),
          'volume=6.0dB,$limiter');
    });

    test('switching an effect off removes it', () {
      const fx = AudioEffects(gateDb: -40);
      expect(fx.chain(channels: 1), contains('agate=threshold=0.01000'));
      expect(fx.copyWith(gateDb: () => null).isActiveFor(1), false);
    });

    test('the equaliser resamples first, so 16 kHz memos accept 8 kHz bands', () {
      expect(const AudioEffects(eq: [0, 0, 0, 0, 3]).chain(channels: 1),
          'aresample=48000,equalizer=f=8000:width_type=q:width=1:gain=3.0,$limiter');
    });

    test('fades come last and need a known end', () {
      const fx = AudioEffects(fadeIn: 1, fadeOut: 2);
      expect(fx.chain(channels: 1, fadeOutAt: 8),
          'afade=t=in:d=1.0,afade=t=out:st=8.00:d=2.0');
      expect(fx.chain(channels: 1), 'afade=t=in:d=1.0');
      expect(fx.chain(channels: 1, fadeOutAt: -1), contains('st=0.00'));
    });

    test('stereo tools only touch stereo recordings', () {
      const fx = AudioEffects(swapSides: true, balance: -0.5);
      expect(fx.chain(channels: 2),
          'pan=stereo|c0=1.00000*c1|c1=0.50000*c0,$limiter');
      expect(fx.isActiveFor(1), false);
      expect(const AudioEffects(mono: true).chain(channels: 2),
          startsWith('pan=mono|c0=0.50000*c0+0.50000*c1'));
      expect(const AudioEffects(mono: true).outputChannels(2), 1);
    });

    test('the drawn curve hits the band gain and is flat when off', () {
      expect(AudioEffects.none.eqResponseDb(1000), 0);
      const fx = AudioEffects(eq: [0, 0, 6, 0, 0]);
      expect(fx.eqResponseDb(1000), closeTo(6, 0.001));
      expect(fx.eqResponseDb(50), closeTo(0, 0.2));
    });

    test('presets survive saving and loading', () {
      for (final fx in [
        ...AudioEffects.presets.values,
        const AudioEffects(
            eq: [1, -2, 0, 3, 0.5], pauseSeconds: 1.5, fadeOut: 2, balance: 0.3, mono: true),
      ]) {
        final loaded = AudioEffects.fromJson(
            jsonDecode(jsonEncode(fx.toJson())) as Map<String, dynamic>);
        expect(loaded.sameAs(fx), true);
      }
      expect(AudioEffects.fromJson(const {}).sameAs(AudioEffects.none), true);
    });
  });

  group('rendering', () {
    test('a preview command renders only the requested part', () {
      expect(
        AudioStudioService.command(
          input: '/in.m4a',
          output: '/out.m4a',
          filters: 'volume=3.0dB',
          start: 1.5,
          length: 15,
        ),
        '-y -ss 1.500 -t 15.000 -i "/in.m4a" -vn -af "volume=3.0dB" '
        '-c:a aac -b:a 192k "/out.m4a"',
      );
    });

    test('clips only fade at the real start and end', () {
      const fx = AudioEffects(fadeIn: 1, fadeOut: 1);
      AudioEffects clip(double start, double length) =>
          AudioStudioService.forClip(fx, start: start, length: length, total: 60);
      expect((clip(0, 15).fadeIn, clip(0, 15).fadeOut), (1, 0));
      expect((clip(20, 15).fadeIn, clip(20, 15).fadeOut), (0, 0));
      expect((clip(50, 10).fadeIn, clip(50, 10).fadeOut), (0, 1));
    });
  });

  group('analysis', () {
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
  });
}
