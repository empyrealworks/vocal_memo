// lib/models/audio_effects.dart
import 'dart:convert';
import 'dart:math' as math;

/// Settings for the Audio Studio, turned into one ffmpeg filter chain.
/// Levels are in dB; null, false or 0 means the effect is off.
class AudioEffects {
  /// Centre frequencies of the equaliser bands (Hz).
  static const eqBands = [100.0, 300.0, 1000.0, 3000.0, 8000.0];
  static const eqMaxDb = 12.0;
  static const _flat = [0.0, 0.0, 0.0, 0.0, 0.0];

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

  /// Gain per band in [eqBands].
  final List<double> eq;

  /// Pauses longer than this many seconds are shortened.
  final double? pauseSeconds;

  /// Fade lengths in seconds.
  final double fadeIn;
  final double fadeOut;

  /// Stereo recordings only. Balance runs from -1 (left) to 1 (right).
  final double balance;
  final bool swapSides;
  final bool mono;

  const AudioEffects({
    this.gainDb = 0,
    this.highPassHz,
    this.reduceNoise = false,
    this.gateDb,
    this.compressDb,
    this.compressRatio = 3,
    this.normalize = false,
    this.eq = _flat,
    this.pauseSeconds,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.balance = 0,
    this.swapSides = false,
    this.mono = false,
  });

  static const none = AudioEffects();

  static const presets = <String, AudioEffects>{
    'Off': none,
    'Voice': AudioEffects(highPassHz: 80, compressDb: -20, normalize: true),
    'Podcast': AudioEffects(
        highPassHz: 90,
        gateDb: -48,
        compressDb: -22,
        compressRatio: 4,
        normalize: true,
        eq: [0, -2, 0, 3, 1]),
    'Noisy room': AudioEffects(
        highPassHz: 120, reduceNoise: true, gateDb: -42, compressDb: -18, normalize: true),
    'Music': AudioEffects(compressDb: -14, compressRatio: 2),
  };

  bool get hasEq => eq.any((g) => g != 0);

  /// Whether these settings change a recording with [channels] channels.
  bool isActiveFor(int channels) =>
      chain(channels: channels, fadeOutAt: 0).isNotEmpty;

  /// Channels in the rendered result.
  int outputChannels(int channels) => mono ? 1 : channels;

  static double _linear(double db) => math.pow(10, db / 20).toDouble();
  static String _n(double v) => v.toStringAsFixed(5);

  /// The ffmpeg filters: clean-up first, then tone, dynamics and level, then a
  /// limiter so boosts can't clip, then fades.
  ///
  /// [fadeOutAt] is when the fade-out starts, in seconds; without it there is
  /// no fade-out.
  String chain({required int channels, double? fadeOutAt}) {
    final body = [
      if (channels == 2) ..._stereoFilters,
      // ffmpeg rejects bands above half the sample rate, and memos default to
      // 16 kHz.
      if (hasEq) 'aresample=48000',
      if (highPassHz != null) 'highpass=f=${highPassHz!.round()}',
      if (reduceNoise) 'afftdn=noise_reduction=12:noise_floor=-40:track_noise=1',
      if (gateDb != null)
        'agate=threshold=${_n(_linear(gateDb!))}:range=0.06:ratio=4:attack=10:release=200',
      if (pauseSeconds != null)
        'silenceremove=stop_periods=-1:stop_duration=${pauseSeconds!.toStringAsFixed(1)}'
            ':stop_threshold=-40dB:stop_silence=0.3',
      for (var i = 0; i < eqBands.length; i++)
        if (eq[i] != 0)
          'equalizer=f=${eqBands[i].round()}:width_type=q:width=1:gain=${eq[i].toStringAsFixed(1)}',
      if (compressDb != null)
        'acompressor=threshold=${_n(_linear(compressDb!))}'
            ':ratio=${compressRatio.toStringAsFixed(1)}:attack=10:release=200',
      if (gainDb != 0) 'volume=${gainDb.toStringAsFixed(1)}dB',
      // loudnorm outputs 192 kHz, which AAC can't store.
      if (normalize) 'loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000',
    ];
    return [
      ...body,
      if (body.isNotEmpty) 'alimiter=limit=0.891:level=false',
      if (fadeIn > 0) 'afade=t=in:d=${fadeIn.toStringAsFixed(1)}',
      if (fadeOut > 0 && fadeOutAt != null)
        'afade=t=out:st=${math.max(0, fadeOutAt).toStringAsFixed(2)}:d=${fadeOut.toStringAsFixed(1)}',
    ].join(',');
  }

  List<String> get _stereoFilters {
    final left = swapSides ? 'c1' : 'c0';
    final right = swapSides ? 'c0' : 'c1';
    final l = _n(balance > 0 ? 1 - balance : 1);
    final r = _n(balance < 0 ? 1 + balance : 1);
    if (mono) return ['pan=mono|c0=${_n(0.5)}*c0+${_n(0.5)}*c1'];
    if (!swapSides && balance == 0) return const [];
    return ['pan=stereo|c0=$l*$left|c1=$r*$right'];
  }

  /// Combined equaliser gain at [hz], for drawing the curve. Same peaking
  /// filter as ffmpeg's (Audio EQ Cookbook, Q = 1) at 48 kHz.
  double eqResponseDb(double hz) {
    var total = 0.0;
    final w = 2 * math.pi * hz / 48000;
    for (var i = 0; i < eqBands.length; i++) {
      if (eq[i] == 0) continue;
      final a = math.pow(10, eq[i] / 40).toDouble();
      final w0 = 2 * math.pi * eqBands[i] / 48000;
      final alpha = math.sin(w0) / 2;
      final c = -2 * math.cos(w0);
      double magnitude(double x0, double x1, double x2) {
        final re = x0 + x1 * math.cos(w) + x2 * math.cos(2 * w);
        final im = x1 * math.sin(w) + x2 * math.sin(2 * w);
        return re * re + im * im;
      }

      total += 10 *
          math.log(magnitude(1 + alpha * a, c, 1 - alpha * a) /
              magnitude(1 + alpha / a, c, 1 - alpha / a)) /
          math.ln10;
    }
    return total;
  }

  Map<String, dynamic> toJson() => {
        'gainDb': gainDb,
        'highPassHz': highPassHz,
        'reduceNoise': reduceNoise,
        'gateDb': gateDb,
        'compressDb': compressDb,
        'compressRatio': compressRatio,
        'normalize': normalize,
        'eq': eq,
        'pauseSeconds': pauseSeconds,
        'fadeIn': fadeIn,
        'fadeOut': fadeOut,
        'balance': balance,
        'swapSides': swapSides,
        'mono': mono,
      };

  factory AudioEffects.fromJson(Map<String, dynamic> json) {
    double number(String key, [double fallback = 0]) =>
        (json[key] as num?)?.toDouble() ?? fallback;
    double? optional(String key) => (json[key] as num?)?.toDouble();
    final eq = (json['eq'] as List? ?? const [])
        .map((g) => (g as num).toDouble())
        .toList();
    return AudioEffects(
      gainDb: number('gainDb'),
      highPassHz: optional('highPassHz'),
      reduceNoise: json['reduceNoise'] == true,
      gateDb: optional('gateDb'),
      compressDb: optional('compressDb'),
      compressRatio: number('compressRatio', 3),
      normalize: json['normalize'] == true,
      eq: eq.length == eqBands.length ? eq : _flat,
      pauseSeconds: optional('pauseSeconds'),
      fadeIn: number('fadeIn'),
      fadeOut: number('fadeOut'),
      balance: number('balance'),
      swapSides: json['swapSides'] == true,
      mono: json['mono'] == true,
    );
  }

  bool sameAs(AudioEffects other) =>
      jsonEncode(toJson()) == jsonEncode(other.toJson());

  /// Nullable values take a function so they can be set back to null.
  AudioEffects copyWith({
    double? gainDb,
    double? Function()? highPassHz,
    bool? reduceNoise,
    double? Function()? gateDb,
    double? Function()? compressDb,
    double? compressRatio,
    bool? normalize,
    List<double>? eq,
    double? Function()? pauseSeconds,
    double? fadeIn,
    double? fadeOut,
    double? balance,
    bool? swapSides,
    bool? mono,
  }) =>
      AudioEffects(
        gainDb: gainDb ?? this.gainDb,
        highPassHz: highPassHz != null ? highPassHz() : this.highPassHz,
        reduceNoise: reduceNoise ?? this.reduceNoise,
        gateDb: gateDb != null ? gateDb() : this.gateDb,
        compressDb: compressDb != null ? compressDb() : this.compressDb,
        compressRatio: compressRatio ?? this.compressRatio,
        normalize: normalize ?? this.normalize,
        eq: eq ?? this.eq,
        pauseSeconds: pauseSeconds != null ? pauseSeconds() : this.pauseSeconds,
        fadeIn: fadeIn ?? this.fadeIn,
        fadeOut: fadeOut ?? this.fadeOut,
        balance: balance ?? this.balance,
        swapSides: swapSides ?? this.swapSides,
        mono: mono ?? this.mono,
      );
}
