/// Open WebUI version checks, for behaviour the server doesn't announce in
/// its features (`/api/config` carries `version`).
library;

/// Whether [version] (such as "0.13.4") is at least [major].[minor].[patch].
/// An unknown or unreadable version counts as new enough, as the app is
/// made for the newest server.
bool serverAtLeast(String? version, int major, int minor, int patch) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)').firstMatch(version?.trim() ?? '');
  if (m == null) return true;
  final have = [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
  final want = [major, minor, patch];
  for (var i = 0; i < 3; i++) {
    if (have[i] != want[i]) return have[i] > want[i];
  }
  return true;
}

/// Open WebUI 0.13.4 and later: coding agent replies can be regenerated and
/// earlier messages edited, chats keep their terminal, and so on.
bool isOwui0134(Map<String, dynamic>? config) =>
    serverAtLeast('${config?['version'] ?? ''}', 0, 13, 4);

/// Open WebUI 0.13.5 and later: terminals are called machines, router
/// models replace the arena, notes have tags and live in folders, and so on.
bool isOwui0135(Map<String, dynamic>? config) =>
    serverAtLeast('${config?['version'] ?? ''}', 0, 13, 5);

/// Open WebUI 0.13.5 renamed terminal connections to machines: the app
/// keeps asking for `/api/v1/terminals/...` and
/// `/api/v1/configs/terminal_servers...`, and this gives the new address on
/// a newer server ([machines] true) or the old one on an older server.
String machinesPath(String path, bool machines) {
  const pairs = [
    ('/api/v1/configs/terminal_servers', '/api/v1/configs/machines'),
    ('/api/v1/terminals', '/api/v1/machines'),
  ];
  for (final (old, now) in pairs) {
    final from = machines ? old : now;
    final to = machines ? now : old;
    if (path == from ||
        path.startsWith('$from/') ||
        path.startsWith('$from?')) {
      return '$to${path.substring(from.length)}';
    }
  }
  return path;
}

/// Whether [path] is one that [machinesPath] moves.
bool isMachinesPath(String path) =>
    machinesPath(path, true) != path || machinesPath(path, false) != path;

/// A machine id under its 0.13.5 key ([key], such as `machine_id` or
/// `machineId`) or its former one (`terminal_id`, `terminalId`), as the
/// server reads both. A present new key wins, even when empty.
String? machineIdOf(Map? data, [String key = 'machine_id']) {
  if (data == null) return null;
  const legacy = {'machine_id': 'terminal_id', 'machineId': 'terminalId'};
  final v = data.containsKey(key) ? data[key] : data[legacy[key]];
  return v is String && v.isNotEmpty ? v : null;
}

/// An automation's machine (`{server_id, cwd}`): `data.machine` from
/// 0.13.5, `data.terminal` before.
Map? automationMachineOf(Map? data) {
  final m = data?['machine'] ?? data?['terminal'];
  return m is Map && m.isNotEmpty ? m : null;
}

/// Open WebUI 0.14.0 and later: background generation moved to the System
/// Model, replies are runs, automations keep triggers and an action, and
/// folders have tasks.
bool isOwui0140(Map<String, dynamic>? config) =>
    serverAtLeast('${config?['version'] ?? ''}', 0, 14, 0);

/// The address Open WebUI 0.14.0 uses for one the app asks for under its
/// older name ([path] unchanged when it didn't move):
/// `/api/v1/tasks/<job>` (titles, tags, follow-ups...) is now
/// `/api/v1/system_model/<job>` (`/api/v1/tasks` holds folder tasks now),
/// `/api/tasks...` (running replies) are runs, and reindexing knowledge
/// is the retrieval reindex.
String owui0140Path(String path) {
  final q = path.indexOf('?');
  final base = q < 0 ? path : path.substring(0, q);
  final rest = q < 0 ? '' : path.substring(q);
  String? moved;
  final job = RegExp(
    r'^/api/v1/tasks/(config(?:/update)?|(?:title|follow_up|tags|image_prompt|queries|auto|emoji|moa)/completions)$',
  ).firstMatch(base);
  if (job != null) {
    moved = '/api/v1/system_model/${job[1]}';
  } else if (base == '/api/tasks') {
    moved = '/api/v1/runs';
  } else if (base == '/api/v1/knowledge/reindex' ||
      base == '/api/v1/memories/reindex') {
    moved = '/api/v1/retrieval/reindex';
  } else {
    final stop = RegExp(r'^/api/tasks/stop/(.+)$').firstMatch(base);
    final chat = RegExp(r'^/api/tasks/chat/(.+?)(/stop|/resume)?$')
        .firstMatch(base);
    if (stop != null) {
      moved = '/api/v1/runs/${stop[1]}/cancel';
    } else if (chat != null) {
      final tail = switch (chat[2]) {
        '/stop' => '/cancel',
        '/resume' => '/resume',
        _ => '',
      };
      moved = '/api/v1/chats/${chat[1]}/runs$tail';
    }
  }
  return moved == null ? path : '$moved$rest';
}

/// The ids of the replies a request started or touched: `run_ids` (and
/// `run_id`) from Open WebUI 0.14.0, `task_ids` (`task_id`) before.
List<String> runIdsOf(Object? res) {
  if (res is! Map) return const [];
  return [
    for (final key in const ['run_ids', 'task_ids'])
      ...(res[key] as List? ?? const []).whereType<String>(),
    for (final key in const ['run_id', 'task_id'])
      if (res[key] is String) res[key] as String,
  ];
}

/// Open WebUI 0.14.1 and later: artifacts, canvases and sidebar pins in the
/// Library, linked notes with history, one folder list with shared folders.
bool isOwui0141(Map<String, dynamic>? config) =>
    serverAtLeast('${config?['version'] ?? ''}', 0, 14, 1);

/// Open WebUI 0.14.2 and later: sign-ins last 15 minutes and are kept with
/// a native session's refresh token; a browser sign-in no longer leaves a
/// token in the web page, so the app signs in through an approved login
/// request (`/api/v1/auths/sessions/requests`).
bool isOwui0142(Map<String, dynamic>? config) =>
    serverAtLeast('${config?['version'] ?? ''}', 0, 14, 2) &&
    (config?['features'] as Map?)?['auth_sessions'] != false;
