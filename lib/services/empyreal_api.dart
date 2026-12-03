// lib/services/empyreal_api.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../env/env.dart';

/// Any failed call to the empyreal-api Worker.
class EmpyrealApiException implements Exception {
  EmpyrealApiException(this.code, this.message, {this.statusCode});

  /// Worker error code (e.g. `rate_limited`, `too_large`), `network` when
  /// no reply arrived, or `http_<status>` for a reply that isn't ours.
  final String code;
  final String message;
  final int? statusCode;

  bool get isNetwork => code == 'network';

  @override
  String toString() => 'EmpyrealApiException($code, $statusCode): $message';
}

/// Client for the shared Cloudflare Worker (empyreal-api): OpenAI
/// transcription and R2 storage for encrypted recordings. Every call carries
/// the signed-in user's Firebase ID token; no AI key ships in the app.
class EmpyrealApi {
  EmpyrealApi._();
  static final EmpyrealApi instance = EmpyrealApi._();

  static const _app = 'vocal_memo';
  String get _base => '${Env.empyrealApiUrl.replaceAll(RegExp(r'/+$'), '')}/v1/$_app';

  Future<String> _token() async {
    final token = await FirebaseAuth.instance.currentUser?.getIdToken();
    if (token == null) throw EmpyrealApiException('unauthenticated', 'Not signed in');
    return token;
  }

  /// Turns a non-2xx response into an [EmpyrealApiException].
  Never _fail(int status, String body) {
    try {
      final data = jsonDecode(body) as Map<String, dynamic>;
      throw EmpyrealApiException('${data['error'] ?? 'error'}', '${data['message'] ?? ''}',
          statusCode: status);
    } on FormatException {
      debugPrint('[EmpyrealApi] HTTP $status: ${body.length > 300 ? body.substring(0, 300) : body}');
      throw EmpyrealApiException('http_$status', 'Unexpected server reply', statusCode: status);
    }
  }

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on EmpyrealApiException {
      rethrow;
    } on SocketException catch (e) {
      throw EmpyrealApiException('network', e.message);
    } on http.ClientException catch (e) {
      throw EmpyrealApiException('network', e.message);
    } on TimeoutException {
      throw EmpyrealApiException('network', 'Timed out');
    }
  }

  // ── Transcription ─────────────────────────────────────────────────────────

  /// Transcribes an audio file (m4a, mp3, wav, ...; under 25 MB) with OpenAI.
  Future<String> transcribe(File file, {required String mimeType}) => _guard(() async {
        final bytes = await file.readAsBytes();
        final name = file.uri.pathSegments.last;
        final res = await http
            .post(
              Uri.parse('$_base/ai/transcribe').replace(queryParameters: {'filename': name}),
              headers: {'Authorization': 'Bearer ${await _token()}', 'Content-Type': mimeType},
              body: bytes,
            )
            .timeout(const Duration(minutes: 5)); // up to 25 MB on a slow connection
        if (res.statusCode != 200) _fail(res.statusCode, res.body);
        return ((jsonDecode(res.body) as Map<String, dynamic>)['text'] as String? ?? '').trim();
      });

  // ── Storage ───────────────────────────────────────────────────────────────

  /// Uploads [bytes] to [path] in 64 KB chunks, reporting progress, and
  /// returns a long-lived download URL (like Firebase getDownloadURL()).
  Future<String> upload(
    String path,
    Uint8List bytes, {
    void Function(double progress)? onProgress,
  }) =>
      _guard(() async {
        final request = http.StreamedRequest(
          'PUT',
          Uri.parse('$_base/storage').replace(queryParameters: {'path': path}),
        )
          ..headers['Authorization'] = 'Bearer ${await _token()}'
          ..headers['Content-Type'] = 'application/octet-stream'
          ..contentLength = bytes.length;

        final responseFuture = request.send().timeout(const Duration(minutes: 10));
        responseFuture.ignore(); // may fail while we're still sending; awaited below
        const chunk = 64 * 1024;
        for (var sent = 0; sent < bytes.length; sent += chunk) {
          final end = (sent + chunk < bytes.length) ? sent + chunk : bytes.length;
          request.sink.add(bytes.sublist(sent, end));
          onProgress?.call(end / bytes.length);
          await Future<void>.delayed(Duration.zero); // let the socket drain
        }
        await request.sink.close();

        final res = await http.Response.fromStream(await responseFuture);
        if (res.statusCode != 200) _fail(res.statusCode, res.body);
        return (jsonDecode(res.body) as Map<String, dynamic>)['url'] as String;
      });

  /// Downloads a file this API returned a URL for (the URL carries its own token).
  Future<Uint8List> download(String url) => _guard(() async {
        final res = await http.get(Uri.parse(url)).timeout(const Duration(minutes: 10));
        if (res.statusCode != 200) _fail(res.statusCode, res.body);
        return res.bodyBytes;
      });

  Future<void> deleteFile(String path) => _guard(() async {
        final res = await http.delete(
          Uri.parse('$_base/storage').replace(queryParameters: {'path': path}),
          headers: {'Authorization': 'Bearer ${await _token()}'},
        ).timeout(const Duration(seconds: 30));
        if (res.statusCode != 204 && res.statusCode != 200) _fail(res.statusCode, res.body);
      });

  /// True for download URLs served by this API (legacy Firebase Storage
  /// backups are not reachable any more).
  static bool isOurUrl(String url) => url.contains('/v1/$_app/files/');
}
