/// Keeps a native Open WebUI session signed in.
///
/// Open WebUI 0.14.2 gives sign-ins a short-lived access token (15 minutes
/// by default) and no longer accepts the old long-lived tokens. A native
/// app asks for its own session at `/api/v1/auths/sessions` and gets a
/// refresh token with it, which is swapped for a new pair before the access
/// token runs out. A refresh token is good for one use only: using an old
/// one again makes the server end the whole session, so every refresh goes
/// through here, one at a time, and a retry reuses the same request id
/// (which the server answers with the same new pair).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

/// Where native sessions live on the server.
const sessionsPath = '/api/v1/auths/sessions';

/// One native session's credentials, as `/api/v1/auths/sessions` returns
/// them, plus the id of a refresh that was sent but not yet answered.
class SessionCredentials {
  const SessionCredentials({
    required this.token,
    required this.refreshToken,
    required this.expiresAt,
    this.refreshExpiresAt,
    this.sessionId,
    this.pendingRequestId,
  });

  /// Null when [json] holds no refresh token (not a native session).
  static SessionCredentials? fromJson(Object? json) {
    if (json is! Map) return null;
    final token = json['token'];
    final refresh = json['refresh_token'];
    if (token is! String || token.isEmpty) return null;
    if (refresh is! String || refresh.isEmpty) return null;
    return SessionCredentials(
      token: token,
      refreshToken: refresh,
      expiresAt: (json['expires_at'] as num?)?.toInt() ?? 0,
      refreshExpiresAt: (json['refresh_expires_at'] as num?)?.toInt(),
      sessionId: json['session_id'] as String?,
      pendingRequestId: json['pending_request_id'] as String?,
    );
  }

  final String token;
  final String refreshToken;

  /// When [token] stops working, in seconds since 1970.
  final int expiresAt;

  /// When the session itself ends (a new sign-in is needed then).
  final int? refreshExpiresAt;
  final String? sessionId;

  /// A refresh that was sent but whose answer never arrived; the next try
  /// must use the same id or the server ends the session.
  final String? pendingRequestId;

  SessionCredentials withPending(String? id) => SessionCredentials(
    token: token,
    refreshToken: refreshToken,
    expiresAt: expiresAt,
    refreshExpiresAt: refreshExpiresAt,
    sessionId: sessionId,
    pendingRequestId: id,
  );

  Map<String, dynamic> toJson() => {
    'token': token,
    'refresh_token': refreshToken,
    'expires_at': expiresAt,
    'refresh_expires_at': ?refreshExpiresAt,
    'session_id': ?sessionId,
    'pending_request_id': ?pendingRequestId,
  };

  String encode() => jsonEncode(toJson());
  static SessionCredentials? decode(String? text) {
    if (text == null || text.isEmpty) return null;
    try {
      return fromJson(jsonDecode(text));
    } on FormatException {
      return null;
    }
  }
}

/// The refresh token was refused: the session ended (signed out elsewhere,
/// revoked, expired). A new sign-in is needed.
class SessionEnded implements Exception {
  const SessionEnded(this.message);
  final String message;
  @override
  String toString() => 'You were signed out of the server. Sign in again.';
}

/// Cookies Open WebUI sets for its own web page. Sent back by the app they
/// would make the server treat it as a browser (which gets no tokens and
/// can't refresh), so only other cookies, such as a login portal's, go
/// along.
const _webUiCookies = {
  'token',
  'refresh_token',
  'mfa_challenge',
  'device_cookie',
};

/// [cookie] without Open WebUI's own browser cookies; null when nothing
/// is left.
String? gateCookies(String? cookie) {
  if (cookie == null || cookie.trim().isEmpty) return null;
  final kept = [
    for (final part in cookie.split(';'))
      if (part.trim().isNotEmpty &&
          !_webUiCookies.contains(part.split('=').first.trim()))
        part.trim(),
  ];
  return kept.isEmpty ? null : kept.join('; ');
}

/// What's inside a JWT, without checking it (the server does that).
Map<String, dynamic> jwtClaims(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return const {};
  try {
    final decoded = utf8.decode(
      base64Url.decode(base64Url.normalize(parts[1])),
    );
    final j = jsonDecode(decoded);
    return j is Map ? j.cast<String, dynamic>() : const {};
  } catch (_) {
    return const {};
  }
}

/// Seconds since 1970.
int nowSeconds() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// A PKCE pair for the browser sign-in: [verifier] stays in the app,
/// [challenge] goes to the server.
class Pkce {
  Pkce._(this.verifier, this.challenge, this.state);

  factory Pkce.create([Random? random]) {
    final r = random ?? Random.secure();
    String token(int bytes) => base64Url
        .encode(List<int>.generate(bytes, (_) => r.nextInt(256)))
        .replaceAll('=', '');
    final verifier = token(48);
    return Pkce._(verifier, challengeOf(verifier), token(32));
  }

  static String challengeOf(String verifier) => base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');

  final String verifier;
  final String challenge;
  final String state;
}

/// Keeps one session's access token fresh.
class TokenKeeper {
  TokenKeeper({
    required this.baseUrl,
    required SessionCredentials credentials,
    String? cookie,
    http.Client? httpClient,
    this.onChange,
    this.onEnded,
    int Function()? clock,
  }) : _creds = credentials,
       cookie = gateCookies(cookie),
       _http = httpClient ?? http.Client(),
       _clock = clock ?? nowSeconds {
    _schedule();
  }

  final String baseUrl;
  final String? cookie;
  final http.Client _http;
  final int Function() _clock;

  /// Called with new credentials to save, before they are used (and with a
  /// pending request id before a refresh is sent).
  final Future<void> Function(SessionCredentials)? onChange;

  /// Called once when the server refused the refresh token.
  final void Function()? onEnded;

  SessionCredentials _creds;
  SessionCredentials get credentials => _creds;
  String get token => _creds.token;

  bool _ended = false;
  bool get ended => _ended;

  Future<String>? _refreshing;
  Timer? _timer;

  /// Renew this long before the access token runs out.
  static const margin = 60;

  bool get expiringSoon => _clock() >= _creds.expiresAt - margin;

  /// A working access token: the current one, or a new one when it's about
  /// to run out (or [force], after the server refused it).
  Future<String> fresh({bool force = false}) {
    if (_ended) return Future.error(const SessionEnded('ended'));
    if (!force && !expiringSoon && _creds.pendingRequestId == null) {
      return Future.value(token);
    }
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh() async {
    var requestId = _creds.pendingRequestId;
    if (requestId == null) {
      requestId = const Uuid().v4();
      _creds = _creds.withPending(requestId);
      await onChange?.call(_creds);
    }
    final http.Response res;
    try {
      res = await _http.post(
        Uri.parse('$baseUrl$sessionsPath/refresh'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Cookie': ?cookie,
        },
        body: jsonEncode({
          'refresh_token': _creds.refreshToken,
          'request_id': requestId,
        }),
      );
    } catch (_) {
      // Not answered: try again later with the same request id.
      _schedule(retryIn: 30);
      rethrow;
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      _end();
      throw SessionEnded(res.body);
    }
    if (res.statusCode != 200) {
      _schedule(retryIn: 30);
      throw http.ClientException(
        'Refreshing the sign-in failed (${res.statusCode})',
        res.request?.url,
      );
    }
    final next = SessionCredentials.fromJson(jsonDecode(res.body));
    if (next == null) {
      _schedule(retryIn: 30);
      throw http.ClientException('The server sent no new sign-in');
    }
    _creds = SessionCredentials(
      token: next.token,
      refreshToken: next.refreshToken,
      expiresAt: next.expiresAt,
      refreshExpiresAt: next.refreshExpiresAt ?? _creds.refreshExpiresAt,
      sessionId: next.sessionId ?? _creds.sessionId,
    );
    await onChange?.call(_creds);
    _schedule();
    return _creds.token;
  }

  void _end() {
    if (_ended) return;
    _ended = true;
    _timer?.cancel();
    onEnded?.call();
  }

  /// Renews in the background shortly before the token runs out, so code
  /// that reads [token] directly (live connection, images) has one that
  /// works.
  void _schedule({int? retryIn}) {
    _timer?.cancel();
    if (_ended) return;
    final wait = retryIn ?? max(5, _creds.expiresAt - margin - _clock());
    _timer = Timer(Duration(seconds: wait), () {
      fresh().ignore();
    });
  }

  /// Signs this session out on the server (best effort) and stops.
  Future<void> revoke({required Map<String, String> headers}) async {
    final id = _creds.sessionId;
    _timer?.cancel();
    _ended = true;
    if (id == null) return;
    try {
      await _http.delete(
        Uri.parse('$baseUrl$sessionsPath/${Uri.encodeComponent(id)}'),
        headers: headers,
      );
    } catch (_) {}
  }

  void dispose() => _timer?.cancel();
}
