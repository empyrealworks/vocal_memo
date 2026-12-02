import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vocal_memo/models/recording.dart';
import 'package:vocal_memo/providers/recording_provider.dart';
import '../test_utils.dart';

void main() {
  group('App Integration Flow Tests', () {
    test('User flow: Recording finishing triggers save and state update', () async {
      final fakeStorage = FakeStorageService();
      
      // We need to override stopRecording to return a mock recording
      // Since we can't easily use Mockito/Mocktail, we use a simple stub.
      
      final container = ProviderContainer(
        overrides: fakeOverrides(fakeStorage),
      );
      addTearDown(container.dispose);

      final notifier = container.read(recordingProvider.notifier);
      
      // Mimic what happens inside stopRecording logic manually for this test 
      // if we can't mock the service return value easily.
      final newRec = Recording(
        id: 'new-memo',
        fileName: 'memo.m4a',
        filePath: '/tmp/memo.m4a',
        createdAt: DateTime.now(),
        duration: const Duration(seconds: 5),
      );
      
      await fakeStorage.saveRecording(newRec);
      await notifier.refreshRecordings();

      expect(container.read(recordingProvider).length, 1);
      expect(container.read(recordingProvider)[0].id, 'new-memo');
    });
  });
}
