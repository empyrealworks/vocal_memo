// lib/widgets/spectrum_view.dart
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/audio_effects.dart';
import '../services/audio_analysis_service.dart';
import '../theme/app_theme.dart';

/// Frequency analyser at the playback position, or a spectrogram of the whole
/// file. With [onEqChanged] the equaliser bands can be dragged on top.
class SpectrumView extends StatefulWidget {
  final String path;
  final Duration position;
  final Duration duration;
  final bool spectrogram;
  final AudioEffects effects;
  final ValueChanged<List<double>>? onEqChanged;
  final ValueChanged<Duration> onSeek;

  const SpectrumView({
    super.key,
    required this.path,
    required this.position,
    required this.duration,
    required this.effects,
    required this.onSeek,
    this.spectrogram = false,
    this.onEqChanged,
  });

  /// Horizontal place of [hz], 0 to 1, on the log scale.
  static double xOf(double hz) =>
      math.log(hz / Spectrum.minHz) / math.log(Spectrum.maxHz / Spectrum.minHz);

  @override
  State<SpectrumView> createState() => _SpectrumViewState();
}

class _SpectrumViewState extends State<SpectrumView> {
  static const _height = 160.0;

  late Future<(Spectrum, ui.Image?)> _data = _load();
  int? _band; // being dragged

  Future<(Spectrum, ui.Image?)> _load() async {
    final spectrum = await AudioAnalysisService().spectrum(widget.path);
    return (spectrum, await _spectrogramImage(spectrum));
  }

  @override
  void didUpdateWidget(SpectrumView old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      final previous = _data;
      _data = _load();
      _disposeImage(previous);
    }
  }

  @override
  void dispose() {
    _disposeImage(_data);
    super.dispose();
  }

  static void _disposeImage(Future<(Spectrum, ui.Image?)> data) =>
      data.then((d) => d.$2?.dispose(), onError: (_) {});

  /// Time runs left to right, pitch bottom to top; brighter is louder.
  static Future<ui.Image?> _spectrogramImage(Spectrum spectrum) {
    final frames = spectrum.frames;
    if (frames.isEmpty) return Future.value(null);
    final width = math.min(frames.length, 800);
    final pixels = Uint8List(width * Spectrum.bands * 4);
    for (var x = 0; x < width; x++) {
      final frame = frames[frames.length * x ~/ width];
      for (var band = 0; band < Spectrum.bands; band++) {
        final i = ((Spectrum.bands - 1 - band) * width + x) * 4;
        final level = frame[band];
        // Black through teal to orange.
        final c = level < 150
            ? Color.lerp(Colors.black, AppTheme.teal, level / 150)!
            : Color.lerp(AppTheme.teal, AppTheme.orange, (level - 150) / 105)!;
        pixels[i] = (c.r * 255).round();
        pixels[i + 1] = (c.g * 255).round();
        pixels[i + 2] = (c.b * 255).round();
        pixels[i + 3] = 255;
      }
    }
    final done = Completer<ui.Image?>();
    ui.decodeImageFromPixels(pixels, width, Spectrum.bands,
        ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  void _dragBand(Offset at, double width) {
    final bands = AudioEffects.eqBands;
    _band ??= List.generate(bands.length, (i) => i).reduce((a, b) =>
        (SpectrumView.xOf(bands[a]) * width - at.dx).abs() <=
                (SpectrumView.xOf(bands[b]) * width - at.dx).abs()
            ? a
            : b);
    final db = (1 - 2 * at.dy / _height) * AudioEffects.eqMaxDb;
    final eq = [...widget.effects.eq];
    eq[_band!] = (db * 2).round().clamp(-24, 24) / 2; // half-dB steps
    widget.onEqChanged!(eq);
  }

  @override
  Widget build(BuildContext context) {
    final labels = Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 10);
    return Column(
      children: [
        SizedBox(
          height: _height,
          width: double.infinity,
          child: FutureBuilder<(Spectrum, ui.Image?)>(
            future: _data,
            builder: (context, snapshot) {
              // While a new file loads, the old result must not show.
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(
                    child: CircularProgressIndicator(color: AppTheme.teal));
              }
              if (snapshot.hasError) {
                return const Center(
                    child: Text("Couldn't analyse this recording"));
              }
              final (spectrum, image) = snapshot.data!;
              if (image == null) {
                return const Center(child: Text('Too short to analyse'));
              }
              return widget.spectrogram
                  ? _buildSpectrogram(image)
                  : _buildAnalyser(spectrum);
            },
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: widget.spectrogram
              ? [
                  Text('Low pitch at the bottom, high at the top', style: labels),
                ]
              // Evenly spaced on the log scale from 50 Hz to 16 kHz.
              : [
                  for (final t in ['50 Hz', '210', '900', '3.8k', '16 kHz'])
                    Text(t, style: labels),
                ],
        ),
      ],
    );
  }

  Widget _buildAnalyser(Spectrum spectrum) {
    final covered = widget.position <= AudioAnalysisService.maxSpectrum;
    return LayoutBuilder(
      builder: (context, box) {
        final editable = widget.onEqChanged != null;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart:
              editable ? (d) => _dragBand(d.localPosition, box.maxWidth) : null,
          onVerticalDragUpdate:
              editable ? (d) => _dragBand(d.localPosition, box.maxWidth) : null,
          onVerticalDragEnd: editable ? (_) => _band = null : null,
          onVerticalDragCancel: editable ? () => _band = null : null,
          child: CustomPaint(
            size: Size(box.maxWidth, _height),
            painter: _AnalyserPainter(
              covered ? spectrum.at(widget.position) : null,
              widget.effects,
              editable,
              Theme.of(context).colorScheme.onSurface,
            ),
            child: covered
                ? null
                : const Center(
                    child: Text('The analyser covers the first 10 minutes')),
          ),
        );
      },
    );
  }

  Widget _buildSpectrogram(ui.Image image) {
    // Longer files are only analysed up to the limit.
    final shown = widget.duration < AudioAnalysisService.maxSpectrum
        ? widget.duration
        : AudioAnalysisService.maxSpectrum;
    return LayoutBuilder(
      builder: (context, box) {
        void seek(double x) =>
            widget.onSeek(shown * (x / box.maxWidth).clamp(0.0, 1.0));
        return GestureDetector(
          onTapDown: (d) => seek(d.localPosition.dx),
          onHorizontalDragUpdate: (d) => seek(d.localPosition.dx),
          child: CustomPaint(
            size: Size(box.maxWidth, _height),
            painter: _SpectrogramPainter(
              image,
              shown == Duration.zero
                  ? 0
                  : widget.position.inMilliseconds / shown.inMilliseconds,
            ),
          ),
        );
      },
    );
  }
}

class _AnalyserPainter extends CustomPainter {
  final Uint8List? frame;
  final AudioEffects effects;
  final bool showEq;
  final Color lineColor;

  _AnalyserPainter(this.frame, this.effects, this.showEq, this.lineColor);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final levels = frame;
    if (levels != null) {
      final w = size.width / levels.length;
      for (var i = 0; i < levels.length; i++) {
        final level = levels[i] / 255;
        paint.color = Color.lerp(AppTheme.teal, AppTheme.orange, level)!
            .withValues(alpha: showEq ? 0.5 : 1);
        final h = (level * size.height).clamp(1.0, size.height);
        canvas.drawRect(Rect.fromLTWH(i * w, size.height - h, w - 1, h), paint);
      }
    }
    if (!showEq) return;

    double y(double db) =>
        (size.height / 2 * (1 - db / AudioEffects.eqMaxDb)).clamp(0, size.height);
    paint.color = lineColor.withValues(alpha: 0.25);
    canvas.drawLine(Offset(0, y(0)), Offset(size.width, y(0)), paint);

    final curve = Path();
    for (var x = 0.0; x <= size.width; x += 3) {
      final hz = Spectrum.minHz *
          math.pow(Spectrum.maxHz / Spectrum.minHz, x / size.width);
      final point = Offset(x, y(effects.eqResponseDb(hz.toDouble())));
      x == 0 ? curve.moveTo(point.dx, point.dy) : curve.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(
      curve,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = lineColor,
    );
    for (var i = 0; i < AudioEffects.eqBands.length; i++) {
      final at = Offset(
          SpectrumView.xOf(AudioEffects.eqBands[i]) * size.width, y(effects.eq[i]));
      canvas.drawCircle(at, 9, Paint()..color = AppTheme.orange);
      canvas.drawCircle(at, 4, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_AnalyserPainter old) =>
      old.frame != frame ||
      old.effects != effects ||
      old.showEq != showEq ||
      old.lineColor != lineColor;
}

class _SpectrogramPainter extends CustomPainter {
  final ui.Image image;
  final double progress;
  _SpectrogramPainter(this.image, this.progress);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
    final x = size.width * progress.clamp(0.0, 1.0);
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..strokeWidth = 2
        ..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(_SpectrogramPainter old) =>
      old.progress != progress || old.image != image;
}
