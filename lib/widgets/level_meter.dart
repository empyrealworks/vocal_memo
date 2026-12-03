// lib/widgets/level_meter.dart
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Input level while recording. [db] is the latest peak (0 is the maximum);
/// [clipping] means the sound was recently too loud and distorted.
class LevelMeter extends StatelessWidget {
  /// Peaks at or above this count as clipping.
  static const clipDb = -0.5;

  final double db;
  final bool clipping;

  const LevelMeter({super.key, required this.db, required this.clipping});

  @override
  Widget build(BuildContext context) {
    // -60 dB to 0 dB; NaN and -infinity count as silence.
    final level = db.isFinite ? ((db + 60) / 60).clamp(0.0, 1.0) : 0.0;
    final color = clipping
        ? Colors.red
        : (db > -6 ? AppTheme.orange : AppTheme.teal);
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: level,
            minHeight: 8,
            color: color,
            backgroundColor: color.withValues(alpha: 0.15),
            semanticsLabel: 'Microphone level',
          ),
        ),
        const SizedBox(height: 6),
        // Fixed height so the layout doesn't jump.
        SizedBox(
          height: 18,
          child: clipping
              ? const Text(
                  'Too loud. Move the phone further away.',
                  style: TextStyle(
                      color: Colors.red,
                      fontSize: 12,
                      fontWeight: FontWeight.w600),
                )
              : null,
        ),
      ],
    );
  }
}
