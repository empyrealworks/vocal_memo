// lib/providers/auth_provider.dart
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vocal_memo/providers/connectivity_provider.dart';
import 'package:vocal_memo/providers/recording_provider.dart';
import 'package:vocal_memo/providers/settings_provider.dart';
import '../services/auth_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/cloud_backup_service.dart';
import '../services/rate_limit_service.dart';

// ─── Core auth ─────────────────────────────────────────────────────────────────

final authServiceProvider = Provider<AuthService>((ref) => AuthService());

final authStateProvider = StreamProvider<User?>((ref) {
  return ref.watch(authServiceProvider).authStateChanges;
});

// ─── Cloud services ────────────────────────────────────────────────────────────

final cloudSyncServiceProvider = Provider<CloudSyncService>((ref) {
  final authService = ref.watch(authServiceProvider);
  return CloudSyncService(authService);
});

final firebaseStorageServiceProvider = Provider<CloudBackupService>((ref) {
  final authService = ref.watch(authServiceProvider);
  final connService = ref.watch(connectivityServiceProvider);
  return CloudBackupService(authService, connService);
});

final rateLimitServiceProvider = Provider<RateLimitService>((ref) {
  final authService = ref.watch(authServiceProvider);
  return RateLimitService(authService);
});

// ─── Derived auth state ────────────────────────────────────────────────────────

final userTierProvider = Provider<UserTier>((ref) {
  ref.watch(authStateProvider);
  return ref.watch(authServiceProvider).userTier;
});

final canTranscribeProvider = Provider<bool>((ref) {
  ref.watch(authStateProvider);
  return ref.watch(authServiceProvider).canTranscribe;
});

final canTrimProvider = Provider<bool>((ref) {
  ref.watch(authStateProvider);
  return ref.watch(authServiceProvider).canTrim;
});

final dailyUsageProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  ref.watch(authStateProvider);
  final rateLimitService = ref.watch(rateLimitServiceProvider);
  return rateLimitService.getTodayUsage();
});

// ─── Audio auto-download ──────────────────────────────────────────────────────

/// Downloads missing audio once per app session and account, if the
/// "Auto-Download Audio" setting is on. Metadata comes from the Firestore
/// stream in [RecordingNotifier]. Watched by the root widget.
final cloudRestoreProvider = FutureProvider<void>((ref) async {
  final uid = ref.watch(authStateProvider.select((s) => s.value?.uid));
  final enabled = ref.watch(settingsProvider.select((s) => s.autoDownloadAudio));
  if (uid == null || !enabled) return;

  await ref.read(cloudSyncServiceProvider).restoreFromCloud(
        storageService: ref.read(firebaseStorageServiceProvider),
        localStorageService: ref.read(storageServiceProvider),
        autoDownloadAudio: true,
      );
  // Show the newly resolved file paths.
  await ref.read(recordingProvider.notifier).refreshRecordings();
});
