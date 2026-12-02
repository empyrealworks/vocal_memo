import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:vocal_memo/services/audio_service.dart';

class FakeRecorder implements AudioRecorder {
  FakeRecorder(this.level);
  final double level;
  final started = <RecordConfig>[];
  bool stopped = false;

  @override
  Future<void> start(RecordConfig config, {required String path}) async => started.add(config);
  @override
  Future<Amplitude> getAmplitude() async => Amplitude(current: level, max: level);
  @override
  Future<List<InputDevice>> listInputDevices() async => const [
        InputDevice(id: '1', label: 'Phone (FM tuner, )'),
        InputDevice(id: '2', label: 'Phone (built-in microphone, bottom)'),
      ];
  @override
  Future<String?> stop() async {
    stopped = true;
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<List<FakeRecorder>> open(List<double> levels, RecordConfig config) async {
    final made = <FakeRecorder>[];
    final service = AudioService(createRecorder: () {
      final r = FakeRecorder(levels[made.length]);
      made.add(r);
      return r;
    });
    var n = 0;
    await service.openMicrophone(config, () => '/nonexistent/${n++}.m4a');
    return made;
  }

  const stereo = RecordConfig(sampleRate: 16000, numChannels: 2);

  test('a working microphone is used as configured', () async {
    final made = await open([-40, -40], stereo);
    expect(made.length, 1);
    expect(made.single.stopped, false);
  });

  test('digital silence is not mistaken for a stuck microphone', () async {
    expect((await open([double.negativeInfinity, -40], stereo)).length, 1);
  });

  test('a stuck microphone is retried with a different setup', () async {
    final made = await open([-160, -40], stereo);
    expect(made.length, 2);
    final retry = made[1].started.single;
    expect(retry.device?.id, '2');
    expect(retry.numChannels, 1);
    expect(retry.sampleRate, 48000);
    expect(made[0].stopped, true);
  });

  test('a microphone the user picked is left alone', () async {
    final made = await open([-160, -40],
        const RecordConfig(device: InputDevice(id: '9', label: 'x')));
    expect(made.length, 1);
  });
}
