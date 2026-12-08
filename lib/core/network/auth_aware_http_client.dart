import 'package:http/http.dart' as http;

import '../constants/api_constants.dart';
import 'auth_session.dart';

/// Global HTTP client installed via `http.runWithClient` in `main()`.
///
/// Every `http.get/post/...` and `MultipartRequest.send()` in the app flows
/// through this client, so an expired/revoked token (HTTP 401 from our own
/// backend on an authenticated, non-auth endpoint) always ends the session
/// and returns the driver to Login, no matter which screen made the call.
class AuthAwareHttpClient extends http.BaseClient {
  AuthAwareHttpClient(this._inner, {String Function()? baseUrlProvider})
    : _baseUrlProvider = baseUrlProvider ?? (() => ApiConstants.baseUrl);

  final http.Client _inner;
  final String Function() _baseUrlProvider;

  /// Endpoints where 401 means "wrong credentials", not "session expired".
  static const _authPathMarkers = ['/auth/'];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request);
    if (response.statusCode == 401 && shouldExpireSession(request)) {
      AuthSession.handleUnauthorized();
    }
    return response;
  }

  /// Whether a 401 for [request] should end the current session.
  bool shouldExpireSession(http.BaseRequest request) {
    final authHeader =
        request.headers['Authorization'] ?? request.headers['authorization'];
    if (authHeader == null || !authHeader.startsWith('Bearer ')) return false;

    final url = request.url.toString();
    final baseUrl = _baseUrlProvider();
    if (baseUrl.isEmpty || !url.startsWith(baseUrl)) return false;

    final path = url.substring(baseUrl.length);
    for (final marker in _authPathMarkers) {
      if (path.startsWith(marker)) return false;
    }
    return true;
  }

  @override
  void close() => _inner.close();
}

