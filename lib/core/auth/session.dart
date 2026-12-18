import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/sso_login_screen.dart' show clearBrowserCookies;
import '../../features/chat/reply_notify.dart'
    show handBackgroundSession, setBackgroundChecks;
import '../api/chat_socket.dart';
import '../api/openwebui_client.dart';
import '../platform_caps.dart';
import '../secure_storage.dart';
import 'token_keeper.dart';

/// Server URL plus token (JWT from sign-in, or an `sk-` API key), and the
/// browser cookies from an SSO sign-in when a login gate sits in front.
class Session {
  const Session({
    required this.serverUrl,
    required this._token,
    this.cookie,
    this.user,
    this.keeper,
  });
  final String serverUrl;
  final String _token;
  final String? cookie;
  final Map<String, dynamic>? user;

  /// Renews the short-lived token of an Open WebUI 0.14.2 session.
  final TokenKeeper? keeper;

  /// The current access token (or API key).
  String get token => keeper?.token ?? _token;

  String get userName => user?['name'] as String? ?? '';

  OpenWebUiClient client() => OpenWebUiClient(
    baseUrl: serverUrl,
    token: _token,
    cookie: cookie,
    keeper: keeper,
  );

  Session withUser(Map<String, dynamic>? user) => Session(
    serverUrl: serverUrl,
    token: _token,
    cookie: cookie,
    user: user,
    keeper: keeper,
  );
}

const _storage = appSecureStorage;
const _kUrl = 'server_url';
const _kToken = 'token';
const _kCookie = 'cookie';

/// The app's own native session (JSON of [SessionCredentials]).
const _kSession = 'native_session';

/// The id of the closed-app checks' session, to end it on signing out.
const _kBackgroundSession = 'background_session_id';

/// How the app's sessions are named in the person's list of sign-ins.
const appSessionName = 'OpenAide';
const backgroundSessionName = 'OpenAide notifications';

/// True once this phone has signed in to a server before (the address is
/// kept after signing out).
Future<bool> hasSavedServer() async {
  try {
    return (await _storage.read(key: _kUrl))?.isNotEmpty == true;
  } catch (_) {
    return false;
  }
}

class SessionNotifier extends AsyncNotifier<Session?> {
  /// False only while the saved session is first being restored.
  bool booted = false;

  @override
  Future<Session?> build() async {
    try {
      return await _restore();
    } finally {
      booted = true;
    }
  }

  Future<Session?> _restore() async {
    final url = await _storage.read(key: _kUrl);
    final token = await _storage.read(key: _kToken);
    if (url == null || token == null) return null;
    final cookie = await _storage.read(key: _kCookie);
    final creds = SessionCredentials.decode(
      await _storage.read(key: _kSession),
    );
    final saved = Session(
      serverUrl: url,
      token: token,
      cookie: cookie,
      keeper: creds == null ? null : _keeper(url, creds, cookie),
    );
    try {
      return saved.withUser(await saved.client().me());
    } on ApiException catch (e) {
      // Token rejected, or a login gate's session expired (it redirects).
      if (e.statusCode == 401 || e.statusCode == 403 || e.redirectTo != null) {
        saved.keeper?.dispose();
        await _forget();
        return null;
      }
      // Server error: keep the session so the UI can still load.
      return saved;
    } catch (_) {
      // Server unreachable: same.
      return saved;
    }
  }

  /// A keeper that saves every renewal and signs out when the server ends
  /// the session.
  TokenKeeper _keeper(String url, SessionCredentials creds, String? cookie) =>
      TokenKeeper(
        baseUrl: url,
        credentials: creds,
        cookie: cookie,
        onChange: (c) async {
          await _storage.write(key: _kSession, value: c.encode());
          await _storage.write(key: _kToken, value: c.token);
        },
        onEnded: () async {
          await _forget();
          if (state.value?.serverUrl == url) state = const AsyncData(null);
        },
      );

  Future<void> _forget() async {
    await _storage.delete(key: _kToken);
    await _storage.delete(key: _kSession);
  }

  Future<void> signInWithPassword(String url, String email, String password) =>
      _signIn(url, (c) => c.signIn(email, password));

  /// Sign-in with a directory (LDAP) account.
  Future<void> signInWithLdap(String url, String user, String password) =>
      _signIn(
        url,
        (c) async => c.authStep('/api/v1/auths/ldap', {
          'user': user,
          'password': password,
        }),
      );

  /// A new account (when the server allows sign-ups).
  Future<void> signUp(String url, String name, String email, String password) =>
      _signIn(
        url,
        (c) async => c.authStep('/api/v1/auths/signup', {
          'name': name,
          'email': email,
          'password': password,
        }),
      );

  /// Sends a two-step code (or a reset token) for [step]. Signs in when
  /// that's the last step; otherwise the state holds the next [SignInStep].
  Future<void> answerStep(
    SignInStep step,
    String code, {
    bool recovery = false,
  }) async {
    final path = switch (step.next) {
      'enroll' => '/api/v1/auths/mfa/enroll/confirm',
      'recover' => '/api/v1/auths/mfa/recover',
      _ => '/api/v1/auths/mfa/verify',
    };
    state = await AsyncValue.guard(() async {
      final client = step.client;
      final Map<String, dynamic> res;
      try {
        res = await client.authStep(path, {
          'challenge_token': step.challenge,
          if (step.next == 'recover')
            'reset_token': code
          else ...{
            'code': code,
            'recovery': recovery,
          },
        });
      } on SignInStep catch (next) {
        // A reset token leads to setting up a new authenticator.
        throw SignInStep(
          client,
          {...step.reply, ...next.reply}..remove('error'),
        );
      } catch (e) {
        // A wrong code: same step again, saying why.
        throw SignInStep(client, {...step.reply, 'error': '$e'});
      }
      // A new authenticator comes with recovery codes, shown once.
      if ((res['recovery_codes'] as List?)?.isNotEmpty == true) {
        throw SignInStep(client, {...res, 'next_step': 'codes'});
      }
      return _save(client, await client.me());
    });
  }

  /// After the recovery codes were seen: signed in.
  Future<void> finishStep(SignInStep step) async {
    state = await AsyncValue.guard(
      () async => _save(step.client, await step.client.me()),
    );
  }

  /// Looks again at a pending account, after an admin may have approved it.
  Future<void> recheck() async {
    final s = state.value;
    if (s == null) return;
    state = await AsyncValue.guard(
      () async => s.withUser(await s.client().me()),
    );
  }

  /// Back to the sign-in form, dropping a half-done two-step sign-in.
  void restart() => state = const AsyncData(null);

  Future<void> signInWithApiKey(String url, String apiKey) =>
      _signIn(url, (c) async => c.token = apiKey.trim());

  /// Finishes an in-app browser (SSO) sign-in. [baseUrl] is used as given:
  /// discovery can't see past a login gate before the user has signed in.
  Future<void> signInWithBrowser(
    String baseUrl,
    String token,
    String? cookie, {
    SessionCredentials? session,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final client = OpenWebUiClient(
        baseUrl: baseUrl,
        token: session?.token ?? token,
        cookie: cookie,
      );
      return _save(client, await client.me(), session: session);
    });
  }

  Future<void> _signIn(
    String url,
    Future<void> Function(OpenWebUiClient) auth,
  ) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final client = OpenWebUiClient(
        baseUrl: await OpenWebUiClient.discover(url),
      );
      await auth(client);
      return _save(client, await client.me());
    });
  }

  Future<Session> _save(
    OpenWebUiClient client,
    Map<String, dynamic> user, {
    SessionCredentials? session,
  }) async {
    state.value?.keeper?.dispose();
    var creds = session;
    // Open WebUI 0.14.2 sign-ins last 15 minutes: ask for a native session
    // that can be renewed, while the sign-in is still fresh.
    if (creds == null && client.needsNativeSession) {
      creds = await client.startNativeSession(appSessionName);
    }
    if (creds != null) {
      final signInSid = jwtClaims(client.token ?? '')['sid'] as String?;
      // The closed-app checks get their own (Android only).
      if (PlatformCaps.android) {
        final bg = await client.startNativeSession(backgroundSessionName);
        if (bg != null) {
          await handBackgroundSession(client.baseUrl, bg.encode());
          await _storage.write(key: _kBackgroundSession, value: bg.sessionId);
        }
      }
      client.keeper = _keeper(client.baseUrl, creds, client.cookie);
      // The short sign-in itself is no longer needed.
      if (signInSid != null && signInSid != creds.sessionId) {
        await client.endNativeSession(signInSid);
      }
      await _storage.write(key: _kSession, value: creds.encode());
    } else {
      await _storage.delete(key: _kSession);
    }
    await _storage.write(key: _kUrl, value: client.baseUrl);
    await _storage.write(key: _kToken, value: client.token);
    if (client.cookie == null) {
      await _storage.delete(key: _kCookie);
    } else {
      await _storage.write(key: _kCookie, value: client.cookie);
    }
    return Session(
      serverUrl: client.baseUrl,
      token: client.token!,
      cookie: client.cookie,
      user: user,
      keeper: client.keeper,
    );
  }

  Future<void> signOut() async {
    final s = state.value;
    // End the app's sessions on the server too (Open WebUI 0.14.2).
    if (s?.keeper != null) {
      final client = s!.client();
      await client.endNativeSession(
        await _storage.read(key: _kBackgroundSession),
      );
      await client.endNativeSession(s.keeper!.credentials.sessionId);
      s.keeper!.dispose();
    }
    await clearBrowserCookies();
    // No more closed-app checks with the old sign-in.
    await setBackgroundChecks(false);
    await handBackgroundSession(null, null);
    await _storage.delete(key: _kBackgroundSession);
    await _forget();
    await _storage.delete(key: _kCookie);
    // Your saved copies go with you.
    await OpenWebUiClient.offline?.clear();
    state = const AsyncData(null);
  }
}

final sessionProvider = AsyncNotifierProvider<SessionNotifier, Session?>(
  SessionNotifier.new,
);

/// API client for the current session. Throws if signed out.
final clientProvider = Provider<OpenWebUiClient>((ref) {
  final session = ref.watch(sessionProvider).value;
  if (session == null) throw StateError('Not signed in');
  return session.client();
});

/// One live connection per signed-in session, for streaming replies.
final chatSocketProvider = Provider<ChatSocket>((ref) {
  final session = ref.watch(sessionProvider).value;
  if (session == null) throw StateError('Not signed in');
  final socket = ChatSocket(
    baseUrl: session.serverUrl,
    token: session.token,
    tokenOf: session.keeper == null ? null : () => session.token,
    cookie: gateCookies(session.cookie),
  );
  ref.onDispose(socket.dispose);
  return socket;
});
