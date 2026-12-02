
import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'package:uuid/uuid.dart';
import '../models/audio_effects.dart';
import '../models/trim_segment.dart';

class AudioEditorService {
  /// Apply multiple trims to an audio file
  /// Keeps only the segments specified in keepSegments
  /// Returns the path to the new trimmed file
  Future<String?> applyMultipleTrims({
    required String inputPath,
    required List<TrimSegment> keepSegments,
  }) async {
    try {
      if (keepSegments.isEmpty) return null;

      final dir = await getApplicationDocumentsDirectory();
      final recordingsDir = Directory('${dir.path}/recordings');

      if (!await recordingsDir.exists()) {
        await recordingsDir.create(recursive: true);
      }

      // If only one segment, use simple trim
      if (keepSegments.length == 1) {
        return await _simpleTrim(
          inputPath: inputPath,
          startTime: keepSegments[0].start,
          endTime: keepSegments[0].end,
        );
      }

      // Same format as the source: -c copy can't put WAV or FLAC audio in an m4a.
      final ext = inputPath.split('.').last;

      // Multiple segments - extract and concatenate
      final tempFiles = <String>[];

      // Extract each segment
      for (int i = 0; i < keepSegments.length; i++) {
        final segment = keepSegments[i];
        final tempPath = '${recordingsDir.path}/temp_$i.$ext';

        final startStr = _formatDuration(segment.start);
        final durationStr = _formatDuration(segment.duration);

        final command = '-y -i "$inputPath" -ss $startStr -t $durationStr -c copy "$tempPath"';
        final session = await FFmpegKit.execute(command);
        final returnCode = await session.getReturnCode();

        if (ReturnCode.isSuccess(returnCode)) {
          tempFiles.add(tempPath);
        } else {
          // Clean up and return null
          for (var file in tempFiles) {
            File(file).deleteSync();
          }
          return null;
        }
      }

      // Create concat file list
      final concatListPath = '${recordingsDir.path}/concat_list.txt';
      final concatContent = tempFiles.map((f) => "file '$f'").join('\n');
      await File(concatListPath).writeAsString(concatContent);

      // Concatenate all segments
      final outputFileName = '${const Uuid().v4()}.$ext';
      final outputPath = '${recordingsDir.path}/$outputFileName';

      final concatCommand = '-y -f concat -safe 0 -i "$concatListPath" -c copy "$outputPath"';
      final concatSession = await FFmpegKit.execute(concatCommand);
      final concatReturnCode = await concatSession.getReturnCode();

      // Clean up temp files
      for (var file in tempFiles) {
        File(file).deleteSync();
      }
      File(concatListPath).deleteSync();

      if (ReturnCode.isSuccess(concatReturnCode)) {
        if (kDebugMode) {
          print('Multi-trim successful: $outputPath');
        }
        return outputPath;
      } else {
        final output = await concatSession.getOutput();
        if (kDebugMode) {
          print('Concatenation failed: $output');
        }
        return null;
      }
    } catch (e) {
      if (kDebugMode) {
        print('Error applying multiple trims: $e');
      }
      return null;
    }
  }

  /// Simple trim for single segment
  Future<String?> _simpleTrim({
    required String inputPath,
    required Duration startTime,
    required Duration endTime,
  }) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final recordingsDir = Directory('${dir.path}/recordings');

      final outputFileName = '${const Uuid().v4()}.${inputPath.split('.').last}';
      final outputPath = '${recordingsDir.path}/$outputFileName';

      final startTimeStr = _formatDuration(startTime);
      final duration = endTime - startTime;
      final durationStr = _formatDuration(duration);

      final command = '-y -i "$inputPath" -ss $startTimeStr -t $durationStr -c copy "$outputPath"';
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode)) {
        return outputPath;
      }
      return null;
    } catch (e) {
      if (kDebugMode) {
        print('Error in simple trim: $e');
      }
      return null;
    }
  }

  /// ffmpeg arguments for [applyEffects].
  static String effectsCommand({
    required String inputPath,
    required String outputPath,
    required AudioEffects effects,
    Duration? start,
    Duration? length,
  }) {
    final isAac = outputPath.endsWith('.m4a') || outputPath.endsWith('.aac');
    return [
      '-y',
      if (start != null) '-ss ${start.inMilliseconds / 1000}',
      if (length != null) '-t ${length.inMilliseconds / 1000}',
      '-i "$inputPath" -vn',
      if (effects.isActive) '-af "${effects.filterChain}"',
      if (isAac) '-c:a aac -b:a 192k',
      '"$outputPath"',
    ].join(' ');
  }

  /// Renders [effects] to a new file in the same format and returns its path.
  /// With [length] it renders a temporary preview clip. Throws on failure.
  Future<String> applyEffects({
    required String inputPath,
    required AudioEffects effects,
    Duration? start,
    Duration? length,
  }) async {
    final dir = length != null
        ? (await getTemporaryDirectory()).path
        : '${(await getApplicationDocumentsDirectory()).path}/recordings';
    final output = '$dir/${const Uuid().v4()}.${inputPath.split('.').last}';

    final session = await FFmpegKit.execute(effectsCommand(
      inputPath: inputPath,
      outputPath: output,
      effects: effects,
      start: start,
      length: length,
    ));
    if (!ReturnCode.isSuccess(await session.getReturnCode())) {
      if (kDebugMode) print('Effects failed: ${await session.getOutput()}');
      final partial = File(output);
      if (await partial.exists()) await partial.delete();
      throw StateError('ffmpeg effects failed');
    }
    return output;
  }

  /// The part of the recording between leading and trailing silence, or null
  /// if there is no silence to trim (or it couldn't be analysed).
  Future<TrimSegment?> detectSpeechRange(String filePath, Duration total) async {
    try {
      final session = await FFmpegKit.execute(
          '-i "$filePath" -af silencedetect=noise=-30dB:d=0.5 -f null -');
      return parseSpeechRange(await session.getOutput() ?? '', total);
    } catch (e) {
      if (kDebugMode) print('Error detecting silence: $e');
      return null;
    }
  }

  /// Reads ffmpeg's silencedetect output. Pauses in the middle are kept.
  static TrimSegment? parseSpeechRange(String output, Duration total) {
    const edge = Duration(milliseconds: 200);
    Duration seconds(String s) =>
        Duration(milliseconds: (double.parse(s) * 1000).round());

    final silences = <TrimSegment>[];
    Duration? open;
    for (final m in RegExp(r'silence_(start|end): (-?[\d.]+)').allMatches(output)) {
      final t = seconds(m.group(2)!);
      if (m.group(1) == 'start') {
        open = t.isNegative ? Duration.zero : t;
      } else if (open != null) {
        silences.add(TrimSegment(start: open, end: t));
        open = null;
      }
    }
    if (open != null) silences.add(TrimSegment(start: open, end: total));
    if (silences.isEmpty) return null;

    var start = Duration.zero;
    var end = total;
    if (silences.first.start <= edge) start = silences.first.end;
    if (silences.last.end >= total - edge) end = silences.last.start;

    if (start >= end) return null; // silent throughout
    if (start == Duration.zero && end == total) return null;
    return TrimSegment(start: start, end: end);
  }

  /// Format duration for FFmpeg (HH:MM:SS.mmm)
  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    String threeDigits(int n) => n.toString().padLeft(3, '0');

    final hours = twoDigits(duration.inHours);
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));
    final milliseconds = threeDigits(duration.inMilliseconds.remainder(1000));

    return '$hours:$minutes:$seconds.$milliseconds';
  }
}