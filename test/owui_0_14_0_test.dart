// What OpenAide does with Open WebUI 0.14.0, without a server: the System
// Model and run addresses, automations as triggers and an action, to-dos,
// API key hints, folder tasks and activity.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/models/chat.dart';
import 'package:nexus_assistant/features/activity/activity_screen.dart';
import 'package:nexus_assistant/features/automations/automations_api.dart';
import 'package:nexus_assistant/features/calendar/calendar_api.dart';
import 'package:nexus_assistant/features/chat/todos_bar.dart';
import 'package:nexus_assistant/features/settings/account_extras.dart';
import 'package:nexus_assistant/features/tasks/my_tasks_screen.dart';
import 'package:nexus_assistant/features/tasks/tasks_api.dart';

void main() {
  test('0.14.0 is told apart from older servers', () {
    expect(isOwui0140({'version': '0.14.0'}), isTrue);
    expect(isOwui0140({'version': '0.14.2'}), isTrue);
    expect(isOwui0140({'version': '0.13.5'}), isFalse);
    expect(isOwui0140(null), isTrue);
  });

  test('background jobs move to the System Model', () {
    expect(
      owui0140Path('/api/v1/tasks/title/completions'),
      '/api/v1/system_model/title/completions',
    );
    for (final job in [
      'follow_up',
      'tags',
      'image_prompt',
      'queries',
      'auto',
      'emoji',
      'moa',
    ]) {
      expect(
        owui0140Path('/api/v1/tasks/$job/completions'),
        '/api/v1/system_model/$job/completions',
      );
    }
    expect(owui0140Path('/api/v1/tasks/config'), '/api/v1/system_model/config');
    expect(
      owui0140Path('/api/v1/tasks/config/update'),
      '/api/v1/system_model/config/update',
    );
    // Folder tasks keep /api/v1/tasks.
    expect(owui0140Path('/api/v1/tasks/'), '/api/v1/tasks/');
    expect(owui0140Path('/api/v1/tasks/id/t1'), '/api/v1/tasks/id/t1');
    expect(owui0140Path('/api/v1/tasks/create'), '/api/v1/tasks/create');
  });

  test('running replies are runs', () {
    expect(owui0140Path('/api/tasks/stop/r1'), '/api/v1/runs/r1/cancel');
    expect(owui0140Path('/api/tasks'), '/api/v1/runs');
    expect(owui0140Path('/api/tasks/chat/c1'), '/api/v1/chats/c1/runs');
    expect(
      owui0140Path('/api/tasks/chat/c1/stop'),
      '/api/v1/chats/c1/runs/cancel',
    );
    expect(
      owui0140Path('/api/tasks/chat/c1/resume'),
      '/api/v1/chats/c1/runs/resume',
    );
    expect(
      owui0140Path('/api/v1/knowledge/reindex'),
      '/api/v1/retrieval/reindex',
    );
    expect(owui0140Path('/api/v1/chats/c1'), '/api/v1/chats/c1');
  });

  test('run ids are read under both names', () {
    expect(
      runIdsOf({
        'run_ids': ['a', 'b'],
      }),
      ['a', 'b'],
    );
    expect(
      runIdsOf({
        'task_ids': ['a'],
        'task_id': 'b',
      }),
      ['a', 'b'],
    );
    expect(runIdsOf({'run_id': 'x'}), ['x']);
    expect(runIdsOf(null), isEmpty);
  });

  test('the client moves addresses once it knows the version', () async {
    final asked = <String>[];
    final client = OpenWebUiClient(
      baseUrl: 'https://owui.example',
      httpClient: MockClient((r) async {
        asked.add(r.url.path);
        if (r.url.path == '/api/config') {
          return http.Response('{"version": "0.14.0"}', 200);
        }
        return http.Response('{}', 200);
      }),
    );
    await client.config();
    expect(client.owui0140, isTrue);
    expect(client.machines, isTrue);
    await client.stopTask('r1');
    expect(asked.last, '/api/v1/runs/r1/cancel');
    await client.send('POST', '/api/v1/tasks/title/completions', body: {});
    expect(asked.last, '/api/v1/system_model/title/completions');
  });

  test('an older server keeps the old addresses', () async {
    final asked = <String>[];
    final client = OpenWebUiClient(
      baseUrl: 'https://owui.example',
      httpClient: MockClient((r) async {
        asked.add(r.url.path);
        if (r.url.path == '/api/config') {
          return http.Response('{"version": "0.13.5"}', 200);
        }
        return http.Response('{}', 200);
      }),
    );
    await client.config();
    expect(client.owui0140, isFalse);
    await client.stopTask('r1');
    expect(asked.last, '/api/tasks/stop/r1');
  });

  test(
    'an unknown server that lacks the old address is tried on the new',
    () async {
      final client = OpenWebUiClient(
        baseUrl: 'https://owui.example',
        httpClient: MockClient((r) async {
          if (r.url.path == '/api/v1/system_model/title/completions') {
            return http.Response('{"title": "Hi"}', 200);
          }
          return http.Response('{"detail": "Not Found"}', 404);
        }),
      );
      final res = await client.send(
        'POST',
        '/api/v1/tasks/title/completions',
        body: {},
      );
      expect((res as Map)['title'], 'Hi');
      expect(client.owui0140, isTrue);
    },
  );

  group('automations', () {
    final nested = {
      'triggers': [
        {'type': 'schedule', 'rrule': 'RRULE:FREQ=DAILY;BYHOUR=9'},
        {'type': 'schedule', 'rrule': 'RRULE:FREQ=WEEKLY;BYDAY=SA'},
        {'type': 'webhook', 'token': 'tok', 'allow_get': true},
      ],
      'action': {
        'type': 'prompt',
        'prompt': 'Summarize',
        'model_id': 'nexus',
        'machine': {'server_id': 'local'},
        'target': {'type': 'chat'},
      },
    };

    test('0.14.0 data reads as the flat shape', () {
      final flat = flatAutomationData(nested);
      expect(flat['prompt'], 'Summarize');
      expect(flat['model_id'], 'nexus');
      expect(flat['rrule'], 'RRULE:FREQ=DAILY;BYHOUR=9');
      expect(flat['more_schedules'], ['RRULE:FREQ=WEEKLY;BYDAY=SA']);
      expect(flat['webhook'], {'token': 'tok', 'allow_get': true});
      expect(flat['action_type'], 'prompt');
      final a = Automation.fromJson({
        'id': 'a1',
        'name': 'Daily',
        'data': nested,
        'is_active': true,
        'expires_at': 1767225600000000000,
      });
      expect(a.nested, isTrue);
      expect(a.prompt, 'Summarize');
      expect(a.terminalId, 'local');
      expect(
        a.webhookUrl('https://s'),
        'https://s/api/v1/automations/hooks/a1/tok',
      );
      expect(a.moreSchedules, hasLength(1));
      expect(a.expiresAt!.year, 2026);
      expect(a.isCode, isFalse);
    });

    test('flat data goes back as triggers and an action', () {
      final back = nestedAutomationData(flatAutomationData(nested));
      expect(back['triggers'], [
        {'type': 'schedule', 'rrule': 'RRULE:FREQ=DAILY;BYHOUR=9'},
        {'type': 'schedule', 'rrule': 'RRULE:FREQ=WEEKLY;BYDAY=SA'},
        {'type': 'webhook', 'allow_get': true},
      ]);
      final action = back['action'] as Map;
      expect(action['type'], 'prompt');
      expect(action['prompt'], 'Summarize');
      expect(action['machine'], {'server_id': 'local'});
      expect(action.containsKey('rrule'), isFalse);
      expect(action.containsKey('webhook'), isFalse);
    });

    test('a 0.13 editor form becomes an action, terminal as machine', () {
      final back = nestedAutomationData({
        'prompt': 'Hi',
        'model_id': 'm',
        'rrule': '',
        'terminal': {'server_id': 't'},
        'webhook': null,
      });
      expect(back['triggers'], isEmpty);
      expect((back['action'] as Map)['machine'], {'server_id': 't'});
      expect((back['action'] as Map).containsKey('terminal'), isFalse);
    });

    test('a Python action keeps its code', () {
      final a = Automation.fromJson({
        'id': 'a2',
        'name': 'Watch',
        'is_active': true,
        'data': {
          'triggers': <Map>[],
          'action': {'type': 'code', 'code': 'return None', 'model_id': 'm'},
        },
      });
      expect(a.isCode, isTrue);
      final back = nestedAutomationData(a.data)['action'] as Map;
      expect(back['type'], 'code');
      expect(back['code'], 'return None');
    });

    test('flat data from an older server is kept as it is', () {
      final old = {'prompt': 'p', 'model_id': 'm', 'rrule': 'RRULE:FREQ=DAILY'};
      expect(flatAutomationData(old), old);
      expect(Automation.fromJson({'id': 'x', 'data': old}).nested, isFalse);
    });

    test('saving sends the shape the server takes', () async {
      final bodies = <Map>[];
      OpenWebUiClient make(String version) => OpenWebUiClient(
        baseUrl: 'https://owui.example',
        owui0140: version == '0.14.0',
        httpClient: MockClient((r) async {
          final body = jsonDecode(r.body) as Map;
          bodies.add(body);
          return http.Response(
            jsonEncode({'id': 'a', 'name': 'n', 'data': body['data']}),
            200,
          );
        }),
      );
      final form = {
        'name': 'n',
        'data': {'prompt': 'p', 'model_id': 'm', 'rrule': 'RRULE:FREQ=DAILY'},
        'expires_at': 5,
      };
      await AutomationsApi(make('0.14.0')).save(null, form);
      expect((bodies.last['data'] as Map)['action'], isA<Map>());
      expect(bodies.last['expires_at'], 5);
      await AutomationsApi(make('0.13.5')).save(null, form);
      expect((bodies.last['data'] as Map)['prompt'], 'p');
      expect(bodies.last.containsKey('expires_at'), isFalse);
    });

    test(
      'an unknown server that turns the flat shape down gets the new',
      () async {
        final bodies = <Map>[];
        final client = OpenWebUiClient(
          baseUrl: 'https://owui.example',
          httpClient: MockClient((r) async {
            final body = jsonDecode(r.body) as Map;
            bodies.add(body);
            if ((body['data'] as Map)['action'] == null) {
              return http.Response('{"detail": "action missing"}', 422);
            }
            return http.Response(
              jsonEncode({'id': 'a', 'name': 'n', 'data': body['data']}),
              200,
            );
          }),
        );
        final a = await AutomationsApi(client).save('a', {
          'name': 'n',
          'data': {'prompt': 'p', 'model_id': 'm', 'rrule': ''},
        });
        expect(bodies, hasLength(2));
        expect(a.prompt, 'p');
      },
    );

    test('a run keeps what a Python action printed', () {
      final r = AutomationRun.fromJson({
        'id': 'r',
        'status': 'success',
        'created_at': 1,
        'output': 'changed: 42',
      });
      expect(r.output, 'changed: 42');
    });
  });

  test('to-dos are read from the chat and counted', () {
    final chat = Chat.fromServer({
      'id': 'c',
      'title': 't',
      'chat': {},
      'todos': [
        {'id': '1', 'content': 'Plan', 'status': 'completed'},
        {'id': '2', 'content': 'Build', 'status': 'in_progress'},
        {'id': '3', 'content': 'Ship', 'status': 'pending'},
        {'id': '4', 'content': 'Skip', 'status': 'cancelled'},
        {'id': '5', 'content': '  '},
      ],
    });
    expect(chat.todos, hasLength(4));
    expect(todoProgress(chat.todos), (2, 4));
    expect(currentTodo(chat.todos)?['content'], 'Build');
    // 0.13 called them tasks.
    expect(
      Chat.fromServer({
        'id': 'c',
        'chat': {},
        'tasks': [
          {'content': 'Old'},
        ],
      }).todos.single['content'],
      'Old',
    );
  });

  test('a saved API key comes back as a hint', () {
    expect(isApiKeyHint('sk-…ab12'), isTrue);
    expect(isApiKeyHint('sk-0123456789abcdef'), isFalse);
  });

  group('folder tasks', () {
    final json = {
      'id': 't1',
      'folder_id': 'f1',
      'number': 7,
      'title': 'Write docs',
      'status': 'in_progress',
      'priority': 'high',
      'assignee_id': 'u1',
      'assignee': {'id': 'u1', 'name': 'Ana'},
      'user': {'id': 'u2', 'name': 'Ben'},
      'due_date': '2026-12-01',
      'folder': {'id': 'f1', 'name': 'Site', 'statuses': <Map>[]},
      'write_access': true,
      'chat_count': 2,
      'updated_at': 1765000000,
    };

    test('a task reads with the default workflow', () {
      final t = FolderTask.fromJson(json);
      expect(t.number, 7);
      expect(t.assigneeName, 'Ana');
      expect(t.folderName, 'Site');
      expect(t.statusInfo.name, 'In progress');
      expect(t.closed, isFalse);
      expect(t.overdue(DateTime(2026, 12, 8)), isTrue);
      expect(t.overdue(DateTime(2026, 12, 1)), isFalse);
    });

    test('a folder workflow of its own is used', () {
      final t = FolderTask.fromJson({
        ...json,
        'status': 'shipped',
        'folder': {
          'id': 'f1',
          'name': 'Site',
          'statuses': [
            {'id': 'shipped', 'name': 'Shipped', 'glyph': 'done'},
          ],
        },
      });
      expect(t.statusInfo.name, 'Shipped');
      expect(t.closed, isTrue);
      expect(t.overdue(DateTime(2027)), isFalse);
    });

    test('due dates are sent as days', () {
      expect(dueDateText(DateTime(2026, 3, 4)), '2026-03-04');
    });

    test('history lines read as sentences', () {
      expect(
        taskHistoryLine({
          'field': 'status',
          'old_name': 'To do',
          'new_name': 'Done',
          'user': {'name': 'Ana'},
        }),
        'Ana: status To do → Done',
      );
      expect(
        taskHistoryLine({'field': 'assignee_id', 'new_name': 'Ben'}),
        'assignee Ben',
      );
    });
  });

  test('activity reads in plain words', () {
    ActivityItem item(String type, {Map? data, int count = 1}) => ActivityItem({
      'type': type,
      'actor': {'type': 'user', 'id': 'u', 'name': 'Ana'},
      'object': {'type': 'chat', 'id': 'c', 'title': 'Trip'},
      'data': data ?? {},
      'count': count,
      'created_at': 1765000000,
    });
    expect(activityLine(item('chat.wrote')), 'Ana wrote in Trip');
    expect(
      activityLine(item('chat.replied', count: 3)),
      'Ana replied in Trip (3×)',
    );
    expect(
      activityLine(item('chat.waiting')),
      'Trip is waiting for your approval',
    );
    expect(
      activityLine(
        item(
          'team.added',
          data: {
            'member': {'type': 'user', 'name': 'Ben'},
          },
        ),
      ),
      'Ana added Ben to Trip',
    );
    expect(activityLine(item('model.updated')), 'Ana updated Trip');
    expect(
      activityObjectName({'type': 'task', 'number': 4, 'title': 'Docs'}),
      '#4 Docs',
    );
    expect(item('chat.wrote').at!.year, 2025);
  });

  test('calendars know their source and published link', () {
    final sub = Calendar.fromJson({
      'id': 'c1',
      'name': 'Holidays',
      'data': {
        'source': {'url': 'https://x/h.ics', 'error': 'timed out'},
      },
    });
    expect(sub.isSubscribed, isTrue);
    expect(sub.isCaldav, isFalse);
    expect(sub.syncError, 'timed out');
    final dav = Calendar.fromJson({
      'id': 'c2',
      'name': 'Work',
      'data': {
        'source': {'type': 'caldav'},
      },
    });
    expect(dav.isCaldav, isTrue);
    expect(dav.isSubscribed, isFalse);
    final pub = Calendar.fromJson({
      'id': 'c3',
      'name': 'Mine',
      'data': {
        'publish': {'token': 'tok'},
      },
    });
    expect(
      pub.publishedUrl('https://s'),
      'https://s/api/v1/calendars/c3/publish/tok.ics',
    );
    expect(Calendar.fromJson({'id': 'c4'}).publishedUrl('https://s'), isNull);
  });
}
