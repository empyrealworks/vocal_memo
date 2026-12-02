// lib/services/audio_service.dart
//
// audioplayers removed. Beeps are played via a short-lived PlayerController
// after writing the asset bytes to a temp file. This keeps audio_waveforms
// as the single audio dependency for the whole project.

import 'dart:async';
import 'dart:io';
import 'package:audio_waveforms/audio_waveforms.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'error_reporter.dart';
import '../models/recording.dart';
import '../models/recording_settings.dart';

/// Service for recording audio with optional beep cues.
///
/// Beep flow (when enabled):
///   start beep → mic opens → recording → mic closes → stop beep
///
/// Beeps are played via a temporary PlayerController. The MP3 asset is
/// written to the temp directory once per beep call (the OS caches the
/// write so the second call is negligible).
/// A recording problem the user can act on. [message] is shown as-is; set
/// [report] when the team should hear about it too.
class RecordingException implements Exception {
  final String message;
  final bool report;
  const RecordingException(this.message, {this.report = false});

  static const permissionDenied = RecordingException(
      'Vocal Memo needs microphone access to record. Allow it in your phone\'s app settings.');

  @override
  String toString() => message;
}

class AudioService {
  // Replaced when it hangs: the plugin queues calls per instance, so after one
  // stuck stop() every later call on that instance would wait forever too.
  AudioRecorder _audioRecorder;

  final AudioRecorder Function() _createRecorder;

  AudioService({AudioRecorder Function()? createRecorder})
      : this._(createRecorder ?? AudioRecorder.new);

  AudioService._(this._createRecorder) : _audioRecorder = _createRecorder();

  /// Longest we wait for the recorder to finish writing the file. The plugin's
  /// stop() never returns if the microphone has stopped delivering audio.
  static const _stopTimeout = Duration(seconds: 20);

  String? _currentRecordingPath;
  DateTime? _recordingStartTime;
  Duration _accumulatedDuration = Duration.zero;
  bool _isPaused = false;
  int _currentChannels = 1;

  // Stored at startRecording so stopRecording honours the same setting.
  bool _enableBeeps = true;

  Future<bool> get isRecording => _audioRecorder.isRecording();

  Future<bool> requestMicrophonePermission() async {
    return _audioRecorder.hasPermission();
  }

  /// Requests permissions for Bluetooth / nearby devices on Android 12+.
  Future<bool> requestNearbyDevicesPermission() async {
    if (Platform.isAndroid) {
      final status = await Permission.bluetoothConnect.request();
      return status.isGranted;
    }
    return true; // Not required on other platforms for basic listing
  }

  /// Lists available audio input devices (including Bluetooth and wired).
  Future<List<InputDevice>> listInputDevices() async {
    // Attempting to request permission here ensures devices like Bluetooth
    // headsets are visible to the package.
    await requestNearbyDevicesPermission();
    return _audioRecorder.listInputDevices();
  }

  /// Cleans up long, cluttered hardware labels from the `record` package.
  ///
  /// Example mappings:
  /// - "Device (built-in microphone, bottom)" -> "Internal Mic (Bottom)"
  /// - "Device (Bluetooth telephony SCO, ...)" -> "Device (Bluetooth)"
  static String cleanDeviceLabel(String label) {
    if (label == "Default Microphone") return "Default";

    // Check for internal microphones
    if (label.contains('built-in microphone')) {
      final parts = label.split(',');
      if (parts.length > 1) {
        final location = parts.last.replaceAll(')', '').trim();
        return 'Internal Mic (${location[0].toUpperCase()}${location.substring(1)})';
      }
      return 'Internal Mic';
    }

    // Check for Bluetooth devices
    if (label.toLowerCase().contains('bluetooth')) {
      final parenIndex = label.indexOf('(');
      if (parenIndex != -1) {
        final name = label.substring(0, parenIndex).trim();
        return '$name (Bluetooth)';
      }
      return label;
    }

    // Check for FM Tuner
    if (label.toLowerCase().contains('fm tuner')) {
      return 'FM Tuner';
    }

    // For everything else, strip the device model name if it's outside parens
    // and just show what's inside if the outside part is long.
    final parenIndex = label.indexOf('(');
    if (parenIndex > 10) {
      // arbitrary length to catch model names
      final description = label
          .substring(parenIndex)
          .replaceAll('(', '')
          .replaceAll(')', '')
          .trim();
      if (description.isNotEmpty) {
        return description[0].toUpperCase() + description.substring(1);
      }
    }

    return label;
  }

  // ── Amplitude Stream ─────────────────────────────────────────────────────

  Stream<Amplitude> get onAmplitudeChanged =>
      _audioRecorder.onAmplitudeChanged(const Duration(milliseconds: 100));

  // ── Beep ─────────────────────────────────────────────────────────────────

  /// Plays a beep from [assets/sounds/].
  ///
  /// Writes the asset bytes to [tempDir] and plays via a short-lived
  /// [PlayerController]. The controller is disposed after the tone finishes.
  Future<void> _playBeep(bool isStart) async {
    PlayerController? beepController;

    File? tempFile;

    try {
      final assetKey =
          'assets/sounds/${isStart ? 'start_beep' : 'stop_beep'}.mp3';

      // Load asset bytes from bundle.
      final ByteData byteData = await rootBundle.load(assetKey);
      final Uint8List bytes = byteData.buffer.asUint8List();

      // Write to temp dir (reuses same filename each time — no leaking files).
      final tempDir = await getTemporaryDirectory();
      final tempPath = '${tempDir.path}/${isStart ? 'start' : 'stop'}_beep.mp3';
      tempFile = File(tempPath);
      await tempFile.writeAsBytes(bytes, flush: true);

      // Play with a dedicated controller.
      beepController = PlayerController();
      await beepController
          .preparePlayer(path: tempPath, shouldExtractWaveform: false)
          .timeout(const Duration(seconds: 3));
      await beepController.startPlayer().timeout(const Duration(seconds: 3));

      // Wait for natural completion (with a 3-second safety timeout).
      await beepController.onCompletion.first.timeout(
        const Duration(seconds: 3),
      );

      // Extra gap to ensure no bleed into the recording microphone open.
      await Future.delayed(const Duration(milliseconds: 150));
    } catch (e) {
      if (kDebugMode) print('Beep error (non-fatal): $e');
      // Beeps are optional — recording continues regardless of errors here.
    } finally {
      beepController?.dispose();
      // Temp file is small (<5 KB) and will be overwritten next time.
      // Only delete on errors; keeping it speeds up the next beep.
    }
  }

  // ── Recording ─────────────────────────────────────────────────────────────

  /// Starts a recording session.
  ///
  /// If [settings.enableBeeps] is true the start beep plays and completes
  /// before the microphone opens, so it is never captured in the file.
  ///
  /// Throws if the microphone can't be opened.
  Future<void> startRecording(RecordingSettings settings) async {
    try {
      final hasPermission = await requestMicrophonePermission();
      if (!hasPermission) throw RecordingException.permissionDenied;

      final dir = await getApplicationDocumentsDirectory();
      final recordingsDir = Directory('${dir.path}/recordings');
      if (!await recordingsDir.exists()) {
        await recordingsDir.create(recursive: true);
      }

      String newPath() =>
          '${recordingsDir.path}/${const Uuid().v4()}.${settings.audioFormat}';

      _enableBeeps = settings.enableBeeps;

      await WakelockPlus.enable();

      if (_enableBeeps) {
        if (kDebugMode) print('🔊 Playing start beep…');
        await _playBeep(true);
        if (kDebugMode) print('✅ Start beep done — opening microphone');
      }

      // Handle custom input device selection
      InputDevice? selectedDevice;
      if (settings.device != "Default Microphone") {
        final devices = await listInputDevices();
        try {
          // Find device by ID or Label
          selectedDevice = devices.firstWhere(
            (d) => d.id == settings.device || d.label == settings.device,
          );
        } catch (_) {
          if (kDebugMode) {
            print(
              'Selected device "${settings.device}" not found, using default.',
            );
          }
        }
      }

      // Stereo (2 channels) works best on the "Default" system device where the
      // OS can manage the dual internal mics. Selecting a specific hardware
      // port ID usually results in a mono stream from that specific mic.
      _currentChannels = (settings.stereoRecording && selectedDevice == null)
          ? 2
          : 1;

      if (kDebugMode) {
        print('🎙️ [RecordConfig] AutoGain: ${settings.autoGainControl}');
        print('🎙️ [RecordConfig] NoiseSuppress: ${settings.noiseSuppression}');
        print('🎙️ [RecordConfig] EchoCancel: ${settings.echoCancellation}');
        print('🎙️ [RecordConfig] Channels: $_currentChannels');
        print(
          '🎙️ [RecordConfig] Device: ${selectedDevice?.label ?? "Default"}',
        );
      }

      await openMicrophone(
        RecordConfig(
          encoder: _getEncoderFromFormat(settings.audioFormat),
          sampleRate: RecordingSettings.nearestSampleRate(settings.sampleRate),
          bitRate: settings.bitRate,
          autoGain: settings.autoGainControl,
          noiseSuppress: settings.noiseSuppression,
          echoCancel: settings.echoCancellation,
          numChannels: _currentChannels,
          device: selectedDevice,
        ),
        newPath,
      );

      _accumulatedDuration = Duration.zero;
      _isPaused = false;

      if (kDebugMode) print('🎙️ Recording started: $_currentRecordingPath');
    } catch (e) {
      if (kDebugMode) print('Error starting recording: $e');
      _currentRecordingPath = null;
      await WakelockPlus.disable();
      rethrow;
    }
  }

  /// Starts recording to [newPath], and tries once more with a different setup
  /// if no audio arrives.
  ///
  /// On some phones another listener (e.g. "Hey Google") keeps the microphone
  /// and our session gets nothing. Opening a second, differently configured
  /// session while the first is still open makes Android hand it over.
  @visibleForTesting
  Future<void> openMicrophone(RecordConfig config, String Function() newPath) async {
    _currentRecordingPath = newPath();
    _recordingStartTime = DateTime.now();
    await _audioRecorder.start(config, path: _currentRecordingPath!);

    // Only Android reports "nothing read yet" reliably. A microphone the user
    // picked is left alone.
    if (defaultTargetPlatform != TargetPlatform.android || config.device != null) return;
    if (await _audioArrives()) return;

    final stuck = _audioRecorder;
    final stuckPath = _currentRecordingPath!;
    final retry = _createRecorder();
    final path = newPath();
    try {
      final mics = (await retry.listInputDevices())
          .where((d) => d.label.contains('built-in microphone'));
      await retry.start(
        RecordConfig(
          encoder: config.encoder,
          // Must differ, or Android reuses the input that isn't working.
          sampleRate: config.sampleRate == 48000 ? 44100 : 48000,
          bitRate: config.bitRate,
          autoGain: config.autoGain,
          noiseSuppress: config.noiseSuppress,
          echoCancel: config.echoCancel,
          numChannels: 1,
          device: mics.isEmpty ? null : mics.first,
        ),
        path: path,
      );
    } catch (e, st) {
      // Keep the first session; the screen warns that there is no sound.
      ErrorReporter.record(e, st, reason: 'Microphone retry').ignore();
      return;
    }

    _audioRecorder = retry;
    _currentRecordingPath = path;
    _recordingStartTime = DateTime.now();
    _currentChannels = 1;
    ErrorReporter.record(StateError('No audio from the microphone; retried'),
            StackTrace.current, reason: 'Microphone retry').ignore();

    // Not awaited: this may never finish. Its file has no audio.
    stuck.stop().then((_) => File(stuckPath).delete()).ignore();
  }

  /// Whether any audio was read within 1.5 s. Exactly -160 means the plugin has
  /// read nothing; silence reads as another value (or -infinity).
  Future<bool> _audioArrives() async {
    for (var i = 0; i < 15; i++) {
      if ((await _audioRecorder.getAmplitude()).current != -160) return true;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  AudioEncoder _getEncoderFromFormat(String format) {
    switch (format) {
      case 'wav':
        return AudioEncoder.wav;
      case 'aac':
        return AudioEncoder.aacLc;
      case 'm4a':
        return AudioEncoder.aacLc;
      case 'flac':
        return AudioEncoder.flac;
      default:
        return AudioEncoder.aacLc;
    }
  }

  /// Stops the recording and returns the saved [Recording].
  ///
  /// The microphone closes first, then the stop beep plays (if enabled),
  /// so the beep is never captured in the file.
  ///
  /// Throws if nothing could be saved.
  Future<Recording> stopRecording() async {
    try {
      if (kDebugMode) print('⏹️ Stopping recording…');

      // Measured before stop(), which can take a while on long recordings.
      if (!_isPaused && _recordingStartTime != null) {
        _accumulatedDuration += DateTime.now().difference(_recordingStartTime!);
        _recordingStartTime = null;
      }

      final path = await _stopRecorder(_stopTimeout);
      await WakelockPlus.disable();

      if (path == null || _currentRecordingPath == null) {
        throw StateError('Recorder stopped without a file');
      }
      final written = File(path);
      if (!await written.exists() || await written.length() == 0) {
        throw const RecordingException(
            "No sound was captured, so there was nothing to save. Check that no other app is using the microphone.",
            report: true);
      }

      if (_enableBeeps) {
        if (kDebugMode) print('🔊 Playing stop beep…');
        await _playBeep(false);
      }

      final file = File(path);
      final recording = Recording(
        id: const Uuid().v4(),
        fileName: file.path.split('/').last,
        filePath: file.path,
        createdAt: DateTime.now().subtract(_accumulatedDuration),
        duration: _accumulatedDuration,
        numChannels: _currentChannels,
      );

      _currentRecordingPath = null;
      _accumulatedDuration = Duration.zero;
      _isPaused = false;

      if (kDebugMode) print('📝 Recording saved: ${recording.id}');
      return recording;
    } catch (e) {
      if (kDebugMode) print('Error stopping recording: $e');
      _currentRecordingPath = null;
      _recordingStartTime = null;
      _accumulatedDuration = Duration.zero;
      _isPaused = false;
      await WakelockPlus.disable();
      rethrow;
    }
  }

  /// Stops the recorder, giving up after [limit] if the microphone is stuck.
  Future<String?> _stopRecorder(Duration limit) async {
    try {
      return await _audioRecorder.stop().timeout(limit);
    } on TimeoutException {
      _audioRecorder = _createRecorder();
      throw const RecordingException(
          "Your phone's microphone stopped responding, so this recording couldn't be saved. "
          'Close Vocal Memo completely and try again. If it keeps happening, restart your phone.',
          report: true);
    }
  }

  Future<void> pauseRecording() async {
    try {
      await _audioRecorder.pause();
      if (!_isPaused && _recordingStartTime != null) {
        _accumulatedDuration += DateTime.now().difference(_recordingStartTime!);
        _isPaused = true;
      }
      if (kDebugMode) print('⏸️ Recording paused');
    } catch (e) {
      if (kDebugMode) print('Error pausing: $e');
    }
  }

  Future<void> resumeRecording() async {
    try {
      await _audioRecorder.resume();
      _recordingStartTime = DateTime.now();
      _isPaused = false;
      if (kDebugMode) print('▶️ Recording resumed');
    } catch (e) {
      if (kDebugMode) print('Error resuming: $e');
    }
  }

  Future<void> deleteRecording(String filePath) async {
    try {
      final file = File(filePath);
      if (await file.exists()) await file.delete();
    } catch (e) {
      if (kDebugMode) print('Error deleting: $e');
    }
  }

  /// Discards the current recording without saving — deletes the partial file.
  Future<void> discardRecording() async {
    try {
      final path = await _stopRecorder(const Duration(seconds: 5));
      await WakelockPlus.disable();
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      _currentRecordingPath = null;
      _recordingStartTime = null;
      _accumulatedDuration = Duration.zero;
      _isPaused = false;
      if (kDebugMode) print('🗑️ Recording discarded');
    } catch (e) {
      if (kDebugMode) print('Error discarding: $e');
      await WakelockPlus.disable();
    }
  }

  /// Extracts waveform data for caching; empty if it fails.
  ///
  /// The plugin never replies when the decoded audio is a little shorter than
  /// the file claims, hence the timeout.
  Future<List<double>> extractWaveformData(String path) async {
    final controller = PlayerController();
    try {
      // Use the extraction API from the latest documentation snippet
      return await controller.waveformExtraction.extractWaveformData(
        path: path,
        noOfSamples: 100, // Pre-calculate 100 points for the summary waveform
      ).timeout(const Duration(seconds: 60));
    } catch (e) {
      if (kDebugMode) print('Error extracting waveform: $e');
      return [];
    } finally {
      controller.dispose();
    }
  }

  void dispose() {
    WakelockPlus.disable();
    _audioRecorder.dispose();
  }
}
