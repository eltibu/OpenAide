// Runs against a real Open WebUI 0.14.3 or newer; see server_sync_test.dart.
// 0.14.3 caps a plain sign-in's session at 15 minutes: only the app's own
// native session (asked for right after signing in) lasts and renews.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/auth/token_keeper.dart';
import 'package:nexus_assistant/features/channels/channels_api.dart';

void main() {
  final url = Platform.environment['OWUI_URL'];
  final email = Platform.environment['OWUI_EMAIL'];
  final password = Platform.environment['OWUI_PASSWORD'];
  var skip = url == null ? 'Set OWUI_URL, OWUI_EMAIL, OWUI_PASSWORD' : null;

  setUpAll(() async {
    if (url == null) return;
    final config = await OpenWebUiClient(baseUrl: url).config();
    if (!serverAtLeast('${config['version']}', 0, 14, 3)) {
      skip = 'Open WebUI ${config['version']} is older than 0.14.3';
    }
  });

  Map? sessionById(List sessions, String id) {
    for (final s in sessions.whereType<Map>()) {
      if (s['id'] == id) return s;
    }
    return null;
  }

  test('the sign-in ends in 15 minutes, the app session lasts', () async {
    if (skip != null) return markTestSkipped(skip!);
    final client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    final signInSid = jwtClaims(client.token!)['sid'] as String;
    final creds = await client.startNativeSession('OpenAide 0.14.3 test');
    expect(creds, isNotNull);

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sessions = await client.send('GET', sessionsPath) as List;
    final signIn = sessionById(sessions, signInSid);
    final app = sessionById(sessions, creds!.sessionId!);
    expect(signIn, isNotNull);
    expect(app, isNotNull);
    expect((signIn!['expires_at'] as num) - now, lessThanOrEqualTo(16 * 60));
    expect(
      (app!['expires_at'] as num) - now,
      greaterThan(const Duration(days: 1).inSeconds),
    );

    // The app session renews; the sign-in is ended as the app does.
    final keeper = TokenKeeper(baseUrl: url, credentials: creds);
    client.keeper = keeper;
    await client.endNativeSession(signInSid);
    await keeper.fresh(force: true);
    expect((await client.me())['email'], email);
    await client.endNativeSession(keeper.credentials.sessionId);
    keeper.dispose();
  }, skip: skip);

  test('webhooks name who made them and when they were used', () async {
    if (skip != null) return markTestSkipped(skip!);
    final client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    final api = ChannelsApi(client);
    final me = await client.me();
    final channel = (await api.list()).firstWhere((c) => !c.isDm);
    final hook = await api.createWebhook(channel.id, 'CI 0.14.3');
    try {
      expect(hook.userId, me['id']);
      expect(hook.lastUsedLabel, 'Never used');
      // Made by an admin, so it still posts under 0.14.3's check.
      await OpenWebUiClient(baseUrl: url).send(
        'POST',
        '/api/v1/channels/webhooks/${hook.id}/${hook.token}',
        body: {'content': 'from a 0.14.3 webhook'},
      );
      final listed = (await api.webhooks(channel.id))
          .firstWhere((h) => h.id == hook.id);
      expect(listed.lastUsedLabel, startsWith('Last used '));
      final members = await api.members(channel.id);
      expect(listed.madeByLabel(members), 'Made by ${me['name']}');
    } finally {
      await api.deleteWebhook(channel.id, hook.id);
    }
  }, skip: skip);
}
