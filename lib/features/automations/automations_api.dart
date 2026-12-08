import '../../core/api/server_version.dart';
import '../../core/api/openwebui_client.dart';
import '../../core/models/model_info.dart';
import '../notes/notes_api.dart' show fromServerTime;

/// A prompt the server runs on a schedule, into a new chat or a channel.
class Automation {
  const Automation({
    required this.id,
    required this.name,
    required this.data,
    required this.active,
    this.folderId,
    this.nextRun,
    this.lastRun,
    this.lastStatus,
    this.accessGrants,
    this.writeAccess,
    this.expiresAt,
    this.nested = false,
  });

  factory Automation.fromJson(Map j) {
    final last = j['last_run'] as Map?;
    final data = (j['data'] as Map?)?.cast<String, dynamic>() ?? const {};
    return Automation(
      id: '${j['id']}',
      name: '${j['name'] ?? ''}',
      data: flatAutomationData(data),
      nested: data['action'] is Map,
      expiresAt: j['expires_at'] is num
          ? fromServerTime(j['expires_at'] as num)
          : null,
      active: j['is_active'] == true,
      folderId: j['folder_id'] as String?,
      nextRun: j['next_run_at'] is num
          ? fromServerTime(j['next_run_at'] as num)
          : null,
      lastRun: j['last_run_at'] is num
          ? fromServerTime(j['last_run_at'] as num)
          : null,
      lastStatus: last?['status'] as String?,
      accessGrants: j['access_grants'] as List?,
      writeAccess: j['write_access'] as bool?,
    );
  }

  final String id;
  final String name;

  /// Who it is shared with (Open WebUI 0.13.5): sent to its owner and to
  /// admins only, so it also says you may change the sharing.
  final List? accessGrants;

  /// Whether you may rename, reschedule, pause and run it (shared ones).
  final bool? writeAccess;

  /// When it stops running (Open WebUI 0.14.0), or null for never.
  final DateTime? expiresAt;

  /// Whether the server keeps it as triggers and an action (Open WebUI
  /// 0.14.0); [data] is flattened either way.
  final bool nested;

  /// A Python action (Open WebUI 0.14.0) rather than a prompt: the app
  /// shows and runs it, and keeps its code when it is changed here.
  bool get isCode => data['action_type'] == 'code';

  /// The schedules after the first (weekday and weekend times, 0.14.0).
  List<String> get moreSchedules => [
    for (final r in data['more_schedules'] as List? ?? const []) '$r',
  ];

  /// Its webhook (Open WebUI 0.13.5): `{token, allow_get}` or null. Only
  /// the owner sees the token.
  Map? get webhook => data['webhook'] is Map ? data['webhook'] as Map : null;

  /// The secret address another service calls to start it, or null.
  String? webhookUrl(String serverUrl) {
    final token = webhook?['token'];
    if (token is! String || token.isEmpty) return null;
    return '$serverUrl/api/v1/automations/hooks/'
        '${Uri.encodeComponent(id)}/${Uri.encodeComponent(token)}';
  }

  /// prompt, model_id, rrule, target, machine, webhook: the 0.13 shape,
  /// which [flatAutomationData] makes of the 0.14.0 one.
  final Map<String, dynamic> data;
  final bool active;
  final String? folderId;
  final DateTime? nextRun;
  final DateTime? lastRun;
  final String? lastStatus;

  String get prompt => '${data['prompt'] ?? ''}';
  String get modelId => '${data['model_id'] ?? ''}';
  String get rrule => '${data['rrule'] ?? ''}';

  /// Its machine (`data.machine` from Open WebUI 0.13.5, `data.terminal`
  /// before), or null.
  Map? get machine => automationMachineOf(data);
  String get terminalId => '${machine?['server_id'] ?? ''}';
  String get cwd => '${machine?['cwd'] ?? ''}';

  /// Runs a terminal's coding agent (Open WebUI 0.13.3).
  bool get isAgent => modelId.startsWith('agent:');
  String? get channelId => (data['target'] as Map?)?['type'] == 'channel'
      ? (data['target'] as Map)['channel_id'] as String?
      : null;
}

/// "claude/sonnet" for `agent:<terminal>:claude:sonnet`, as the web
/// names a terminal's agent; anything else as it is.
String agentLabel(String id) {
  final parts = id.split(':');
  if (parts.length < 4 || parts.first != 'agent') return id;
  return '${parts[2]}/${Uri.decodeComponent(parts.sublist(3).join(':'))}';
}

/// Open WebUI 0.14.0 keeps an automation's data as
/// `{triggers: [{type: schedule, rrule} | {type: webhook, token,
/// allow_get}], action: {type: prompt | code, prompt, model_id, machine,
/// target, code, ...}}`. This gives the older flat shape the app works
/// with: the action's fields, `action_type`, `rrule` (the first schedule),
/// `more_schedules` and `webhook`. Flat data is returned as it is.
Map<String, dynamic> flatAutomationData(Map data) {
  final action = data['action'];
  if (action is! Map) return data.cast<String, dynamic>();
  final triggers = (data['triggers'] as List? ?? const []).whereType<Map>();
  final schedules = [
    for (final t in triggers)
      if (t['type'] == 'schedule') '${t['rrule'] ?? ''}',
  ];
  final hook = triggers.where((t) => t['type'] == 'webhook').firstOrNull;
  return {
    for (final e in action.entries)
      if (e.key != 'type') '${e.key}': e.value,
    'action_type': action['type'] ?? 'prompt',
    'rrule': schedules.isEmpty ? '' : schedules.first,
    if (schedules.length > 1) 'more_schedules': schedules.sublist(1),
    'webhook': hook == null
        ? null
        : {
            for (final e in hook.entries)
              if (e.key != 'type') '${e.key}': e.value,
          },
  };
}

/// The 0.14.0 shape (see [flatAutomationData]) of [flat] data, for saving.
/// A webhook's token stays the server's.
Map<String, dynamic> nestedAutomationData(Map flat) {
  if (flat['action'] is Map) return flat.cast<String, dynamic>();
  const triggerKeys = {
    'rrule',
    'more_schedules',
    'webhook',
    'action_type',
    'terminal',
  };
  final rrule = '${flat['rrule'] ?? ''}'.trim();
  final hook = flat['webhook'];
  return {
    'triggers': [
      if (rrule.isNotEmpty) {'type': 'schedule', 'rrule': rrule},
      for (final r in flat['more_schedules'] as List? ?? const [])
        if ('$r'.trim().isNotEmpty) {'type': 'schedule', 'rrule': '$r'},
      if (hook is Map)
        {'type': 'webhook', 'allow_get': hook['allow_get'] == true},
    ],
    'action': {
      'type': flat['action_type'] ?? 'prompt',
      for (final e in flat.entries)
        if (!triggerKeys.contains(e.key) && e.value != null)
          '${e.key}': e.value,
      if (flat['machine'] == null && flat['terminal'] != null)
        'machine': flat['terminal'],
    },
  };
}

class AutomationRun {
  const AutomationRun({
    required this.id,
    required this.status,
    required this.at,
    this.chatId,
    this.error,
    this.output,
  });

  factory AutomationRun.fromJson(Map j) => AutomationRun(
    id: '${j['id']}',
    status: '${j['status'] ?? ''}',
    at: fromServerTime((j['created_at'] as num?) ?? 0),
    chatId: j['chat_id'] as String?,
    error: j['error'] as String?,
    output: j['output'] as String?,
  );

  final String id;
  final String status;
  final DateTime at;
  final String? chatId;
  final String? error;

  /// What a Python action printed, then returned (Open WebUI 0.14.0).
  final String? output;
}

class AutomationsApi {
  AutomationsApi(this.client);
  final OpenWebUiClient client;

  static const _base = '/api/v1/automations';
  String _id(String id) => '$_base/${Uri.encodeComponent(id)}';

  Future<List<Automation>> list() async {
    final out = <Automation>[];
    for (var page = 1; page < 20; page++) {
      final res = await client.send(
        'GET',
        '$_base/list',
        query: {'page': '$page'},
      ) as Map;
      final items = (res['items'] as List? ?? const []).whereType<Map>();
      out.addAll(items.map(Automation.fromJson));
      if (items.isEmpty || out.length >= ((res['total'] as num?) ?? 0)) break;
    }
    return out;
  }

  Future<Automation> get(String id) async =>
      Automation.fromJson(await client.send('GET', _id(id)) as Map);

  Future<List<AutomationRun>> runs(String id) async {
    final res = await client.send(
      'GET',
      '${_id(id)}/runs',
      query: {'skip': '0', 'limit': '50'},
    );
    return [
      for (final r in (res as List? ?? const []).whereType<Map>())
        AutomationRun.fromJson(r),
    ];
  }

  /// Creates or changes one. [form]'s `data` is the flat shape: it is
  /// sent as triggers and an action to Open WebUI 0.14.0 (and when an
  /// unknown server turns the flat one down).
  Future<Automation> save(String? id, Map<String, dynamic> form) async {
    final path = id == null ? '$_base/create' : '${_id(id)}/update';
    final flat = (form['data'] as Map?) ?? const {};
    Future<Automation> send(bool nested) async {
      final body = {
        ...form,
        'data': nested
            ? nestedAutomationData(flat)
            : flat.cast<String, dynamic>(),
      };
      // Only Open WebUI 0.14.0 automations can expire.
      if (!nested) body.remove('expires_at');
      return Automation.fromJson(
        await client.send('POST', path, body: body) as Map,
      );
    }

    final nested = client.owui0140;
    if (nested != null) return send(nested);
    try {
      return await send(false);
    } on ApiException catch (e) {
      if (e.statusCode != 422) rethrow;
      return send(true);
    }
  }

  /// The coding agents [terminalId] offers in [cwd], for an automation
  /// (Open WebUI 0.13.3). Older servers have no such list: empty.
  Future<List<ModelInfo>> agentModels(
    String terminalId, {
    String? cwd,
    String? automationId,
  }) async {
    try {
      final res = await client.send(
        'GET',
        '$_base/models',
        query: {
          'terminal_id': terminalId,
          if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
          'automation_id': ?automationId,
        },
      );
      return [
        for (final m in (res as List? ?? const []).whereType<Map>())
          ModelInfo.fromJson(m.cast<String, dynamic>()),
      ];
    } on ApiException {
      return const [];
    }
  }

  /// A new secret webhook address; the old one stops working.
  Future<Automation> regenerateToken(String id) async => Automation.fromJson(
    await client.send('POST', '${_id(id)}/token/regenerate') as Map,
  );

  Future<void> toggle(String id) => client.send('POST', '${_id(id)}/toggle');
  Future<void> run(String id) => client.send('POST', '${_id(id)}/run');
  Future<void> delete(String id) => client.send('DELETE', '${_id(id)}/delete');
}

/// The web UI's schedule choices, read from and written to an RRULE.
class Schedule {
  Schedule({
    this.frequency = 'DAILY',
    this.interval = 1,
    this.hour = 9,
    this.minute = 0,
    List<String>? days,
    this.monthDay = 1,
    DateTime? once,
    this.custom = '',
  }) : days = days ?? [],
       once = once ?? DateTime.now().add(const Duration(minutes: 5));

  /// ONCE, HOURLY, DAILY, WEEKLY, MONTHLY or CUSTOM.
  String frequency;
  int interval;
  int hour;
  int minute;
  List<String> days;
  int monthDay;
  DateTime once;
  String custom;

  static const weekDays = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

  static String _two(int v) => '$v'.padLeft(2, '0');

  factory Schedule.parse(String s) {
    final start = RegExp(
      r'DTSTART[^:]*:(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})',
      caseSensitive: false,
    ).firstMatch(s);
    if (RegExp(r'COUNT=1(?!\d)').hasMatch(s)) {
      return Schedule(
        frequency: 'ONCE',
        once: start == null
            ? null
            : DateTime(
                int.parse(start[1]!),
                int.parse(start[2]!),
                int.parse(start[3]!),
                int.parse(start[4]!),
                int.parse(start[5]!),
              ),
      );
    }
    final parts = <String, String>{};
    for (final p
        in s
            .split(RegExp(r'\s+'))
            .where((l) => !l.toUpperCase().startsWith('DTSTART'))
            .join()
            .replaceFirst('RRULE:', '')
            .split(';')) {
      final kv = p.split('=');
      if (kv.length == 2 && kv[0].isNotEmpty) parts[kv[0]] = kv[1];
    }
    final freq = parts['FREQ'] ?? 'DAILY';
    if (!['HOURLY', 'DAILY', 'WEEKLY', 'MONTHLY'].contains(freq) ||
        parts.containsKey('COUNT') ||
        parts.containsKey('UNTIL')) {
      return Schedule(frequency: 'CUSTOM', custom: s);
    }
    return Schedule(
      frequency: freq,
      interval: int.tryParse(parts['INTERVAL'] ?? '') ?? 1,
      hour: int.tryParse(parts['BYHOUR'] ?? start?[4] ?? '') ?? 9,
      minute: int.tryParse(parts['BYMINUTE'] ?? start?[5] ?? '') ?? 0,
      days: parts['BYDAY']?.split(',') ?? [],
      monthDay: int.tryParse(parts['BYMONTHDAY'] ?? '') ?? 1,
    );
  }

  String build() {
    if (frequency == 'CUSTOM') return custom;
    if (frequency == 'ONCE') {
      final o = once;
      return 'DTSTART:${o.year}${_two(o.month)}${_two(o.day)}'
          'T${_two(o.hour)}${_two(o.minute)}00\nRRULE:FREQ=DAILY;COUNT=1';
    }
    final parts = ['FREQ=$frequency'];
    if (interval > 1) parts.add('INTERVAL=$interval');
    if (frequency == 'WEEKLY' && days.isNotEmpty) {
      parts.add('BYDAY=${days.join(',')}');
    }
    if (frequency == 'MONTHLY') parts.add('BYMONTHDAY=$monthDay');
    if (['DAILY', 'WEEKLY', 'MONTHLY'].contains(frequency)) {
      parts.add('BYHOUR=$hour');
    }
    parts.add('BYMINUTE=$minute');
    return 'RRULE:${parts.join(';')}';
  }

  /// In words, as the web shows it.
  String describe(String Function(int hour, int minute) time) {
    final at = time(hour, minute);
    return switch (frequency) {
      'ONCE' =>
        'Once · ${once.month}/${once.day} ${time(once.hour, once.minute)}',
      'HOURLY' => interval == 1 ? 'Hourly' : 'Every $interval hours',
      'DAILY' => 'Daily at $at',
      'WEEKLY' =>
        days.isEmpty
            ? 'Weekly at $at'
            : '${days.map((d) => d[0] + d.substring(1).toLowerCase()).join(', ')} at $at',
      'MONTHLY' => 'Monthly on day $monthDay at $at',
      _ => custom,
    };
  }
}
