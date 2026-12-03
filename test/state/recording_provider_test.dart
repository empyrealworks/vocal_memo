import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vocal_memo/models/recording.dart';
import 'package:vocal_memo/providers/recording_provider.dart';
import 'package:vocal_memo/services/audio_service.dart';
import '../test_utils.dart';

void main() {
  test('RecordingNotifier initial state is empty', () {
    final container = ProviderContainer(
      overrides: fakeOverrides(FakeStorageService()),
    );
    addTearDown(container.dispose);

    expect(container.read(recordingProvider), []);
  });

  test('RecordingNotifier loads recordings from Hive on init', () async {
    final fakeStorage = FakeStorageService();
    fakeStorage.recordings = [
      Recording(
        id: '1',
        fileName: 'file.m4a',
        filePath: 'path',
        createdAt: DateTime.now(),
        duration: Duration.zero,
      )
    ];

    final container = ProviderContainer(
      overrides: fakeOverrides(fakeStorage),
    );
    addTearDown(container.dispose);

    container.read(recordingProvider); // created lazily
    await pumpEventQueue();

    expect(container.read(recordingProvider).length, 1);
    expect(container.read(recordingProvider)[0].id, '1');
  });

  test('RecordingNotifier deleteRecording removes from state and storage', () async {
    final fakeStorage = FakeStorageService();
    final rec = Recording(
      id: 'delete-me',
      fileName: 'file.m4a',
      filePath: 'path',
      createdAt: DateTime.now(),
      duration: Duration.zero,
    );
    fakeStorage.recordings = [rec];

    final container = ProviderContainer(
      overrides: fakeOverrides(fakeStorage),
    );
    addTearDown(container.dispose);

    container.read(recordingProvider);
    await pumpEventQueue();
    expect(container.read(recordingProvider).length, 1);

    await container.read(recordingProvider.notifier).deleteRecording('delete-me');

    expect(container.read(recordingProvider).length, 0);
    expect(fakeStorage.recordings.length, 0);
  });

  Recording memo(String id) => Recording(
      id: id, fileName: '$id.m4a', filePath: '/x/$id.m4a',
      createdAt: DateTime(2026), duration: const Duration(seconds: 5));

  test('stopRecording saves even if waveform extraction never replies', () async {
    final storage = FakeStorageService();
    final audio = FakeAudioService()..toReturn = memo('a');
    final container = ProviderContainer(overrides: fakeOverrides(storage, audio: audio));
    addTearDown(container.dispose);
    container.read(recordingProvider);
    await pumpEventQueue();

    await container.read(recordingProvider.notifier).stopRecording()
        .timeout(const Duration(seconds: 2));
    expect(storage.recordings.single.id, 'a');
    expect(container.read(recordingProvider).single.id, 'a');
  });

  test('stopRecording passes a stuck microphone on to the caller', () async {
    final audio = FakeAudioService()..stopError = const RecordingException('stuck');
    final container = ProviderContainer(
        overrides: fakeOverrides(FakeStorageService(), audio: audio));
    addTearDown(container.dispose);
    await pumpEventQueue();
    final notifier = container.read(recordingProvider.notifier);
    await expectLater(notifier.stopRecording(), throwsA(isA<RecordingException>()));
    expect(notifier.isRecording, false);
  });

  test('addRecording keeps the audio path; updating a deleted one does nothing', () async {
    final storage = FakeStorageService();
    final container = ProviderContainer(overrides: fakeOverrides(storage));
    addTearDown(container.dispose);
    container.read(recordingProvider);
    await pumpEventQueue();
    final notifier = container.read(recordingProvider.notifier);
    await notifier.addRecording(memo('trim'));
    expect(container.read(recordingProvider).single.filePath, '/x/trim.m4a');
    await notifier.updateRecording(memo('gone'));
    expect(container.read(recordingProvider).length, 1);
  });
}
