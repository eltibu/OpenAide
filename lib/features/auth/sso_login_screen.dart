import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/api/openwebui_client.dart';
import '../../core/api/server_version.dart';
import '../../core/auth/session.dart' show appSessionName;
import '../../core/auth/token_keeper.dart';
import '../../core/i18n/app_strings.dart';

/// What an in-app browser sign-in produced.
class SsoResult {
  const SsoResult({required this.token, this.cookie, this.session});

  /// Open WebUI's JWT, taken from the web app's localStorage (or the
  /// [session]'s access token).
  final String token;

  /// Open WebUI 0.14.2: the app's own session from an approved login
  /// request, renewed with its refresh token.
  final SessionCredentials? session;

  /// Every cookie the browser holds for the server, so requests also pass
  /// a login gate in front of Open WebUI (portal, Cloudflare Access...).
  final String? cookie;
}

const _cookies = MethodChannel('nexus/cookies');

/// Opens the server in a WebView so the user signs in exactly as in a
/// browser: through any proxy login page, then Open WebUI's own SSO or
/// password form. Pops with an [SsoResult] once Open WebUI holds a token.
///
/// Open WebUI 0.14.2 keeps the web page's sign-in in cookies the app can't
/// read, so there the app asks for a login request once the page is
/// reachable, the person signs in and approves "OpenAide" on the server's
/// own page, and the server hands a one-time code to [loopbackCallback],
/// which never leaves the app: the web view stops there.
class SsoLoginScreen extends StatefulWidget {
  const SsoLoginScreen({super.key, required this.baseUrl});
  final String baseUrl;

  @override
  State<SsoLoginScreen> createState() => _SsoLoginScreenState();
}

/// Where Open WebUI 0.14.2 sends the code of an approved sign-in: it only
/// accepts this phone's own address; the web view catches it before any
/// request goes out.
const loopbackCallback = 'http://127.0.0.1:47613/openaide/callback';

/// The code and state in a [loopbackCallback] address, or null for any
/// other address.
({String code, String state})? loopbackCode(String url) {
  if (!url.startsWith(loopbackCallback)) return null;
  final q = Uri.parse(url).queryParameters;
  final code = q['code'];
  final state = q['state'];
  if (code == null || state == null) return null;
  return (code: code, state: state);
}

class _SsoLoginScreenState extends State<SsoLoginScreen> {
  late final WebViewController _web;
  bool _loading = true;
  bool _done = false;

  /// The login request, once one was made (Open WebUI 0.14.2).
  bool _asking = false;
  String? _requestId;
  Pkce? _pkce;
  String? _cookie;
  String? _error;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => setState(() => _loading = true),
          onPageFinished: (_) {
            setState(() => _loading = false);
            _checkSignedIn();
          },
          onUrlChange: (_) => _checkSignedIn(),
          onNavigationRequest: (request) {
            final answer = loopbackCode(request.url);
            if (answer == null) return NavigationDecision.navigate;
            _finish(answer.code, answer.state);
            return NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(Uri.parse('${widget.baseUrl}/auth'));
  }

  Future<String?> _readCookies() async {
    try {
      return await _cookies.invokeMethod<String>('get', {
        'url': widget.baseUrl,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      // No cookie reader on this platform: the token alone signs in.
      return null;
    }
  }

  /// Once Open WebUI itself answers (past any login gate), asks a 0.14.2
  /// server for a login request and opens its approval page.
  Future<bool> _askForLogin() async {
    if (_requestId != null) return true;
    if (_asking) return false;
    _asking = true;
    try {
      final cookie = await _readCookies();
      final client = OpenWebUiClient(baseUrl: widget.baseUrl, cookie: cookie);
      final config = await client.config();
      if (!isOwui0142(config)) return false;
      final pkce = Pkce.create();
      final id = await client.requestBrowserSignIn(
        name: appSessionName,
        redirectUri: loopbackCallback,
        pkce: pkce,
      );
      if (id == null) return false;
      _pkce = pkce;
      _cookie = cookie;
      _requestId = id;
      await _web.loadRequest(
        Uri.parse('${widget.baseUrl}/auth/sessions/${Uri.encodeComponent(id)}'),
      );
      return true;
    } catch (_) {
      // Still at a login gate, or an older server: keep watching.
      return false;
    } finally {
      _asking = false;
    }
  }

  Future<void> _finish(String code, String state) async {
    final id = _requestId;
    final pkce = _pkce;
    if (_done || id == null || pkce == null || state != pkce.state) return;
    _done = true;
    try {
      final cookie = _cookie ?? await _readCookies();
      final session =
          await OpenWebUiClient(
            baseUrl: widget.baseUrl,
            cookie: cookie,
          ).exchangeBrowserSignIn(
            sessionId: id,
            code: code,
            pkce: pkce,
            redirectUri: loopbackCallback,
          );
      if (mounted) {
        Navigator.pop(
          context,
          SsoResult(token: session.token, cookie: cookie, session: session),
        );
      }
    } catch (e) {
      _done = false;
      _requestId = null;
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _checkSignedIn() async {
    if (_done) return;
    if (_requestId != null) return;
    if (await _askForLogin()) return;
    final raw = await _web.runJavaScriptReturningResult(
      "localStorage.getItem('token') || ''",
    );
    final token = '$raw'.replaceAll('"', '');
    if (token.isEmpty || token == 'null' || _done) return;
    _done = true;
    final cookie = await _readCookies();
    if (mounted) {
      Navigator.pop(context, SsoResult(token: token, cookie: cookie));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const T('Sign in'),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              actions: [
                TextButton(
                  onPressed: () {
                    setState(() => _error = null);
                    _web.loadRequest(Uri.parse('${widget.baseUrl}/auth'));
                  },
                  child: const T('Try again'),
                ),
              ],
            ),
          Expanded(child: WebViewWidget(controller: _web)),
        ],
      ),
    );
  }
}

/// Clears the in-app browser's cookies on sign-out.
Future<void> clearBrowserCookies() async {
  try {
    await _cookies.invokeMethod('clear');
  } on PlatformException {
    // Nothing to clear on platforms without the channel.
  } on MissingPluginException {
    // Same, e.g. in tests.
  }
}
