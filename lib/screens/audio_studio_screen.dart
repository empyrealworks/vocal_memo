// lib/screens/audio_studio_screen.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/audio_effects.dart';
import '../models/recording.dart';
import '../providers/playback_provider.dart';
import '../providers/recording_provider.dart';
import '../services/audio_editor_service.dart';
import '../services/error_reporter.dart';
import '../theme/app_theme.dart';
import '../widgets/channel_waveform.dart';
import '../widgets/spectrum_view.dart';

/// Effects and frequency analyser. Saving makes a new recording; the original
/// is never changed.
class AudioStudioScreen extends ConsumerStatefulWidget {
  final Recording recording;
  const AudioStudioScreen({super.key, required this.recording});

  @override
  ConsumerState<AudioStudioScreen> createState() => _AudioStudioScreenState();
}

class _AudioStudioScreenState extends ConsumerState<AudioStudioScreen> {
  static const _previewLength = Duration(seconds: 15);

  final _editor = AudioEditorService();
  AudioEffects _fx = AudioEffects.none;
  bool _busy = false;

  /// Processed clip being listened to, and where it starts in the original.
  String? _preview;
  Duration _previewStart = Duration.zero;

  Recording get _rec => widget.recording;
  String get _path => _preview ?? _rec.filePath;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(playbackProvider.notifier).load(_rec.filePath);
    });
  }

  @override
  void dispose() {
    _deleteClip(_preview);
    super.dispose();
  }

  void _deleteClip(String? path) {
    if (path != null) File(path).delete().ignore();
  }

  void _setFx(AudioEffects fx) => setState(() => _fx = fx);

  Future<void> _run(String reason, Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e, st) {
      final message = await ErrorReporter.capture(e, st, reason: reason);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Plays the next 15 seconds with the current effects.
  Future<void> _playPreview() => _run('Studio preview', () async {
        final player = ref.read(playbackProvider.notifier);
        var start = _preview == null
            ? ref.read(playbackProvider).position
            : _previewStart;
        if (start >= _rec.duration - const Duration(seconds: 1)) {
          start = Duration.zero;
        }

        await player.pause();
        final clip = await _editor.applyEffects(
          inputPath: _rec.filePath,
          effects: _fx,
          start: start,
          length: _previewLength,
        );
        if (!mounted) return _deleteClip(clip);

        final old = _preview;
        setState(() {
          _preview = clip;
          _previewStart = start;
        });
        await player.load(clip);
        _deleteClip(old);
        await player.play();
      });

  /// Plays the original from the same place, for comparison.
  Future<void> _playOriginal() => _run('Studio playback', () async {
        final player = ref.read(playbackProvider.notifier);
        final old = _preview;
        final start =
            old == null ? ref.read(playbackProvider).position : _previewStart;
        setState(() => _preview = null);
        // Reloaded each time: the player is released when a track ends.
        await player.load(_rec.filePath);
        _deleteClip(old);
        if (start < _rec.duration - const Duration(milliseconds: 300)) {
          await player.seek(start);
        }
        await player.play();
      });

  Future<void> _save() => _run('Studio save', () async {
        await ref.read(playbackProvider.notifier).pause();
        final output =
            await _editor.applyEffects(inputPath: _rec.filePath, effects: _fx);
        if (!mounted) return _deleteClip(output);

        await ref.read(recordingProvider.notifier).addRecording(Recording(
              id: const Uuid().v4(),
              fileName: output.split('/').last,
              title: '${_rec.displayTitle} (Edited)',
              filePath: output,
              createdAt: DateTime.now(),
              duration: _rec.duration,
              numChannels: _rec.numChannels,
            ));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Saved as a new recording'),
          backgroundColor: AppTheme.teal,
        ));
        Navigator.pop(context);
      });

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackProvider);
    final player = ref.read(playbackProvider.notifier);
    final playingOriginal = playback.isPlaying && _preview == null;
    final playingPreview = playback.isPlaying && _preview != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Audio Studio'),
        actions: [
          TextButton(
            onPressed: _busy || !_fx.isActive ? null : _save,
            child: const Text('Save copy'),
          ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(color: AppTheme.teal),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ChannelWaveform(
            path: _path,
            channels: _rec.numChannels,
            duration: _preview == null ? _rec.duration : playback.duration,
            position: playback.position,
            onSeek: player.seek,
            height: _rec.isStereo ? 120 : 88,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : (playingOriginal ? player.pause : _playOriginal),
                  icon: Icon(playingOriginal
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded),
                  label: const Text('Original'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: AppTheme.orange),
                  onPressed: _busy || !_fx.isActive
                      ? null
                      : (playingPreview ? player.pause : _playPreview),
                  icon: Icon(playingPreview
                      ? Icons.pause_rounded
                      : Icons.auto_fix_high_rounded),
                  label: const Text('Preview 15 s'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _title('Frequency analyser'),
          SpectrumView(path: _path, position: playback.position),
          const SizedBox(height: 20),
          _title('Presets'),
          Wrap(
            spacing: 8,
            children: [
              for (final p in AudioEffects.presets.entries)
                ChoiceChip(
                  label: Text(p.key),
                  selected: p.value.filterChain == _fx.filterChain,
                  onSelected: _busy ? null : (_) => _setFx(p.value),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _title('Effects'),
          _slider('Gain', _fx.gainDb, -20, 20, 'dB',
              (v) => _setFx(_fx.copyWith(gainDb: v))),
          _effect(
            'Compressor',
            'Evens out loud and quiet parts',
            _fx.compressDb != null,
            (on) => _setFx(_fx.copyWith(compressDb: () => on ? -20 : null)),
            [
              _slider('Threshold', _fx.compressDb ?? -20, -50, 0, 'dB',
                  (v) => _setFx(_fx.copyWith(compressDb: () => v))),
              _slider('Ratio', _fx.compressRatio, 1, 10, ': 1',
                  (v) => _setFx(_fx.copyWith(compressRatio: v))),
            ],
          ),
          _effect(
            'Noise gate',
            'Quiets the gaps between words',
            _fx.gateDb != null,
            (on) => _setFx(_fx.copyWith(gateDb: () => on ? -45 : null)),
            [
              _slider('Threshold', _fx.gateDb ?? -45, -70, -15, 'dB',
                  (v) => _setFx(_fx.copyWith(gateDb: () => v))),
            ],
          ),
          _effect(
            'Low cut',
            'Removes rumble, wind and handling noise',
            _fx.highPassHz != null,
            (on) => _setFx(_fx.copyWith(highPassHz: () => on ? 80 : null)),
            [
              _slider('Below', _fx.highPassHz ?? 80, 40, 300, 'Hz',
                  (v) => _setFx(_fx.copyWith(highPassHz: () => v))),
            ],
          ),
          _effect('Noise reduction', 'Reduces steady hiss and hum',
              _fx.reduceNoise, (on) => _setFx(_fx.copyWith(reduceNoise: on))),
          _effect(
              'Normalise loudness',
              'Brings the recording to a standard volume',
              _fx.normalize,
              (on) => _setFx(_fx.copyWith(normalize: on))),
          const SizedBox(height: 8),
          Text(
            'A limiter is always applied with effects, so boosts do not distort.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _title(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      );

  Widget _effect(
    String name,
    String hint,
    bool on,
    ValueChanged<bool> onChanged, [
    List<Widget> controls = const [],
  ]) =>
      Column(
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(name),
            subtitle: Text(hint),
            value: on,
            onChanged: _busy ? null : onChanged,
          ),
          if (on) ...controls,
        ],
      );

  Widget _slider(String label, double value, double min, double max,
          String unit, ValueChanged<double> onChanged) =>
      Row(
        children: [
          SizedBox(width: 76, child: Text(label)),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: (max - min).round(),
              onChanged: _busy ? null : (v) => onChanged(v.roundToDouble()),
            ),
          ),
          SizedBox(
            width: 60,
            child: Text('${value.round()} $unit', textAlign: TextAlign.end),
          ),
        ],
      );
}
