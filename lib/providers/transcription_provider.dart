// lib/providers/transcription_provider.dart
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/encryption_service.dart';
import '../services/transcription_service.dart';
import '../models/recording.dart';
import 'auth_provider.dart';
import 'recording_provider.dart';
import '../services/error_reporter.dart';

/// Speech-to-text (OpenAI via the empyreal-api Worker).
final transcriptionServiceProvider = Provider<TranscriptionService>((ref) => TranscriptionService());

/// State for tracking transcription progress
class TranscriptionState {
  final bool isTranscribing;
  final String? error;
  final double? progress; // 0.0 to 1.0

  const TranscriptionState({
    this.isTranscribing = false,
    this.error,
    this.progress,
  });

  TranscriptionState copyWith({
    bool? isTranscribing,
    String? error,
    double? progress,
  }) {
    return TranscriptionState(
      isTranscribing: isTranscribing ?? this.isTranscribing,
      error: error,
      progress: progress ?? this.progress,
    );
  }
}

/// StateNotifier for managing transcription state
class TranscriptionNotifier extends StateNotifier<TranscriptionState> {
  final TranscriptionService _service;
  final Ref _ref;

  TranscriptionNotifier(this._service, this._ref)
      : super(const TranscriptionState());

  /// Transcribe a recording
  Future<String?> transcribe(Recording recording) async {
    // Don't re-transcribe if already has transcript
    if (recording.transcript != null && recording.transcript!.isNotEmpty) {
      return recording.transcript;
    }

    try {
      // Update state to show transcribing
      state = const TranscriptionState(isTranscribing: true);

      final authService = _ref.read(authServiceProvider);
      if (kDebugMode) print('🎙️ Transcribing recording: ${recording.id}');

      final transcript = await _service.transcribeAudioFile(recording.filePath);

      // 🔐 ENCRYPT BEFORE SAVING
      final encryptionService = EncryptionService();
      final encryptedTranscript = encryptionService.encrypt(transcript);
      // Update the recording with transcript
      final recordingNotifier = _ref.read(recordingProvider.notifier);
      final updatedRecording = recording.copyWith(
        transcript: encryptedTranscript,
        isTranscribing: false,
      );

      await recordingNotifier.updateRecording(updatedRecording);

      // Sync to cloud if user is authenticated
      if (authService.isAuthenticated) {
        if (kDebugMode) {
          print('☁️ Syncing transcript to cloud...');
        }
        final syncService = _ref.read(cloudSyncServiceProvider);
        await syncService.syncRecordingToCloud(updatedRecording);
      }

      // Update state
      state = const TranscriptionState(isTranscribing: false);

      if (kDebugMode) {
        print('✅ Transcription complete for ${recording.id}');
      }
      return transcript;
    } catch (e, st) {
      if (kDebugMode) {
        print('❌ Transcription failed for ${recording.id}: $e');
      }

      // Store the friendly message (and report it if it's our fault).
      state = TranscriptionState(
        isTranscribing: false,
        error: await ErrorReporter.capture(e, st, reason: 'Transcription'),
      );

      // Mark recording as not transcribing
      final recordingNotifier = _ref.read(recordingProvider.notifier);
      await recordingNotifier.updateRecording(
        recording.copyWith(isTranscribing: false),
      );

      rethrow;
    }
  }

  void reset() {
    state = const TranscriptionState();
  }
}

/// Provider for transcription state per recording
final transcriptionNotifierProvider =
StateNotifierProvider.family<TranscriptionNotifier, TranscriptionState, String>(
      (ref, recordingId) {
    final service = ref.watch(transcriptionServiceProvider);
    return TranscriptionNotifier(service, ref);
  },
);

/// Provider to get transcription status for a recording
final transcriptionStatusProvider = Provider.family<String, String>(
      (ref, recordingId) {
    final state = ref.watch(transcriptionNotifierProvider(recordingId));

    if (state.isTranscribing) {
      return 'Transcribing...';
    } else if (state.error != null) {
      return 'Transcription failed';
    } else {
      return 'Ready to transcribe';
    }
  },
);