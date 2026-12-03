// lib/widgets/batch_effects_dialog.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/audio_effects.dart';
import '../models/recording.dart';
import '../providers/audio_studio_provider.dart';
import '../providers/recording_provider.dart';
import '../services/error_reporter.dart';
import '../theme/app_theme.dart';

/// Lets the user pick a preset; returns its effects, or null if dismissed.
Future<AudioEffects?> pickPreset(BuildContext context) =>
    showModalBottomSheet<AudioEffects>(
      context: context,
      builder: (ctx) => Consumer(builder: (ctx, ref, _) {
        final presets = {
          ...AudioEffects.presets,
          ...ref.watch(savedPresetsProvider),
        }..remove('Off');
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text('Apply a preset',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('Makes an edited copy of each recording'),
              ),
              for (final p in presets.entries)
                ListTile(
                  leading: const Icon(Icons.equalizer_rounded,
                      color: AppTheme.teal),
                  title: Text(p.key),
                  onTap: () => Navigator.pop(ctx, p.value),
                ),
            ],
          ),
        );
      }),
    );

/// Applies [effects] to each recording in turn, saving copies. Pops with a
/// summary to show.
class BatchEffectsDialog extends ConsumerStatefulWidget {
  final List<Recording> recordings;
  final AudioEffects effects;

  const BatchEffectsDialog(
      {super.key, required this.recordings, required this.effects});

  @override
  ConsumerState<BatchEffectsDialog> createState() => _BatchEffectsDialogState();
}

class _BatchEffectsDialogState extends ConsumerState<BatchEffectsDialog> {
  int _current = 0;
  bool _stop = false;

  @override
  void initState() {
    super.initState();
    _process();
  }

  Future<void> _process() async {
    final studio = ref.read(audioStudioServiceProvider);
    final recordings = ref.read(recordingProvider.notifier);
    var saved = 0, skipped = 0, failed = 0;

    for (final recording in widget.recordings) {
      if (_stop || !mounted) break;
      setState(() => _current++);
      try {
        // Not downloaded, or the preset only has stereo tools.
        if (!await File(recording.filePath).exists() ||
            !widget.effects.isActiveFor(recording.numChannels)) {
          skipped++;
          continue;
        }
        await recordings
            .addRecording(await studio.renderCopy(recording, widget.effects));
        saved++;
      } catch (e, st) {
        // One bad file shouldn't stop the rest.
        await ErrorReporter.capture(e, st, reason: 'Batch effects');
        failed++;
      }
    }

    if (!mounted) return;
    Navigator.pop(
      context,
      [
        saved == 1 ? 'Saved 1 edited copy' : 'Saved $saved edited copies',
        if (skipped > 0) '$skipped skipped',
        if (failed > 0) '$failed failed',
      ].join(', '),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Applying preset'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Recording $_current of ${widget.recordings.length}'),
            const SizedBox(height: 16),
            const LinearProgressIndicator(color: AppTheme.teal),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _stop ? null : () => setState(() => _stop = true),
            child: Text(_stop ? 'Stopping after this one…' : 'Stop'),
          ),
        ],
      ),
    );
  }
}
