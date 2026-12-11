import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:waan_ofii_hub/core/config/env_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EnvConfig Tests', () {
    tearDown(EnvConfig.resetForTesting);

    test('has expected app name and version', () {
      expect(EnvConfig.appName, equals('WAAN-OFIIHUB'));
      expect(EnvConfig.appVersion, equals('1.0.0'));
    });

    test(
      'isConfigured returns false when environment variables are not supplied',
      () {
        // In default test runner without dart-define, should be false
        expect(EnvConfig.isConfigured, isFalse);
      },
    );

    test('parseDotEnv parses key-value pairs, comments, and quotes', () {
      const sample = '''
# Supabase config
SUPABASE_URL=https://example.supabase.co
SUPABASE_ANON_KEY="my-anon-key"
EMPTY_LINE=
''';
      final parsed = EnvConfig.parseDotEnv(sample);
      expect(parsed['SUPABASE_URL'], equals('https://example.supabase.co'));
      expect(parsed['SUPABASE_ANON_KEY'], equals('my-anon-key'));
      expect(parsed['EMPTY_LINE'], equals(''));
    });

    test(
      'loadDotEnvFallback loads credentials when assets/.env exists',
      () async {
        if (!File('assets/.env').existsSync()) return;
        await EnvConfig.loadDotEnvFallback();
        expect(EnvConfig.isConfigured, isTrue);
        expect(EnvConfig.supabaseUrl, startsWith('https://'));
        expect(EnvConfig.supabaseAnonKey, isNotEmpty);
      },
    );
  });
}
