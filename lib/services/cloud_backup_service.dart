// lib/services/cloud_backup_service.dart
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'auth_service.dart';
import 'connectivity_service.dart';
import 'empyreal_api.dart';
import 'encryption_service.dart';

/// Thrown when an upload or download is attempted while the device is offline.
class OfflineException implements Exception {
  final String message;
  const OfflineException([this.message = 'No internet connection.']);
  @override
  String toString() => message;
}

/// Thrown when a transfer is interrupted mid-way by a lost connection.
class TransferInterruptedException implements Exception {
  final String message;
  const TransferInterruptedException(
      [this.message = 'Transfer interrupted. It will resume when you\'re back online.']);
  @override
  String toString() => message;
}

// Top-level so they can run in a background isolate.
Uint8List _encrypt(Uint8List bytes) => EncryptionService().encryptBytes(bytes);
Uint8List _decrypt(Uint8List bytes) => EncryptionService().decryptBytes(bytes);

class CloudBackupService {
  final AuthService _authService;
  final ConnectivityService _connectivity;
  final EmpyrealApi _api = EmpyrealApi.instance;

  CloudBackupService(this._authService, this._connectivity);

  /// The server refuses files of 95 MB and up.
  static const maxBytes = 94 * 1024 * 1024;

  String? get _userId => _authService.currentUser?.uid;

  /// One encrypted object per recording in the user's folder.
  String _objectPath(String recordingId) => 'users/$_userId/recordings/$recordingId.enc';

  // ─────────────────────────────────────────────────────────────
  // UPLOAD  (encrypt → upload → return download URL)
  // ─────────────────────────────────────────────────────────────

  /// Encrypts the audio file and uploads it to cloud storage (Cloudflare R2
  /// through the empyreal-api Worker).
  ///
  /// Throws [OfflineException] immediately if the device is offline.
  /// Throws [TransferInterruptedException] if the connection drops mid-transfer.
  /// Returns the download URL on success, or throws on any other failure.
  Future<String?> uploadRecording(
      String localPath,
      String recordingId, {
        void Function(double progress)? onProgress,
      }) async {
    if (_userId == null) return null;

    if (!await _connectivity.checkNow()) {
      throw const OfflineException(
          'You\'re offline. The backup will start automatically once you reconnect.');
    }

    final originalFile = File(localPath);
    if (!await originalFile.exists()) {
      debugPrint('❌ File not found: $localPath');
      return null;
    }

    // Encrypted on the device; only ciphertext leaves it.
    final rawBytes = await originalFile.readAsBytes();
    if (rawBytes.length > maxBytes) {
      throw EmpyrealApiException('backup_too_large', '${rawBytes.length} bytes');
    }
    // Off the UI thread: encrypting a long recording takes seconds.
    final encryptedBytes = await compute(_encrypt, rawBytes);

    try {
      debugPrint('☁️ Uploading encrypted audio for $recordingId…');
      final url = await _api.upload(_objectPath(recordingId), encryptedBytes, onProgress: onProgress);
      debugPrint('✅ Upload complete: $recordingId');
      return url;
    } on EmpyrealApiException catch (e) {
      if (e.isNetwork) throw const TransferInterruptedException();
      rethrow;
    }
  }

  // ─────────────────────────────────────────────────────────────
  // DOWNLOAD  (download → decrypt → save locally)
  // ─────────────────────────────────────────────────────────────

  /// Downloads the encrypted audio, decrypts it, and saves the plain audio
  /// file locally.
  ///
  /// Throws [OfflineException] when offline.
  /// Throws [TransferInterruptedException] on mid-transfer disconnection.
  /// Returns the local file path, or null for legacy Firebase Storage backups
  /// (which can't be reached). Throws on any other failure.
  Future<String?> downloadRecording(
      String downloadUrl,
      String recordingId,
      String fileName,
      ) async {
    if (_userId == null) return null;

    if (!EmpyrealApi.isOurUrl(downloadUrl)) {
      debugPrint('⚠️ Legacy Firebase backup for $recordingId is no longer reachable');
      return null;
    }

    if (!await _connectivity.checkNow()) {
      throw const OfflineException(
          'You\'re offline. This recording will download automatically once you reconnect.');
    }

    try {
      final dir = await getApplicationDocumentsDirectory();
      final recordingsDir = Directory('${dir.path}/recordings');
      if (!await recordingsDir.exists()) {
        await recordingsDir.create(recursive: true);
      }

      final finalLocalPath = '${recordingsDir.path}/$fileName';
      final finalFile = File(finalLocalPath);

      // Skip download if file already exists and is non-empty
      if (await finalFile.exists() && await finalFile.length() > 0) {
        debugPrint('✅ Audio already exists locally: $finalLocalPath');
        return finalLocalPath;
      }

      debugPrint('📥 Downloading encrypted audio for $recordingId…');
      final encryptedBytes = await _api.download(downloadUrl);
      final decryptedBytes = await compute(_decrypt, encryptedBytes);
      await finalFile.writeAsBytes(decryptedBytes);
      debugPrint('✅ Download & decrypt complete: $finalLocalPath');
      return finalLocalPath;
    } on EmpyrealApiException catch (e) {
      if (e.isNetwork) {
        throw const TransferInterruptedException(
            'Download interrupted. It will retry when you\'re back online.');
      }
      rethrow;
    }
  }

  // ─────────────────────────────────────────────────────────────
  // DELETE
  // ─────────────────────────────────────────────────────────────

  /// Deletes a recording's cloud backup. Best effort: offline deletes are
  /// retried the next time the recording is deleted or synced.
  Future<void> deleteRecording(String recordingId) async {
    if (_userId == null) return;
    try {
      await _api.deleteFile(_objectPath(recordingId));
      debugPrint('🗑️ Deleted recording from cloud: $recordingId');
    } catch (e) {
      debugPrint('⚠️ Could not delete cloud backup for $recordingId: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────
  // PATH UTILITIES
  // ─────────────────────────────────────────────────────────────

  /// Returns the correct device-specific local path for a recording file,
  /// regardless of what path was stored on a different device.
  ///
  /// If the stored [filePath] is still valid, it is returned as-is.
  /// Otherwise, the path is rebuilt from [appDocsDir]/recordings/[fileName].
  static Future<String> resolveLocalPath(
      String storedFilePath,
      String fileName,
      ) async {
    if (await File(storedFilePath).exists()) return storedFilePath;

    final dir = await getApplicationDocumentsDirectory();
    final rebuilt = '${dir.path}/recordings/$fileName';
    debugPrint('🔄 Path resolved: $storedFilePath → $rebuilt');
    return rebuilt;
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
}