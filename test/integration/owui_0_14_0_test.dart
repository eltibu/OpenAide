// Runs against a real Open WebUI 0.14.0 or newer; see server_sync_test.dart.
// What OpenAide does with 0.14.0: System Model and run addresses (old ones
// moved), automations kept as triggers and an action with an expiry,
// folder tasks, activity, teams, calendar import and publishing, API key
// hints and chat to-dos.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/models/chat.dart';
import 'package:nexus_assistant/features/activity/activity_screen.dart';
import 'package:nexus_assistant/features/automations/automations_api.dart';
import 'package:nexus_assistant/features/calendar/calendar_api.dart';
import 'package:nexus_assistant/features/calendar/calendar_screen.dart'
    show calendarColors;
import 'package:nexus_assistant/features/settings/account_extras.dart';
import 'package:nexus_assistant/features/settings/settings_api.dart';
import 'package:nexus_assistant/features/tasks/tasks_api.dart';
import 'package:nexus_assistant/features/teams/teams_screen.dart';

void main() {
  final url = Platform.environment['OWUI_URL'];
  final email = Platform.environment['OWUI_EMAIL'];
  final password = Platform.environment['OWUI_PASSWORD'];
  var skip = url == null ? 'Set OWUI_URL, OWUI_EMAIL, OWUI_PASSWORD' : null;
  late OpenWebUiClient client;
  late Map<String, dynamic> features;

  setUpAll(() async {
    if (url == null) return;
    final c = OpenWebUiClient(baseUrl: url);
    final version =
        '${((await c.send('GET', '/api/version')) as Map)['version']}';
    if (!serverAtLeast(version, 0, 14, 0)) {
      skip = 'Open WebUI $version is older than 0.14.0';
    }
  });

  setUp(() async {
    if (skip != null) return;
    client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    features =
        ((await client.config())['features'] as Map?)
            ?.cast<String, dynamic>() ??
        {};
  });

  Future<String> newFolder(String name) async {
    final folder = await client.send(
      'POST',
      '/api/v1/folders/',
      body: {'name': '$name ${DateTime.now().microsecondsSinceEpoch}'},
    ) as Map;
    final id = '${folder['id']}';
    addTearDown(
      () => client.send(
        'DELETE',
        '/api/v1/folders/$id',
        query: {'delete_contents': 'true'},
      ),
    );
    return id;
  }

  test('the version is known and old addresses are moved', () async {
    if (skip != null) return markTestSkipped(skip!);
    expect(client.owui0140, isTrue);
    // The admin's Interface and tasks settings, asked for at 0.13's address.
    final config = await client.send('GET', '/api/v1/tasks/config') as Map;
    expect(config.containsKey('ENABLE_TITLE_GENERATION'), isTrue);
    // 0.14.0 lets each job have its own model.
    expect(config.containsKey('TITLE_GENERATION_MODEL'), isTrue);
    // Stopping a run that isn't there: the server knows the address
    // (the old one is gone: 405) and says so.
    await client.stopTask('no-such-run');
    // Admins can list the runs.
    final runs = await client.send('GET', '/api/tasks') as Map;
    expect(runs['runs'], isA<List>());
  });

  test('a client that has not read the config finds the new address', () async {
    if (skip != null) return markTestSkipped(skip!);
    final fresh = OpenWebUiClient(baseUrl: url!, token: client.token);
    expect(fresh.owui0140, isNull);
    final config = await fresh.send('GET', '/api/v1/tasks/config') as Map;
    expect(config.containsKey('ENABLE_TITLE_GENERATION'), isTrue);
    expect(fresh.owui0140, isTrue);
  });

  test('automations save as triggers and an action, with an expiry', () async {
    if (skip != null) return markTestSkipped(skip!);
    final api = AutomationsApi(client);
    final stop = DateTime.now().add(const Duration(days: 10));
    final a = await api.save(null, {
      'name': 'Daily ${DateTime.now().millisecondsSinceEpoch}',
      'data': {
        'prompt': 'Say hi',
        'model_id': 'fake',
        'rrule': 'RRULE:FREQ=DAILY;BYHOUR=9;BYMINUTE=0',
        'target': {'type': 'chat'},
        'webhook': {'allow_get': false},
      },
      'is_active': true,
      'expires_at': stop.microsecondsSinceEpoch * 1000,
    });
    addTearDown(() => api.delete(a.id));
    expect(a.nested, isTrue);
    expect(a.prompt, 'Say hi');
    expect(a.rrule, contains('FREQ=DAILY'));
    expect(a.webhookUrl(client.baseUrl), isNotNull);
    expect(a.expiresAt!.day, stop.day);

    // Read back, changed the way the editor does it, and the webhook off.
    final got = await api.get(a.id);
    final changed = await api.save(a.id, {
      'name': got.name,
      'data': {...got.data, 'prompt': 'Say hello', 'webhook': null},
      'is_active': true,
      'expires_at': null,
    });
    expect(changed.prompt, 'Say hello');
    expect(changed.webhook, isNull);
    expect(changed.expiresAt, isNull);
    expect(changed.rrule, contains('FREQ=DAILY'));
    final raw = await client.send('GET', '/api/v1/automations/${a.id}') as Map;
    expect((raw['data'] as Map)['action']['prompt'], 'Say hello');
    expect((raw['data'] as Map)['triggers'], hasLength(1));
    expect(await api.list(), anyElement((x) => x.id == a.id));
  });

  test('folder tasks: create, assign, move along, history', () async {
    if (skip != null) return markTestSkipped(skip!);
    if (features['enable_tasks'] != true) {
      return markTestSkipped('Tasks are off on this server');
    }
    final folder = await newFolder('Tasks');
    final api = TasksApi(client);
    final me = '${(await client.me())['id']}';
    final t = await api.create(
      folderId: folder,
      title: 'Write the docs',
      description: 'All of them',
      assigneeId: me,
      priority: 'high',
      due: DateTime(2030, 1, 2),
    );
    expect(t.number, greaterThan(0));
    expect(t.assigneeId, me);
    expect(t.dueDate, DateTime(2030, 1, 2));
    expect(t.workflow.map((s) => s.id), contains('done'));
    expect(
      (await api.list(assignedToMe: true)).map((x) => x.id),
      contains(t.id),
    );
    expect((await api.assignees(folder)).map((p) => p['id']), contains(me));
    final done = await api.update(t.id, {'status': 'done', 'due_date': null});
    expect(done.closed, isTrue);
    expect(done.dueDate, isNull);
    // Changes in a task's first minutes stay out of its history.
    expect(await api.history(t.id), isA<List<Map>>());
    await api.delete(t.id);
    expect(
      (await api.list(folderId: folder)).map((x) => x.id),
      isNot(contains(t.id)),
    );
  });

  test('activity lists what happened', () async {
    if (skip != null) return markTestSkipped(skip!);
    final res = await fetchActivity(client, limit: 10);
    for (final item in res.items) {
      expect(item.type, isNotEmpty);
      expect(activityLine(item), isNotEmpty);
    }
    final mine = await fetchActivity(client, actor: 'me', show: 'chats');
    expect(mine.items, isA<List<ActivityItem>>());
  });

  test('teams: create, list, members, items', () async {
    if (skip != null) return markTestSkipped(skip!);
    if (features['enable_teams'] != true) {
      return markTestSkipped('Teams are off on this server');
    }
    final api = TeamsApi(client);
    final team = await api.create(
      'Team ${DateTime.now().millisecondsSinceEpoch}',
      'For tests',
      true,
    );
    addTearDown(
      () => client.send('DELETE', '/api/v1/teams/id/${team.id}/delete'),
    );
    expect(team.role, 'owner');
    expect((await api.mine()).map((t) => t.id), contains(team.id));
    final members = await api.members(team.id);
    expect(members.map((m) => m['email']), contains(email));
    final items = await api.items(team.id);
    expect(items['pinned'], isA<List>());
  });

  test('calendars: import an .ics file and publish a link', () async {
    if (skip != null) return markTestSkipped(skip!);
    final api = CalendarApi(client);
    await api.createCalendar(
      'Import ${DateTime.now().millisecondsSinceEpoch}',
      calendarColors.first,
    );
    final cal = (await api.calendars()).lastWhere(
      (c) => c.name.startsWith('Import ') && c.source == null,
    );
    addTearDown(() => api.deleteCalendar(cal.id));
    const ics =
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//t//t//EN\r\n'
        'BEGIN:VEVENT\r\nUID:e2e-1@test\r\nDTSTAMP:20261201T090000Z\r\n'
        'DTSTART:20261210T090000Z\r\nDTEND:20261210T100000Z\r\n'
        'SUMMARY:Imported meeting\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final count = await api.importIcs(cal.id, utf8.encode(ics), 'm.ics');
    expect(count, 1);
    final events = await api.events(
      DateTime(2026, 12, 9),
      DateTime(2026, 12, 12),
    );
    expect(events.map((e) => e.title), contains('Imported meeting'));

    if (features['enable_calendar_publishing'] == false) return;
    final published = await api.publish(cal.id);
    final link = published.publishedUrl(client.baseUrl);
    expect(link, isNotNull);
    final feed = await http.get(Uri.parse(link!));
    expect(feed.statusCode, 200);
    expect(feed.body, contains('Imported meeting'));
    await api.unpublish(cal.id);
    final after = (await api.calendars()).firstWhere((c) => c.id == cal.id);
    expect(after.publishToken, isNull);
    expect((await http.get(Uri.parse(link))).statusCode, isNot(200));
  });

  test('an API key is shown once, then as a hint', () async {
    if (skip != null) return markTestSkipped(skip!);
    final api = SettingsApi(client);
    final key = await api.createApiKey();
    addTearDown(api.deleteApiKey);
    expect(isApiKeyHint(key), isFalse);
    final hint = await api.apiKey();
    expect(hint, isNotNull);
    expect(isApiKeyHint(hint!), isTrue);
    expect(hint.endsWith(key.substring(key.length - 4)), isTrue);
  });

  test('a chat carries its to-dos', () async {
    if (skip != null) return markTestSkipped(skip!);
    final created = await client.send(
      'POST',
      '/api/v1/chats/new',
      body: {
        'chat': {
          'title': 'Todos',
          'history': {'messages': {}},
        },
      },
    ) as Map;
    final id = '${created['id']}';
    addTearDown(() => client.deleteChat(id));
    final chat = await client.chat(id);
    expect(chat.todos, isEmpty);
    expect(created.containsKey('todos'), isTrue);
    expect(Chat.fromServer(created.cast<String, dynamic>()).todos, isEmpty);
  });
}
