// lib/models/audio_effects.dart
import 'dart:math' as math;

/// Settings for the Audio Studio, turned into one ffmpeg filter chain.
/// Levels are in dB; null or false means the effect is off.
class AudioEffects {
  /// Manual gain.
  final double gainDb;

  /// Removes rumble below this frequency (Hz).
  final double? highPassHz;

  /// Steady background noise (hiss, fans).
  final bool reduceNoise;

  /// Quiets everything below this level.
  final double? gateDb;

  /// Level above which the compressor evens out loud parts.
  final double? compressDb;
  final double compressRatio;

  /// Raises or lowers the whole recording to a standard speech loudness.
  final bool normalize;

  const AudioEffects({
    this.gainDb = 0,
    this.highPassHz,
    this.reduceNoise = false,
    this.gateDb,
    this.compressDb,
    this.compressRatio = 3,
    this.normalize = false,
  });

  static const none = AudioEffects();

  static const presets = <String, AudioEffects>{
    'Off': none,
    'Voice': AudioEffects(highPassHz: 80, compressDb: -20, normalize: true),
    'Podcast': AudioEffects(
        highPassHz: 90, gateDb: -48, compressDb: -22, compressRatio: 4, normalize: true),
    'Noisy room': AudioEffects(
        highPassHz: 120, reduceNoise: true, gateDb: -42, compressDb: -18, normalize: true),
    'Music': AudioEffects(compressDb: -14, compressRatio: 2),
  };

  bool get isActive => filterChain.isNotEmpty;

  static double _linear(double db) => math.pow(10, db / 20).toDouble();
  static String _n(double v) => v.toStringAsFixed(5);

  /// Clean-up first, then dynamics, then level; the limiter last stops any
  /// boost from clipping.
  String get filterChain {
    final filters = [
      if (highPassHz != null) 'highpass=f=${highPassHz!.round()}',
      if (reduceNoise) 'afftdn=nr=12:nf=-40:tn=1',
      if (gateDb != null)
        'agate=threshold=${_n(_linear(gateDb!))}:range=0.06:ratio=4:attack=10:release=200',
      if (compressDb != null)
        'acompressor=threshold=${_n(_linear(compressDb!))}'
            ':ratio=${compressRatio.toStringAsFixed(1)}:attack=10:release=200',
      if (gainDb != 0) 'volume=${gainDb.toStringAsFixed(1)}dB',
      // loudnorm outputs 192 kHz, which AAC can't store.
      if (normalize) 'loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000',
    ];
    if (filters.isEmpty) return '';
    return [...filters, 'alimiter=limit=0.891:level=false'].join(',');
  }

  /// Nullable values take a function so they can be set back to null.
  AudioEffects copyWith({
    double? gainDb,
    double? Function()? highPassHz,
    bool? reduceNoise,
    double? Function()? gateDb,
    double? Function()? compressDb,
    double? compressRatio,
    bool? normalize,
  }) =>
      AudioEffects(
        gainDb: gainDb ?? this.gainDb,
        highPassHz: highPassHz != null ? highPassHz() : this.highPassHz,
        reduceNoise: reduceNoise ?? this.reduceNoise,
        gateDb: gateDb != null ? gateDb() : this.gateDb,
        compressDb: compressDb != null ? compressDb() : this.compressDb,
        compressRatio: compressRatio ?? this.compressRatio,
        normalize: normalize ?? this.normalize,
      );
}
