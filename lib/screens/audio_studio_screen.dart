// lib/screens/audio_studio_screen.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/audio_effects.dart';
import '../models/recording.dart';
import '../providers/audio_studio_provider.dart';
import '../providers/playback_provider.dart';
import '../providers/recording_provider.dart';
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

  AudioEffects _fx = AudioEffects.none;
  bool _busy = false;
  bool _editEq = false;
  bool _spectrogram = false;

  /// Processed clip being listened to, and where it starts in the original.
  String? _preview;
  int _previewChannels = 1;
  Duration _previewStart = Duration.zero;

  Recording get _rec => widget.recording;
  String get _path => _preview ?? _rec.filePath;
  bool get _hasEffects => _fx.isActiveFor(_rec.numChannels);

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

  // ── Listening ─────────────────────────────────────────────────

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
        final fx = _fx;
        final clip = await ref.read(audioStudioServiceProvider).renderPreview(
            _rec, fx, start: start, length: _previewLength);
        if (!mounted) return _deleteClip(clip);

        final old = _preview;
        setState(() {
          _preview = clip;
          _previewChannels = fx.outputChannels(_rec.numChannels);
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
        // Read first: the copy is still saved if the user leaves meanwhile.
        final recordings = ref.read(recordingProvider.notifier);
        await ref.read(playbackProvider.notifier).pause();
        final copy =
            await ref.read(audioStudioServiceProvider).renderCopy(_rec, _fx);
        await recordings.addRecording(copy);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Saved as a new recording'),
          backgroundColor: AppTheme.teal,
        ));
        Navigator.pop(context);
      });

  // ── Presets ───────────────────────────────────────────────────

  Future<void> _savePreset() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save preset'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 24,
          decoration: const InputDecoration(
            labelText: 'Name',
            helperText: 'Using an existing name replaces that preset',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('Save')),
        ],
      ),
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !mounted) return;
    if (AudioEffects.presets.containsKey(trimmed)) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('"$trimmed" is built in. Pick another name.')));
      return;
    }
    await ref.read(savedPresetsProvider.notifier).save(trimmed, _fx);
  }

  void _removePreset(String name, AudioEffects effects) {
    final presets = ref.read(savedPresetsProvider.notifier);
    presets.remove(name);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Deleted "$name"'),
      action: SnackBarAction(
          label: 'Undo', onPressed: () => presets.save(name, effects)),
    ));
  }

  // ── Build ─────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Audio Studio'),
        actions: [
          TextButton(
            onPressed: _busy || !_hasEffects ? null : _save,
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
          _buildPlayer(),
          const SizedBox(height: 20),
          _buildAnalyser(),
          const SizedBox(height: 20),
          _buildPresets(),
          const SizedBox(height: 12),
          ..._buildEffects(),
        ],
      ),
    );
  }

  /// The position changes 20 times a second; only these parts follow it.
  Widget _buildPlayer() => Consumer(builder: (context, ref, _) {
        final playback = ref.watch(playbackProvider);
        final player = ref.read(playbackProvider.notifier);
        final playingOriginal = playback.isPlaying && _preview == null;
        final playingPreview = playback.isPlaying && _preview != null;
        final channels = _preview == null ? _rec.numChannels : _previewChannels;
        return Column(
          children: [
            ChannelWaveform(
              path: _path,
              channels: channels,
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
                    style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.orange),
                    onPressed: _busy || !_hasEffects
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
          ],
        );
      });

  Widget _buildAnalyser() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title('Frequency analyser'),
          Wrap(
            spacing: 8,
            children: [
              FilterChip(
                label: const Text('Equaliser'),
                selected: _editEq && !_spectrogram,
                onSelected: (on) => setState(() {
                  _editEq = on;
                  _spectrogram = false;
                }),
              ),
              FilterChip(
                label: const Text('Spectrogram'),
                selected: _spectrogram,
                onSelected: (on) => setState(() => _spectrogram = on),
              ),
              if (_fx.hasEq)
                ActionChip(
                  label: const Text('Reset equaliser'),
                  onPressed: _busy
                      ? null
                      : () => _setFx(_fx.copyWith(eq: AudioEffects.none.eq)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Consumer(builder: (context, ref, _) {
            final playback = ref.watch(playbackProvider);
            return SpectrumView(
              path: _path,
              position: playback.position,
              duration: _preview == null ? _rec.duration : playback.duration,
              spectrogram: _spectrogram,
              effects: _fx,
              onSeek: ref.read(playbackProvider.notifier).seek,
              onEqChanged: _editEq && !_busy
                  ? (eq) => _setFx(_fx.copyWith(eq: eq))
                  : null,
            );
          }),
          if (_editEq && !_spectrogram)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Drag the dots up or down: ${[
                  for (var i = 0; i < AudioEffects.eqBands.length; i++)
                    '${_hz(AudioEffects.eqBands[i])} ${_fx.eq[i] > 0 ? '+' : ''}'
                        '${_fx.eq[i].toStringAsFixed(1)} dB'
                ].join(', ')}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      );

  static String _hz(double hz) =>
      hz >= 1000 ? '${(hz / 1000).round()} kHz' : '${hz.round()} Hz';

  Widget _buildPresets() {
    final saved = ref.watch(savedPresetsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title('Presets'),
        Wrap(
          spacing: 8,
          children: [
            for (final p in AudioEffects.presets.entries)
              ChoiceChip(
                label: Text(p.key),
                selected: p.value.sameAs(_fx),
                onSelected: _busy ? null : (_) => _setFx(p.value),
              ),
            for (final p in saved.entries)
              InputChip(
                label: Text(p.key),
                selected: p.value.sameAs(_fx),
                onSelected: _busy ? null : (_) => _setFx(p.value),
                onDeleted: () => _removePreset(p.key, p.value),
                deleteButtonTooltipMessage: 'Delete preset',
              ),
            if (_hasEffects)
              ActionChip(
                avatar: const Icon(Icons.add, size: 18),
                label: const Text('Save as preset'),
                onPressed: _savePreset,
              ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildEffects() => [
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
        const SizedBox(height: 12),
        _title('Timing'),
        _effect(
          'Shorten pauses',
          'Cuts long silences down to a short gap',
          _fx.pauseSeconds != null,
          (on) => _setFx(_fx.copyWith(pauseSeconds: () => on ? 1 : null)),
          [
            _slider('Longer than', _fx.pauseSeconds ?? 1, 0.5, 5, 's',
                (v) => _setFx(_fx.copyWith(pauseSeconds: () => v)),
                steps: 9),
          ],
        ),
        _slider('Fade in', _fx.fadeIn, 0, 10, 's',
            (v) => _setFx(_fx.copyWith(fadeIn: v)),
            steps: 20),
        _slider('Fade out', _fx.fadeOut, 0, 10, 's',
            (v) => _setFx(_fx.copyWith(fadeOut: v)),
            steps: 20),
        if (_rec.isStereo) ...[
          const SizedBox(height: 12),
          _title('Stereo'),
          _effect('Convert to mono', 'Mixes left and right together', _fx.mono,
              (on) => _setFx(_fx.copyWith(mono: on))),
          if (!_fx.mono) ...[
            _effect('Swap sides', 'Exchanges left and right', _fx.swapSides,
                (on) => _setFx(_fx.copyWith(swapSides: on))),
            _slider('Balance', _fx.balance * 100, -100, 100, '%',
                (v) => _setFx(_fx.copyWith(balance: v / 100)),
                steps: 20),
          ],
        ],
        const SizedBox(height: 8),
        Text(
          'A limiter is added whenever an effect changes the sound, so boosts '
          'do not distort.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ];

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

  /// Moves in whole units unless [steps] is given.
  Widget _slider(String label, double value, double min, double max,
      String unit, ValueChanged<double> onChanged,
      {int? steps}) {
    final divisions = steps ?? (max - min).round();
    final decimals = (max - min) / divisions < 1 ? 1 : 0;
    return Row(
      children: [
        SizedBox(width: 84, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            // Rounded so equal settings compare equal.
            onChanged: _busy
                ? null
                // Adding 0.0 turns -0.0 into 0.0.
                : (v) =>
                    onChanged(double.parse(v.toStringAsFixed(decimals)) + 0.0),
          ),
        ),
        SizedBox(
          width: 60,
          child: Text('${value.toStringAsFixed(decimals)} $unit',
              textAlign: TextAlign.end),
        ),
      ],
    );
  }
}
