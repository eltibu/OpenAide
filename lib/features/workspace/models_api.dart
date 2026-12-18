import '../../core/api/openwebui_client.dart';

/// A model set up in the workspace: a base model with its own name, system
/// prompt, knowledge, tools and abilities. Kept as the server sends it, so
/// settings the app doesn't show are saved back untouched.
class WorkspaceModel {
  WorkspaceModel(this.json);

  final Map<String, dynamic> json;

  String get id => '${json['id']}';
  String get name => '${json['name'] ?? id}';
  String? get baseModelId => json['base_model_id'] as String?;
  bool get active => json['is_active'] != false;
  bool get writable => json['write_access'] != false;
  String? get userId => json['user_id']?.toString();

  Map<String, dynamic> get meta =>
      (json['meta'] as Map?)?.cast<String, dynamic>() ?? {};
  Map<String, dynamic> get params =>
      (json['params'] as Map?)?.cast<String, dynamic>() ?? {};

  String get description => '${meta['description'] ?? ''}';
  String get system => '${params['system'] ?? ''}';
  Map<String, dynamic> get capabilities =>
      (meta['capabilities'] as Map?)?.cast<String, dynamic>() ?? {};
  List<String> ids(String key) => [
    for (final v in (meta[key] as List? ?? const [])) '$v',
  ];

  /// Knowledge bases attached: (id, name).
  List<(String, String)> get knowledge => [
    for (final k in (meta['knowledge'] as List? ?? const []).whereType<Map>())
      ('${k['id'] ?? k['collection_name'] ?? ''}', '${k['name'] ?? ''}'),
  ];
}

/// Abilities that only Open WebUI 0.14.1 and later know.
const owui0141Capabilities = {'audio_input', 'video_input'};

/// The abilities the web lets a model have, with what they mean.
const modelCapabilities = <String, String>{
  'vision': 'Can look at images',
  // Open WebUI 0.14.1: audio and video files go to the model as they are
  // (no transcript) when every chosen model takes them.
  'audio_input': 'Can listen to audio',
  'video_input': 'Can watch video',
  'file_upload': 'Accepts files',
  'web_search': 'Can search the web',
  'image_generation': 'Can make images',
  // Open WebUI 0.13.4, shown when the admin turned video generation on.
  'video_generation': 'Can make videos',
  'code_interpreter': 'Can run code',
  'terminal': 'Can use the terminal',
  'citations': 'Shows sources',
  'status_updates': 'Shows what it\'s doing',
  'memory': 'Uses memories',
  'builtin_tools': 'Uses built-in tools',
  'usage': 'Reports token use',
};

/// The web's Built-in Tools, each with the server feature it needs:
/// (meta.builtinTools key, label, features key or null).
const builtinToolList = <(String, String, String?)>[
  ('time', 'Time & Calculation', null),
  ('user_input', 'Ask User', null),
  ('memory', 'Memory', 'enable_memories'),
  ('chats', 'Chat History', null),
  ('notes', 'Notes', 'enable_notes'),
  ('knowledge', 'Knowledge Base', null),
  ('files', 'Files', null),
  ('channels', 'Channels', 'enable_channels'),
  ('notifications', 'Notifications', 'enable_user_webhooks'),
  ('web_search', 'Web Search', 'enable_web_search'),
  ('image_generation', 'Image Generation', 'enable_image_generation'),
  // Open WebUI 0.13.4.
  ('video_generation', 'Video Generation', 'enable_video_generation'),
  ('code_interpreter', 'Code Interpreter', 'enable_code_interpreter'),
  ('tasks', 'Task Management', null),
  ('automations', 'Automations', 'enable_automations'),
  ('calendar', 'Calendar', 'enable_calendar'),
  ('subagents', 'Sub-agents', 'enable_subagents'),
  ('skills', 'Skills', null),
  // Open WebUI 0.13: the model may write a private Python tool for you.
  ('tools', 'Tool Creation', 'enable_tools'),
  // Open WebUI 0.13.4: interactive charts, diagrams and calculators in the
  // chat. Off unless switched on for the model ([optInBuiltinTools]).
  ('visualizations', 'Visualizations', '?enable_video_generation'),
];

/// Built-in tools that are off until switched on (the rest are on until
/// switched off), as the web reads them.
const optInBuiltinTools = {'visualizations'};

/// Whether built-in tool [key] is on in a model's `meta.builtinTools`.
bool builtinToolOn(Map builtin, String key) => optInBuiltinTools.contains(key)
    ? builtin[key] == true
    : builtin[key] != false;

/// Whether the server offers a built-in tool that needs [feature]: null is
/// always; '?name' only asks that the server knows the feature (a 0.13.4
/// server sends it even when off), else it must be on.
bool builtinToolOffered(String? feature, Map features) => feature == null
    ? true
    : feature.startsWith('?')
    ? features.containsKey(feature.substring(1))
    : features[feature] == true;

/// The abilities a new model starts with, as on the web.
const defaultModelCapabilities = [
  'vision',
  'file_upload',
  'web_search',
  'image_generation',
  'code_interpreter',
  'citations',
  'status_updates',
  'builtin_tools',
];

/// Everyone may use it: what the web gives a base model when an admin first
/// changes it, so it doesn't turn private.
const publicModelGrants = [
  {'principal_type': 'user', 'principal_id': '*', 'permission': 'read'},
];

class ModelsApi {
  ModelsApi(this.client);
  final OpenWebUiClient client;

  static const _base = '/api/v1/models';

  Future<List<WorkspaceModel>> list() async {
    final out = <WorkspaceModel>[];
    for (var page = 1; page < 20; page++) {
      final res = await client.send(
        'GET',
        '$_base/list',
        query: {'page': '$page'},
      ) as Map;
      final items = (res['items'] as List? ?? const []).whereType<Map>();
      out.addAll(items.map((m) => WorkspaceModel(m.cast<String, dynamic>())));
      if (items.isEmpty || out.length >= ((res['total'] as num?) ?? 0)) break;
    }
    return out;
  }

  Future<WorkspaceModel> get(String id) async => WorkspaceModel(
    ((await client.send('GET', '$_base/model', query: {'id': id})) as Map)
        .cast<String, dynamic>(),
  );

  Future<void> save(Map<String, dynamic> form, {required bool create}) =>
      client.send(
        'POST',
        create ? '$_base/create' : '$_base/model/update',
        body: form,
      );

  /// Admin: the saved changes to connection models (records whose id is
  /// the connection model's own), including switched-off ones.
  Future<List<WorkspaceModel>> baseRecords() async => [
    for (final m
        in (await client.send('GET', '$_base/base') as List? ?? const [])
            .whereType<Map>())
      WorkspaceModel(m.cast<String, dynamic>()),
  ];

  Future<void> import(List<dynamic> models) =>
      client.send('POST', '$_base/import', body: {'models': models});

  /// Admin: default models, models pinned for everyone and the list order.
  Future<Map<String, dynamic>> config() async =>
      ((await client.send('GET', '/api/v1/configs/models')) as Map)
          .cast<String, dynamic>();

  Future<void> saveConfig(Map<String, dynamic> config) =>
      client.send('POST', '/api/v1/configs/models', body: config);

  Future<void> toggle(String id) =>
      client.send('POST', '$_base/model/toggle', query: {'id': id});

  Future<void> delete(String id) =>
      client.send('POST', '$_base/model/delete', body: {'id': id});

  /// Admin: deletes every saved model, custom and connection changes alike.
  Future<void> deleteAll() => client.send('DELETE', '$_base/delete/all');

  /// Switches [models] on or off, or hides or shows them, as the web's
  /// Actions menu does (only those not already so).
  Future<int> setAll(
    Iterable<WorkspaceModel> models, {
    bool? active,
    bool? hidden,
  }) async {
    var changed = 0;
    for (final m in models.where((m) => m.writable)) {
      // Hidden first: saving the model sends its old on/off back too.
      if (hidden != null && (m.meta['hidden'] == true) != hidden) {
        await save({
          ...m.json,
          'meta': {...m.meta, 'hidden': hidden},
        }, create: false);
        changed++;
      }
      if (active != null && m.active != active) {
        await toggle(m.id);
        changed++;
      }
    }
    return changed;
  }
}

/// A model id from its name, as the web makes one.
String modelIdFrom(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), '-')
    .replaceAll(RegExp(r'[^a-z0-9._-]'), '');
