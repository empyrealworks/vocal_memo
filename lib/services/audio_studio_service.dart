// lib/services/audio_studio_service.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../models/audio_effects.dart';
import '../models/recording.dart';
import 'audio_service.dart';

/// Renders Audio Studio effects. Originals are never changed.
class AudioStudioService {
  /// ffmpeg arguments for one pass.
  static String command({
    required String input,
    required String output,
    required String filters,
    double? start,
    double? length,
  }) {
    final isAac = output.endsWith('.m4a') || output.endsWith('.aac');
    return [
      '-y',
      if (start != null) '-ss ${start.toStringAsFixed(3)}',
      if (length != null) '-t ${length.toStringAsFixed(3)}',
      '-i "$input" -vn',
      if (filters.isNotEmpty) '-af "$filters"',
      if (isAac) '-c:a aac -b:a 192k',
      '"$output"',
    ].join(' ');
  }

  /// The effects that apply to the part of a recording from [start] lasting
  /// [length]: fades belong only to the real beginning and end.
  static AudioEffects forClip(
    AudioEffects fx, {
    required double start,
    required double length,
    required double total,
  }) =>
      fx.copyWith(
        fadeIn: start > 0 ? 0 : fx.fadeIn,
        fadeOut: start + length < total - 0.05 ? 0 : fx.fadeOut,
      );

  /// Renders a temporary clip of up to [length] from [start] for listening.
  Future<String> renderPreview(
    Recording recording,
    AudioEffects effects, {
    required Duration start,
    required Duration length,
  }) async {
    final total = _seconds(recording.duration);
    final from = _seconds(start);
    final clip = math.min(_seconds(length), total - from);
    final output = await _tempPath(recording.filePath.split('.').last);
    await _render(
      input: recording.filePath,
      output: output,
      fx: forClip(effects, start: from, length: clip, total: total),
      channels: recording.numChannels,
      total: clip,
      start: from,
      length: clip,
    );
    return output;
  }

  /// Renders the whole recording and describes the result as a new recording,
  /// which the caller saves.
  Future<Recording> renderCopy(Recording recording, AudioEffects effects) async {
    final dir = await getApplicationDocumentsDirectory();
    final output = '${dir.path}/recordings/${const Uuid().v4()}'
        '.${recording.filePath.split('.').last}';
    await _render(
      input: recording.filePath,
      output: output,
      fx: effects,
      channels: recording.numChannels,
      total: _seconds(recording.duration),
    );
    return Recording(
      id: const Uuid().v4(),
      fileName: output.split('/').last,
      title: '${recording.displayTitle} (Edited)',
      filePath: output,
      createdAt: DateTime.now(),
      duration: await probeDuration(output) ?? recording.duration,
      numChannels: effects.outputChannels(recording.numChannels),
    );
  }

  Future<void> _render({
    required String input,
    required String output,
    required AudioEffects fx,
    required int channels,
    required double total,
    double? start,
    double? length,
  }) async {
    // Shortening pauses changes the length, so where the fade-out starts is
    // only known after a first pass (lossless, to avoid encoding twice).
    if (fx.pauseSeconds != null && fx.fadeOut > 0) {
      final middle = await _tempPath('flac');
      try {
        await _run(command(
          input: input,
          output: middle,
          filters: fx.copyWith(fadeIn: 0, fadeOut: 0).chain(channels: channels),
          start: start,
          length: length,
        ), middle);
        final duration = await _audibleDuration(middle);
        final fades = AudioEffects(fadeIn: fx.fadeIn, fadeOut: fx.fadeOut);
        await _run(command(
          input: middle,
          output: output,
          filters: fades.chain(
              channels: fx.outputChannels(channels),
              fadeOutAt: duration - fx.fadeOut),
        ), output);
      } finally {
        await _delete(middle);
      }
      return;
    }

    await _run(command(
      input: input,
      output: output,
      filters: fx.chain(channels: channels, fadeOutAt: total - fx.fadeOut),
      start: start,
      length: length,
    ), output);
    if (fx.pauseSeconds != null) {
      try {
        await _audibleDuration(output);
      } catch (_) {
        await _delete(output);
        rethrow;
      }
    }
  }

  Future<double> _audibleDuration(String path) async {
    final duration = await probeDuration(path);
    if (duration == null || duration < const Duration(milliseconds: 200)) {
      throw const RecordingException(
          'This part is too quiet to shorten pauses: nothing would be left. '
          'Turn off "Shorten pauses" or raise the gain in a copy first.');
    }
    return _seconds(duration);
  }

  Future<void> _run(String command, String output) async {
    final session = await FFmpegKit.execute(command);
    if (ReturnCode.isSuccess(await session.getReturnCode())) return;
    if (kDebugMode) print('Studio render failed: ${await session.getOutput()}');
    await _delete(output);
    throw StateError('ffmpeg effects failed');
  }

  /// Length of an audio file, or null if it has none.
  Future<Duration?> probeDuration(String path) async {
    final session = await FFprobeKit.getMediaInformation(path);
    final seconds =
        double.tryParse(session.getMediaInformation()?.getDuration() ?? '');
    return seconds == null
        ? null
        : Duration(milliseconds: (seconds * 1000).round());
  }

  Future<String> _tempPath(String ext) async =>
      '${(await getTemporaryDirectory()).path}/${const Uuid().v4()}.$ext';

  static Future<void> _delete(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  static double _seconds(Duration d) => d.inMilliseconds / 1000;
}
