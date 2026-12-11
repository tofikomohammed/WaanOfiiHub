import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;

/// Application environment configuration loaded via --dart-define-from-file=.env
/// (or env.json), with optional runtime fallback from assets/.env.
class EnvConfig {
  EnvConfig._();

  static const String appName = 'WAAN-OFIIHUB';
  static const String appVersion = '1.0.0';

  static const String _envSupabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _envSupabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
  );

  static String? _runtimeSupabaseUrl;
  static String? _runtimeSupabaseAnonKey;

  /// Supabase project URL from compile-time define or loaded .env asset.
  static String get supabaseUrl => _envSupabaseUrl.trim().isNotEmpty
      ? _envSupabaseUrl.trim()
      : (_runtimeSupabaseUrl ?? '');

  /// Supabase anonymous key from compile-time define or loaded .env asset.
  static String get supabaseAnonKey => _envSupabaseAnonKey.trim().isNotEmpty
      ? _envSupabaseAnonKey.trim()
      : (_runtimeSupabaseAnonKey ?? '');

  /// Indicates if both Supabase URL and anon key are properly configured.
  static bool get isConfigured {
    final url = supabaseUrl;
    final key = supabaseAnonKey;
    final validUrl =
        url.isNotEmpty &&
        (url.startsWith('https://') || url.startsWith('http://'));
    final validKey = key.isNotEmpty;
    return validUrl && validKey;
  }

  /// Parses KEY=VALUE entries from `.env` file content.
  static Map<String, String> parseDotEnv(String content) {
    final result = <String, String>{};
    for (final rawLine in content.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final eqIndex = line.indexOf('=');
      if (eqIndex <= 0) continue;
      final key = line.substring(0, eqIndex).trim();
      var value = line.substring(eqIndex + 1).trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      result[key] = value;
    }
    return result;
  }

  /// Loads Supabase credentials from `assets/.env` if compile-time defines
  /// were not supplied (e.g., when running `flutter run` without flags).
  static Future<void> loadDotEnvFallback() async {
    if (isConfigured) return;
    try {
      final content = await rootBundle.loadString('assets/.env');
      final parsed = parseDotEnv(content);
      final url = parsed['SUPABASE_URL']?.trim();
      final key = parsed['SUPABASE_ANON_KEY']?.trim();
      if (url != null && url.isNotEmpty) {
        _runtimeSupabaseUrl = url;
      }
      if (key != null && key.isNotEmpty) {
        _runtimeSupabaseAnonKey = key;
      }
    } catch (_) {
      // No bundled assets/.env found; remain unconfigured cleanly.
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _runtimeSupabaseUrl = null;
    _runtimeSupabaseAnonKey = null;
  }
}
