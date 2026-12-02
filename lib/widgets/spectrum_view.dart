// lib/widgets/spectrum_view.dart
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/audio_analysis_service.dart';
import '../theme/app_theme.dart';

/// Frequency analyser: levels from low to high pitch at the playback position.
class SpectrumView extends StatefulWidget {
  final String path;
  final Duration position;

  const SpectrumView({super.key, required this.path, required this.position});

  @override
  State<SpectrumView> createState() => _SpectrumViewState();
}

class _SpectrumViewState extends State<SpectrumView> {
  late Future<Spectrum> _spectrum = AudioAnalysisService().spectrum(widget.path);

  @override
  void didUpdateWidget(SpectrumView old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _spectrum = AudioAnalysisService().spectrum(widget.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 10);
    return Column(
      children: [
        SizedBox(
          height: 120,
          width: double.infinity,
          child: FutureBuilder<Spectrum>(
            future: _spectrum,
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
              if (widget.position > AudioAnalysisService.maxSpectrum) {
                return const Center(
                    child: Text('The analyser covers the first 10 minutes'));
              }
              final frame = snapshot.data!.at(widget.position);
              if (frame == null) {
                return const Center(child: Text('Too short to analyse'));
              }
              return CustomPaint(painter: _SpectrumPainter(frame));
            },
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          // Evenly spaced on the log scale from 50 Hz to 16 kHz.
          children: [
            for (final t in ['50 Hz', '210', '900', '3.8k', '16 kHz'])
              Text(t, style: labels),
          ],
        ),
      ],
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  final Uint8List frame;
  _SpectrumPainter(this.frame);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / frame.length;
    final paint = Paint();
    for (var i = 0; i < frame.length; i++) {
      final level = frame[i] / 255;
      paint.color = Color.lerp(AppTheme.teal, AppTheme.orange, level)!;
      final h = (level * size.height).clamp(1.0, size.height);
      canvas.drawRect(Rect.fromLTWH(i * w, size.height - h, w - 1, h), paint);
    }
  }

  @override
  bool shouldRepaint(_SpectrumPainter old) => old.frame != frame;
}
