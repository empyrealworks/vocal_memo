import 'dart:async';


import 'package:vocal_memo/models/recording.dart';
import 'package:vocal_memo/services/audio_service.dart';
import 'package:vocal_memo/services/storage_service.dart';
import 'package:vocal_memo/services/cloud_sync_service.dart';
import 'package:vocal_memo/services/cloud_backup_service.dart';
import 'package:vocal_memo/services/connectivity_service.dart';
import 'package:vocal_memo/services/sync_queue_service.dart';
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vocal_memo/providers/auth_provider.dart';
import 'package:vocal_memo/providers/connectivity_provider.dart';
import 'package:vocal_memo/providers/recording_provider.dart';

class FakeStorageService extends StorageService {
  List<Recording> recordings = [];
  @override
  Future<List<Recording>> getAllRecordings() async => recordings;
  @override
  Future<void> saveRecording(Recording recording) async => recordings.add(recording);
  @override
  Future<void> updateRecording(Recording recording) async {
    final index = recordings.indexWhere((r) => r.id == recording.id);
    if (index != -1) recordings[index] = recording;
  }
  @override
  Future<void> deleteRecording(String id) async => recordings.removeWhere((r) => r.id == id);
}

class FakeAudioService implements AudioService {
  Recording? toReturn;
  Object? stopError;
  @override
  Future<Recording> stopRecording() async {
    if (stopError != null) throw stopError!;
    return toReturn!;
  }

  // Like the real plugin when it never replies.
  @override
  Future<List<double>> extractWaveformData(String path) => Completer<List<double>>().future;
  @override
  Future<void> deleteRecording(String filePath) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeCloudSyncService implements CloudSyncService {
  @override
  Future<void> syncRecordingToCloud(Recording recording) async {}
  @override
  Future<void> deleteRecordingFromCloud(String recordingId) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeConnectivityService implements ConnectivityService {
  @override
  bool get isOnline => true;

  @override
  Stream<bool> get onConnectivityChanged => Stream.value(true);

  @override
  Future<void> init() async {}

  @override
  Future<bool> checkNow() async => true;

  @override
  void dispose() {}
}

class FakeSyncQueueService extends SyncQueueService {
  @override
  List<PendingSyncJob> peekAll() => [];
}

class FakeCloudBackupService implements CloudBackupService {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeUser implements User {
  @override
  String get uid => 'test-user';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// No Firebase, no plugins; signed out unless [user] is given.
List<Override> fakeOverrides(FakeStorageService storage,
        {FakeAudioService? audio, User? user}) => [
      authStateProvider.overrideWith((ref) => Stream.value(user)),
      canTranscribeProvider.overrideWithValue(false),
      canTrimProvider.overrideWithValue(false),
      dailyUsageProvider.overrideWith((ref) async => {'remaining': 10, 'canTranscribe': true}),
      storageServiceProvider.overrideWithValue(storage),
      audioServiceProvider.overrideWithValue(audio ?? FakeAudioService()),
      cloudSyncServiceProvider.overrideWithValue(FakeCloudSyncService()),
      firebaseStorageServiceProvider.overrideWithValue(FakeCloudBackupService()),
      connectivityServiceProvider.overrideWithValue(FakeConnectivityService()),
      syncQueueServiceProvider.overrideWithValue(FakeSyncQueueService()),
    ];
