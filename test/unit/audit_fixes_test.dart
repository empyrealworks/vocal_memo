import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_memo/models/recording.dart';
import 'package:vocal_memo/models/recording_settings.dart';
import 'package:vocal_memo/models/trim_segment.dart';
import 'package:vocal_memo/services/audio_editor_service.dart';

void main() {
  Recording rec({String? url}) => Recording(
      id: '1', fileName: 'a.m4a', filePath: 'a', createdAt: DateTime(2026),
      duration: Duration.zero, transcript: 'x', backupUrl: url);

  test('a transcript can be cleared', () {
    expect(rec().copyWith(clearTranscript: true).transcript, isNull);
    expect(rec().copyWith().transcript, 'x');
  });

  test('only reachable backups count as backed up', () {
    expect(rec().isBackedUp, false);
    expect(rec(url: 'https://firebasestorage.googleapis.com/v0/b/x').isBackedUp, false);
    expect(rec(url: 'https://api.example.com/v1/vocal_memo/files/a?token=t').isBackedUp, true);
  });

  test('unsupported sample rates map to the nearest supported one', () {
    expect(RecordingSettings.nearestSampleRate(16000), 16000);
    expect(RecordingSettings.nearestSampleRate(18000), 16000);
    expect(RecordingSettings.nearestSampleRate(38000), 44100);
  });

  group('speech range', () {
    const total = Duration(seconds: 10);
    TrimSegment? parse(String s) => AudioEditorService.parseSpeechRange(s, total);
    TrimSegment ms(int a, int b) =>
        TrimSegment(start: Duration(milliseconds: a), end: Duration(milliseconds: b));

    test('trims both ends and keeps pauses in the middle', () {
      expect(
          parse('silence_start: -0.01\nsilence_end: 1.5 | silence_duration: 1.5\n'
              'silence_start: 4\nsilence_end: 5 | silence_duration: 1\n'
              'silence_start: 8.5\n'),
          ms(1500, 8500));
    });
    test('a pause in the middle alone changes nothing', () {
      expect(parse('silence_start: 4\nsilence_end: 5'), isNull);
    });
    test('no silence, or all silence, changes nothing', () {
      expect(parse(''), isNull);
      expect(parse('silence_start: 0\nsilence_end: 10'), isNull);
    });
  });
}
