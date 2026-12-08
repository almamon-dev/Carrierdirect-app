import 'package:driver_app/core/constants/app_constants.dart';
import 'package:driver_app/core/network/auth_aware_http_client.dart';
import 'package:driver_app/core/network/auth_session.dart';
import 'package:driver_app/core/storage/local_storage.dart';
import 'package:driver_app/core/storage/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ThrowingSecureStorage implements ISecureStorage {
  @override
  Future<void> delete(String key) async => throw Exception('unavailable');
  @override
  Future<void> deleteAll() async => throw Exception('unavailable');
  @override
  Future<String?> read(String key) async => throw Exception('unavailable');
  @override
  Future<void> write(String key, String value) async =>
      throw Exception('unavailable');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await LocalStorage().clear();
  });

  group('AuthSession token storage', () {
    test('stores token only in secure storage when available', () async {
      await AuthSession.saveToken('secure-token');
      expect(
        await SecureStorage().read(AppConstants.keyAuthToken),
        'secure-token',
      );
      expect(await LocalStorage().getString(AppConstants.keyAuthToken), isNull);
    });

    test('falls back to local storage when secure storage fails', () async {
      await AuthSession.saveToken(
        'fallback-token',
        secureStorage: _ThrowingSecureStorage(),
      );
      expect(
        await LocalStorage().getString(AppConstants.keyAuthToken),
        'fallback-token',
      );
    });

    test('migrates legacy plaintext token into secure storage', () async {
      await LocalStorage().setString(AppConstants.keyAuthToken, 'legacy');
      await AuthSession.migrateLegacyToken();
      expect(await SecureStorage().read(AppConstants.keyAuthToken), 'legacy');
      expect(await LocalStorage().getString(AppConstants.keyAuthToken), isNull);
    });
  });

  group('AuthAwareHttpClient', () {
    const base = 'https://api.example.com/api/v1';
    final client = AuthAwareHttpClient(
      MockClient((_) async => http.Response('', 200)),
      baseUrlProvider: () => base,
    );

    http.Request req(String url, {String? auth}) {
      final r = http.Request('GET', Uri.parse(url));
      if (auth != null) r.headers['Authorization'] = auth;
      return r;
    }

    test('expires session for authenticated backend calls', () {
      expect(
        client.shouldExpireSession(
          req('$base/driver/shipments', auth: 'Bearer t'),
        ),
        isTrue,
      );
    });

    test('ignores auth endpoints, unauthenticated calls and other hosts', () {
      expect(
        client.shouldExpireSession(req('$base/auth/login', auth: 'Bearer t')),
        isFalse,
      );
      expect(client.shouldExpireSession(req('$base/driver/profile')), isFalse);
      expect(
        client.shouldExpireSession(
          req('https://maps.googleapis.com/x', auth: 'Bearer t'),
        ),
        isFalse,
      );
    });
  });
}
