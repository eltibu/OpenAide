// What OpenAide does with Open WebUI 0.13.5, without a server: terminals
// renamed machines, router models, folder chat priorities, note tags and
// automation webhooks.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/models/chat.dart';
import 'package:nexus_assistant/core/models/model_info.dart';
import 'package:nexus_assistant/features/admin/router_models_screen.dart';
import 'package:nexus_assistant/features/automations/automations_api.dart';
import 'package:nexus_assistant/features/chat/chat_controller.dart';
import 'package:nexus_assistant/features/chat/folder_board.dart';
import 'package:nexus_assistant/features/notes/notes_api.dart';

void main() {
  test('0.13.5 is told apart from older servers', () {
    expect(isOwui0135({'version': '0.13.5'}), isTrue);
    expect(isOwui0135({'version': '0.14.0'}), isTrue);
    expect(isOwui0135({'version': '0.13.4'}), isFalse);
    // Unknown counts as new.
    expect(isOwui0135(null), isTrue);
  });

  test('terminal addresses move to machines on 0.13.5 and back', () {
    expect(machinesPath('/api/v1/terminals/', true), '/api/v1/machines/');
    expect(
      machinesPath('/api/v1/terminals/local/files/view?path=a', true),
      '/api/v1/machines/local/files/view?path=a',
    );
    expect(
      machinesPath('/api/v1/configs/terminal_servers', true),
      '/api/v1/configs/machines',
    );
    expect(
      machinesPath('/api/v1/configs/terminal_servers/verify', true),
      '/api/v1/configs/machines/verify',
    );
    // Older servers keep the old names.
    expect(machinesPath('/api/v1/terminals/', false), '/api/v1/terminals/');
    expect(machinesPath('/api/v1/machines/x', false), '/api/v1/terminals/x');
    // Others are left alone.
    expect(machinesPath('/api/v1/terminalsx', true), '/api/v1/terminalsx');
    expect(machinesPath('/api/v1/chats/', true), '/api/v1/chats/');
    expect(isMachinesPath('/api/v1/terminals/'), isTrue);
    expect(isMachinesPath('/api/v1/notes/'), isFalse);
  });

  test('the client learns the name from the server version', () async {
    final asked = <String>[];
    final client = OpenWebUiClient(
      baseUrl: 'https://owui.example',
      httpClient: MockClient((r) async {
        asked.add(r.url.path);
        if (r.url.path == '/api/config') {
          return http.Response('{"version": "0.13.5"}', 200);
        }
        return http.Response('[]', 200);
      }),
    );
    await client.send('GET', '/api/v1/terminals/');
    // Before it knows: the old address.
    expect(asked.last, '/api/v1/terminals/');
    await client.config();
    expect(client.machines, isTrue);
    await client.send('GET', '/api/v1/terminals/');
    expect(asked.last, '/api/v1/machines/');
    expect(
      client.serverUri('/api/v1/terminals/a/files/view').path,
      '/api/v1/machines/a/files/view',
    );
  });

  test(
    'an unknown server that answers its web page gets the new name',
    () async {
      final client = OpenWebUiClient(
        baseUrl: 'https://owui.example',
        httpClient: MockClient((r) async {
          if (r.url.path.startsWith('/api/v1/machines')) {
            return http.Response('[{"id": "local"}]', 200);
          }
          // 0.13.5 answers addresses it doesn't have with the web app.
          return http.Response('<!doctype html><html></html>', 200);
        }),
      );
      final list = await client.send('GET', '/api/v1/terminals/') as List;
      expect(list.single['id'], 'local');
      expect(client.machines, isTrue);
    },
  );

  test('a write to the old address (405) is sent to the new one', () async {
    final client = OpenWebUiClient(
      baseUrl: 'https://owui.example',
      httpClient: MockClient((r) async {
        if (r.url.path == '/api/v1/machines/local/api/terminals') {
          return http.Response('{"id": "s1"}', 200);
        }
        return http.Response('{"detail": "Method Not Allowed"}', 405);
      }),
    );
    final res = await client.send(
      'POST',
      '/api/v1/terminals/local/api/terminals',
    ) as Map;
    expect(res['id'], 's1');
    // An unrelated 405 stays an error, and teaches nothing.
    final other = OpenWebUiClient(
      baseUrl: 'https://owui.example',
      httpClient: MockClient(
        (r) async => http.Response('{"detail": "Method Not Allowed"}', 405),
      ),
    );
    await expectLater(
      other.send('POST', '/api/v1/terminals/x'),
      throwsA(isA<ApiException>()),
    );
    expect(other.machines, isNull);
  });

  test('machine ids are read under the new and the old name', () {
    expect(machineIdOf({'machine_id': 'a'}), 'a');
    expect(machineIdOf({'terminal_id': 'b'}), 'b');
    // A present new key wins, even when empty.
    expect(machineIdOf({'machine_id': null, 'terminal_id': 'b'}), isNull);
    expect(machineIdOf({'machineId': 'c'}, 'machineId'), 'c');
    expect(machineIdOf({'terminalId': 'd'}, 'machineId'), 'd');
    expect(machineIdOf(null), isNull);
    expect(
      automationMachineOf({
        'machine': {'server_id': 'x'},
      }),
      {'server_id': 'x'},
    );
    expect(
      automationMachineOf({
        'terminal': {'server_id': 'y'},
      }),
      {'server_id': 'y'},
    );
    expect(automationMachineOf({'machine': null}), isNull);
    final a = Automation.fromJson({
      'id': '1',
      'data': {
        'machine': {'server_id': 'local', 'cwd': '/w'},
      },
    });
    expect(a.terminalId, 'local');
    expect(a.cwd, '/w');
    final m = ModelInfo.fromJson({
      'id': 'm',
      'info': {
        'meta': {'machineId': 'box'},
      },
    });
    expect(m.terminalId, 'box');
  });

  test('a chat keeps its machine under either name', () {
    Chat chat(Map<String, dynamic> extra) =>
        Chat(id: 'c', title: '', messages: {}, extra: extra);
    expect(chatTerminalChoice(chat({'machine_id': 'local'})), 'local');
    expect(chatTerminalChoice(chat({'machine_id': null})), '');
    expect(chatTerminalChoice(chat({'terminal_id': 'old'})), 'old');
    expect(chatTerminalChoice(chat({})), isNull);
  });

  test('router models keep their routes in the order they are tried', () {
    final m = routerModel(
      id: 'auto',
      name: 'Auto',
      meta: {
        'access_grants': ['x'],
        'profile_image_url': '/p.png',
      },
      description: ' ',
      routes: const [
        RouterRoute('writer'),
        RouterRoute('coder', condition: 'Coding questions'),
        RouterRoute('py', pattern: r'\bpython\b'),
      ],
      strategy: 'random',
      decisions: {'model': 'small', 'api_base_url': 'https://x/v1'},
    );
    final meta = m['meta'] as Map;
    expect(meta.containsKey('access_grants'), isFalse);
    expect(meta['profile_image_url'], '/p.png');
    expect(meta['description'], isNull);
    expect(meta['strategy'], 'random');
    expect(meta['routes'], [
      {'model_id': 'py', 'pattern': r'\bpython\b'},
      {'model_id': 'coder', 'condition': 'Coding questions'},
      {'model_id': 'writer'},
    ]);
    expect((m['config'] as Map)['decisions'], isNotNull);
    // Without a condition there is no decisions model.
    final plain = routerModel(
      id: 'p',
      name: 'P',
      routes: const [RouterRoute('a')],
      decisions: {'model': 'small'},
    );
    expect((plain['config'] as Map)['decisions'], isNull);
    expect(
      routerSummary(meta, {'py': 'Python', 'writer': 'Writer'}),
      'Random: /\\bpython\\b/ → Python, "Coding questions" → coder, '
      'else Writer',
    );
    expect(routerSummary({}, {}), 'No routes');
    final r = RouterRoute.fromJson({
      'model_id': 'a',
      'pattern': '  ',
      'condition': 'x',
    });
    expect(r.kind, 'condition');
  });

  test('folder chats: priority and who may change it', () {
    final mine = FolderChat({'id': '1', 'readonly': false, 'priority': 'high'});
    expect(mine.priority, 'high');
    expect(mine.canEditStatus, isTrue);
    final theirs = FolderChat({'id': '2', 'readonly': true});
    expect(theirs.canEditStatus, isFalse);
    expect(
      FolderChat({'id': '2', 'readonly': true, 'folder_write': true})
          .canEditStatus,
      isTrue,
    );
    // 0.13.4 said it per chat.
    expect(
      FolderChat({'id': '3', 'readonly': false, 'can_edit_status': false})
          .canEditStatus,
      isFalse,
    );
    expect(FolderChat({'id': '4', 'priority': 'odd'}).priority, isNull);
    expect(folderPriority('urgent')?.name, 'Urgent');
    expect(folderChatQuery(page: 1, urgentFirst: true)['sort_by'], 'priority');
    expect(folderChatQuery(page: 1)['sort_by'], 'updated_at');
  });

  test('note tags and folders are read', () {
    final n = Note.fromJson({
      'id': 'n',
      'title': 'T',
      'updated_at': 1,
      'folder_id': 'f',
      'tags': [
        {'id': 'work_stuff', 'name': 'Work stuff', 'color': 'blue'},
        {
          'id': 'x',
          'name': 'X',
          'meta': {'color': 'red'},
        },
      ],
    });
    expect(n.folderId, 'f');
    expect(n.tags.map((t) => t.name), ['Work stuff', 'X']);
    expect(n.tags.map((t) => t.color), ['blue', 'red']);
    expect(tagIdOf('Work Stuff'), 'work_stuff');
    expect(noteTagsFrom(null), isEmpty);
  });

  test('an automation gives its webhook address to its owner', () {
    final a = Automation.fromJson({
      'id': 'a 1',
      'data': {
        'webhook': {'token': 'secret', 'allow_get': false},
      },
      'access_grants': [],
      'write_access': true,
    });
    expect(
      a.webhookUrl('https://owui.example'),
      'https://owui.example/api/v1/automations/hooks/a%201/secret',
    );
    expect(a.accessGrants, isEmpty);
    // Others see it has one, but not the token.
    final shared = Automation.fromJson({
      'id': 'b',
      'data': {
        'webhook': {'token': null},
      },
    });
    expect(shared.webhook, isNotNull);
    expect(shared.webhookUrl('https://owui.example'), isNull);
    expect(shared.accessGrants, isNull);
  });
}
