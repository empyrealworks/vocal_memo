// lib/widgets/channel_waveform.dart
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/audio_analysis_service.dart';
import '../theme/app_theme.dart';

/// Waveform with one lane per channel (L and R for stereo). Tap or drag to seek.
class ChannelWaveform extends StatefulWidget {
  final String path;
  final int channels;
  final Duration duration;
  final Duration position;
  final ValueChanged<Duration> onSeek;
  final double height;

  const ChannelWaveform({
    super.key,
    required this.path,
    required this.channels,
    required this.duration,
    required this.position,
    required this.onSeek,
    this.height = 88,
  });

  @override
  State<ChannelWaveform> createState() => _ChannelWaveformState();
}

class _ChannelWaveformState extends State<ChannelWaveform> {
  late Future<List<Float32List>> _peaks = _load();

  Future<List<Float32List>> _load() =>
      AudioAnalysisService().waveform(widget.path, channels: widget.channels);

  @override
  void didUpdateWidget(ChannelWaveform old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path || old.channels != widget.channels) {
      _peaks = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: widget.height,
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: FutureBuilder<List<Float32List>>(
        future: _peaks,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text("Couldn't draw the waveform"));
          }
          if (!snapshot.hasData) {
            return const Center(
                child: CircularProgressIndicator(color: AppTheme.teal));
          }
          return LayoutBuilder(builder: (context, box) {
            void seek(double x) => widget.onSeek(
                widget.duration * (x / box.maxWidth).clamp(0.0, 1.0));
            final total = widget.duration.inMilliseconds;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => seek(d.localPosition.dx),
              onHorizontalDragUpdate: (d) => seek(d.localPosition.dx),
              child: CustomPaint(
                size: Size(box.maxWidth, widget.height),
                painter: _WaveformPainter(
                  snapshot.data!,
                  total == 0 ? 0 : widget.position.inMilliseconds / total,
                  Theme.of(context).textTheme.bodySmall?.color ?? Colors.grey,
                ),
              ),
            );
          });
        },
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  final List<Float32List> peaks;
  final double progress;
  final Color labelColor;

  _WaveformPainter(this.peaks, this.progress, this.labelColor);

  @override
  void paint(Canvas canvas, Size size) {
    final lane = size.height / peaks.length;
    final paint = Paint()..strokeWidth = 2;
    const step = 3.0;

    for (var ch = 0; ch < peaks.length; ch++) {
      final data = peaks[ch];
      if (data.isEmpty) continue;
      final mid = lane * (ch + 0.5);
      for (var x = 1.0; x < size.width; x += step) {
        final from =
            (x / size.width * data.length).floor().clamp(0, data.length - 1);
        final to = ((x + step) / size.width * data.length)
            .ceil()
            .clamp(from + 1, data.length);
        var level = 0.0;
        for (var i = from; i < to; i++) {
          if (data[i] > level) level = data[i];
        }
        final h = (level * (lane / 2 - 3)).clamp(1.0, lane / 2);
        paint.color = x / size.width <= progress
            ? AppTheme.teal
            : AppTheme.teal.withValues(alpha: 0.35);
        canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), paint);
      }
      if (peaks.length == 2) {
        TextPainter(
          text: TextSpan(
            text: ch == 0 ? 'L' : 'R',
            style: TextStyle(
                fontSize: 10, color: labelColor, fontWeight: FontWeight.w700),
          ),
          textDirection: TextDirection.ltr,
        )
          ..layout()
          ..paint(canvas, Offset(4, lane * ch + 2));
      }
    }

    final x = size.width * progress.clamp(0.0, 1.0);
    canvas.drawLine(
        Offset(x, 0), Offset(x, size.height), paint..color = AppTheme.orange);
  }

  @override
  bool shouldRepaint(_WaveformPainter old) =>
      old.progress != progress ||
      old.peaks != peaks ||
      old.labelColor != labelColor;
}
