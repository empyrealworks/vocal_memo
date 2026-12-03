import 'package:audio_waveforms/audio_waveforms.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_memo/models/audio_effects.dart';
import 'package:vocal_memo/models/recording.dart';
import 'package:vocal_memo/providers/audio_studio_provider.dart';
import 'package:vocal_memo/providers/playback_provider.dart';
import 'package:vocal_memo/providers/recording_provider.dart';
import 'package:vocal_memo/screens/audio_studio_screen.dart';
import 'package:vocal_memo/services/audio_studio_service.dart';
import 'package:vocal_memo/services/playback_service.dart';
import 'package:vocal_memo/widgets/batch_effects_dialog.dart';
import 'package:vocal_memo/widgets/level_meter.dart';

import '../test_utils.dart';

class FakePlayback implements PlaybackService {
  @override
  Stream<Duration> get onPositionChanged => const Stream.empty();
  @override
  Stream<PlayerState> get onPlayerStateChanged => const Stream.empty();
  @override
  Stream<void> get onCompletion => const Stream.empty();
  @override
  Future<Duration?> load(String filePath) async => const Duration(seconds: 30);
  @override
  Future<void> pause() async {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeStudio extends AudioStudioService {
  final rendered = <(String, AudioEffects)>[];
  @override
  Future<Recording> renderCopy(Recording recording, AudioEffects effects) async {
    rendered.add((recording.id, effects));
    return recording.copyWith(id: '${recording.id}-edited');
  }
}

class FakePresets extends SavedPresetsNotifier {
  FakePresets() {
    state = const {'Mine': AudioEffects(gainDb: 4)};
  }
}

Recording stereo(String id, {String path = '/none.m4a'}) => Recording(
      id: id,
      fileName: 'a.m4a',
      title: 'Memo',
      filePath: path,
      createdAt: DateTime(2026),
      duration: const Duration(seconds: 30),
      numChannels: 2,
    );

void main() {
  late FakeStudio studio;
  late FakeStorageService storage;

  Widget app(Widget home) {
    studio = FakeStudio();
    storage = FakeStorageService();
    return ProviderScope(
      overrides: [
        ...fakeOverrides(storage),
        playbackServiceProvider.overrideWith((ref) => FakePlayback()),
        audioStudioServiceProvider.overrideWithValue(studio),
        savedPresetsProvider.overrideWith((ref) => FakePresets()),
      ],
      child: MaterialApp(home: home),
    );
  }

  testWidgets('everything fits a small phone, and a preset can be saved to a copy',
      (tester) async {
    tester.view.physicalSize = const Size(320, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(app(Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => AudioStudioScreen(recording: stereo('a')))),
        child: const Text('open'),
      ),
    )));
    // Keeps the recordings list alive, as the home screen does.
    final container =
        ProviderScope.containerOf(tester.element(find.text('open')));
    container.listen(recordingProvider, (_, __) {});

    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Save as preset'), findsNothing);

    // Open every section, to check the layout with all controls showing.
    for (final name in ['Compressor', 'Noise gate', 'Low cut', 'Shorten pauses', 'Equaliser']) {
      await tester.tap(find.text(name));
      await tester.pump();
    }
    expect(find.text('Balance'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Mine'));
    await tester.pump();
    await tester.tap(find.text('Save copy'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(studio.rendered.single.$2.gainDb, 4);
    expect(storage.recordings.single.id, 'a-edited');
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch skips recordings that are not on the phone', (tester) async {
    String? summary;
    await tester.pumpWidget(app(Builder(
      builder: (context) => TextButton(
        onPressed: () async => summary = await showDialog<String>(
          context: context,
          builder: (_) => BatchEffectsDialog(
            // This test file stands in for audio that exists.
            recordings: [stereo('here', path: 'pubspec.yaml'), stereo('gone')],
            effects: const AudioEffects(gainDb: 4),
          ),
        ),
        child: const Text('go'),
      ),
    )));
    await tester.tap(find.text('go'));
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(summary, 'Saved 1 edited copy, 1 skipped');
    expect(studio.rendered.single.$1, 'here');
  });

  testWidgets('the level meter warns only when clipping', (tester) async {
    Future<void> show(double db, bool clipping) => tester.pumpWidget(MaterialApp(
        home: Scaffold(body: LevelMeter(db: db, clipping: clipping))));
    await show(double.negativeInfinity, false);
    expect(find.textContaining('Too loud'), findsNothing);
    await show(0, true);
    expect(find.textContaining('Too loud'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
