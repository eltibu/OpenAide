// What OpenAide does with Open WebUI 0.14.3, without a server.
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_assistant/features/channels/channels_api.dart';

void main() {
  test('a webhook names who made it', () {
    final hook = ChannelWebhook.fromJson({
      'id': 'w1',
      'name': 'CI',
      'token': 't',
      'user_id': 'u1',
      'created_at': 1797650744000000000,
    });
    expect(hook.userId, 'u1');
    const members = [
      ChannelMember(id: 'u2', name: 'Sam'),
      ChannelMember(id: 'u1', name: 'Dana'),
    ];
    expect(hook.madeByLabel(members), 'Made by Dana');
    expect(hook.madeByLabel(const []), isNull);
    expect(hook.lastUsedLabel, 'Never used');
  });

  test('last use is shown, and old answers without a creator still load', () {
    final hook = ChannelWebhook.fromJson({
      'id': 'w1',
      'name': 'CI',
      'token': 't',
      'last_used_at': 1797650744000000000,
    });
    expect(hook.userId, isNull);
    expect(
      hook.madeByLabel(const [ChannelMember(id: 'u1', name: 'D')]),
      isNull,
    );
    expect(hook.lastUsedLabel, startsWith('Last used '));
    expect(
      ChannelWebhook.fromJson({'id': 'w', 'name': 'n', 'token': 't'})
          .lastUsedLabel,
      isNull,
    );
  });
}
