// lib/services/error_reporter.dart
import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

import 'audio_service.dart';
import 'auth_service.dart';
import 'cloud_backup_service.dart';
import 'empyreal_api.dart';
import 'transcription_service.dart';

/// What users see when something fails, and the single place that talks to
/// Crashlytics.
///
/// Policy: only errors the user can act on get a specific message (offline,
/// no speech, recording too long, slow down). Everything else shows a
/// reassuring generic message and is reported as a non-fatal issue, so the
/// team gets an alert. Never show exception text to users.
class ErrorReporter {
  ErrorReporter._();

  static const generic =
      'Something went wrong on our end. Our team has been notified. Please try again shortly.';
  static const offline = "You're offline. Check your connection and try again.";

  static bool get _enabled => !kDebugMode;

  /// Call once after Firebase.initializeApp().
  static Future<void> init() async {
    await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(_enabled);
    if (!_enabled) return;

    FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterFatalError;
    PlatformDispatcher.instance.onError = (error, stack) {
      FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
      return true;
    };
    // debugPrint lines become breadcrumbs attached to the next report.
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == null || message.isEmpty) return;
      FirebaseCrashlytics.instance.log(message.length > 300 ? message.substring(0, 300) : message);
    };
    FirebaseAuth.instance.authStateChanges().listen((user) {
      FirebaseCrashlytics.instance.setUserIdentifier(user?.uid ?? '');
    });
  }

  /// The message to show for [error], reporting it once if it is our fault.
  static Future<String> capture(Object error, StackTrace? stack, {String? reason}) async {
    if (error is RecordingException && error.report) {
      await record(error, stack, reason: reason);
    }
    final known = _userFacing(error);
    if (known != null) return known;

    if (_looksLikeNetwork(error)) {
      if (await _isOffline()) return offline;
      await record(error, stack, reason: reason ?? 'Server unreachable while online');
      return generic;
    }

    await record(error, stack, reason: reason);
    return generic;
  }

  /// Messages for problems the user can do something about.
  static String? _userFacing(Object e) {
    if (e is RecordingException) return e.message;
    if (e is AuthException) return e.message;
    if (e is OfflineException) return e.message;
    if (e is TransferInterruptedException) return e.message;
    if (e is NoSpeechException) return "We couldn't hear any speech in this recording.";
    if (e is EmpyrealApiException) {
      switch (e.code) {
        case 'too_large':
          return 'This recording is too long to transcribe. Try one under about 25 minutes.';
        case 'backup_too_large':
          return 'This recording is too large to back up (the limit is 94 MB). You can still share or export it.';
        case 'rate_limited':
          return "You're going a bit fast. Please wait a minute and try again.";
      }
    }
    if (e is FirebaseException && e.code == 'unavailable') return offline;
    return null;
  }

  static bool _looksLikeNetwork(Object e) =>
      (e is EmpyrealApiException && e.isNetwork) ||
      e is SocketException ||
      e is TimeoutException ||
      (e is FirebaseException && e.code == 'network-request-failed');

  /// Records a non-fatal issue (printed instead in debug builds).
  static Future<void> record(Object error, StackTrace? stack, {String? reason}) async {
    if (_alreadyReported(error)) return;
    if (!_enabled) {
      debugPrint('⚠️ [would report] ${reason ?? ''} $error');
      return;
    }
    await FirebaseCrashlytics.instance.recordError(error, stack ?? StackTrace.current,
        reason: reason ?? 'User saw an error');
  }

  static final _reported = Expando<bool>('reported');

  static bool _alreadyReported(Object error) {
    if (error is String || error is num || error is bool) return false;
    if (_reported[error] == true) return true;
    _reported[error] = true;
    return false;
  }

  static Future<bool> _isOffline() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.every((r) => r == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }
}
