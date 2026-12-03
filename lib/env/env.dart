// lib/env/env.dart
import 'package:envied/envied.dart';

part 'env.g.dart';

// ⚠️ IMPORTANT: We use a fixed obfuscationSeed to ensure that the 
// generated encryption key remains stable across different builds 
// and environments. Without this, the key might change when 
// build_runner is executed, making existing data undecryptable.
@Envied(path: '.env', obfuscate: true, randomSeed: 42)
abstract class Env {
  @EnviedField(varName: 'ENCRYPTION_KEY')
  static final String encryptionKey = _Env.encryptionKey;

  /// Base URL of the shared empyreal-api Cloudflare Worker (no trailing /v1).
  @EnviedField(varName: 'EMPYREAL_API_URL')
  static final String empyrealApiUrl = _Env.empyrealApiUrl;
}