// lib/services/transcription_service.dart
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'empyreal_api.dart';

/// The recording had no speech the model could pick up. Shown to the user
/// as-is (they can act on it); not reported as an error.
class NoSpeechException implements Exception {
  const NoSpeechException();
  @override
  String toString() => 'NoSpeechException';
}

/// Speech-to-text with OpenAI, through the empyreal-api Worker (no API key
/// in the app).
class TranscriptionService {
  TranscriptionService({EmpyrealApi? api}) : _api = api ?? EmpyrealApi.instance;

  final EmpyrealApi _api;

  /// Recordings above this are rejected by the transcription API.
  static const maxBytes = 25 * 1024 * 1024;

  /// Transcribes [audioFilePath].
  ///
  /// Throws [FileSystemException] if the file is missing, [NoSpeechException]
  /// if nothing could be transcribed, and [EmpyrealApiException] on API or
  /// network failures (code `too_large` for files over [maxBytes]).
  Future<String> transcribeAudioFile(String audioFilePath) async {
    final file = File(audioFilePath);
    if (!await file.exists()) {
      throw FileSystemException('Audio file not found', audioFilePath);
    }
    final size = await file.length();
    if (size > maxBytes) {
      throw EmpyrealApiException('too_large', 'Recording is ${size ~/ (1024 * 1024)} MB');
    }
    if (kDebugMode) debugPrint('🎤 Transcribing ${(size / 1024).toStringAsFixed(0)} KB');

    final text = await _api.transcribe(file, mimeType: _mimeType(audioFilePath));
    if (text.isEmpty) throw const NoSpeechException();
    return text;
  }

  static String _mimeType(String path) {
    switch (path.split('.').last.toLowerCase()) {
      case 'm4a': return 'audio/mp4';
      case 'wav': return 'audio/wav';
      case 'mp3': return 'audio/mpeg';
      case 'aac': return 'audio/aac';
      case 'flac': return 'audio/flac';
      case 'ogg': return 'audio/ogg';
      default: return 'audio/mp4';
    }
  }
}
