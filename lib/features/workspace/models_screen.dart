import '../../core/api/server_version.dart';
import '../comments/comments.dart' show CommentsButton;

import 'dart:convert';

import '../../core/widgets/empty_state.dart';

import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/session.dart';
import '../../core/theme.dart';
import '../admin/admin_api.dart' show AdminApi, ServerFunction;
import '../chat/advanced_params.dart';
import '../chat/model_controls.dart';
import '../chat/chat_controller.dart';
import 'knowledge_screen.dart' show knowledgeListProvider;
import 'access_editor.dart' show ItemMenu, readGrants, writeGrants;
import 'models_api.dart';
import '../chat/model_pins.dart'
    show modelLink, pinnedModelsProvider, togglePinnedModel;
import 'owner_filter.dart';
import '../settings/audio_settings.dart' show ttsVoicesProvider;
import '../voice/voice_avatar.dart';
import 'model_translations.dart';
import 'provider_details.dart';
import '../terminal/terminal_screen.dart' show terminalServersProvider;
import '../../core/i18n/app_strings.dart';

final modelsApiProvider = Provider<ModelsApi>(
  (ref) => ModelsApi(ref.watch(clientProvider)),
);

final workspaceModelsProvider = FutureProvider<List<WorkspaceModel>>(
  (ref) => ref.watch(modelsApiProvider).list(),
);

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr(text))));

/// The server's filters and actions a model can use (everyone may list
/// them, as the web's model editor does).
final modelFunctionsProvider = FutureProvider.autoDispose<List<ServerFunction>>(
  (ref) async {
    try {
      return await AdminApi(ref.watch(clientProvider)).functions();
    } catch (_) {
      return const [];
    }
  },
);

/// The workspace's own models.
class ModelsScreen extends ConsumerWidget {
  const ModelsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(workspaceModelsProvider);
    final muted = context.nexus.muted;
    Future<void> edit([WorkspaceModel? m]) async {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => ModelEditor(model: m)),
      );
      ref.invalidate(workspaceModelsProvider);
      ref.invalidate(modelsProvider);
    }

    return Scaffold(
      appBar: AppBar(
        title: const T('Models'),
        actions: [
          const OwnerFilterButton(),
          PopupMenuButton<String>(
            tooltip: tr('Actions'),
            onSelected: (v) async {
              final items = list.value;
              if (items == null) return;
              final mine = ownerFiltered(ref, items, (m) => m.userId);
              try {
                await ref
                    .read(modelsApiProvider)
                    .setAll(
                      mine,
                      active: v == 'on' ? true : (v == 'off' ? false : null),
                      hidden: v == 'hide' ? true : (v == 'show' ? false : null),
                    );
                if (context.mounted && v == 'hide') {
                  _say(context, 'All models are now hidden');
                }
              } catch (e) {
                if (context.mounted) _say(context, '$e');
              }
              ref.invalidate(workspaceModelsProvider);
              ref.invalidate(modelsProvider);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'on', child: T('Enable All')),
              PopupMenuItem(value: 'off', child: T('Disable All')),
              PopupMenuItem(value: 'show', child: T('Show All')),
              PopupMenuItem(value: 'hide', child: T('Hide All')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: tr('New model'),
        onPressed: edit,
        child: const Icon(Icons.add),
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.refresh(workspaceModelsProvider.future),
        child: list.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ListView(
            children: [
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Couldn\'t load models.\n$e'),
              ),
            ],
          ),
          data: (items) => ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              if (items.isEmpty)
                const EmptyState(
                  icon: Icons.auto_awesome_outlined,
                  title: 'No custom models yet',
                  message:
                      'Tap + to give a model its own instructions, knowledge '
                      'and tools.',
                ),
              for (final m in ownerFiltered(ref, items, (m) => m.userId))
                ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.auto_awesome_outlined),
                  ),
                  title: Text(m.name),
                  subtitle: Text(
                    m.description.isNotEmpty
                        ? m.description
                        : (m.baseModelId ?? m.id),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: muted),
                  ),
                  onTap: () => edit(m),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _WorkspaceModelMenu(model: m),
                      Switch(
                        value: m.active,
                        onChanged: m.writable
                            ? (_) async {
                                try {
                                  await ref
                                      .read(modelsApiProvider)
                                      .toggle(m.id);
                                } catch (e) {
                                  if (context.mounted) _say(context, '$e');
                                }
                                ref.invalidate(workspaceModelsProvider);
                                ref.invalidate(modelsProvider);
                              }
                            : null,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class ModelEditor extends ConsumerStatefulWidget {
  const ModelEditor({
    super.key,
    this.model,
    this.copyOf,
    this.connectionModel = false,
    this.saved = true,
  });
  final WorkspaceModel? model;

  /// Starts a new model as a copy of this one.
  final WorkspaceModel? copyOf;

  /// Admin: [model] is a model from a connection, changed in place (no base
  /// model). [saved] says whether the server already keeps changes for it.
  final bool connectionModel;
  final bool saved;

  @override
  ConsumerState<ModelEditor> createState() => _ModelEditorState();
}

class _ModelEditorState extends ConsumerState<ModelEditor> {
  WorkspaceModel? _m;
  bool _loading = true;
  bool _busy = false;
  final _name = TextEditingController();
  final _id = TextEditingController();
  final _description = TextEditingController();
  final _system = TextEditingController();
  String? _base;
  Map<String, dynamic> _caps = {};

  /// Built-in tools switched off for this model (meta.builtinTools).
  Map<String, dynamic> _builtin = {};

  /// Models it may hand work to (Open WebUI 0.13, meta.subagents).
  List<String> _subagents = [];
  Set<String> _knowledge = {};
  Set<String> _tools = {};
  Set<String> _skills = {};
  Set<String> _filters = {};
  Set<String> _defaultFilters = {};
  Set<String> _actions = {};
  Map<String, dynamic> _params = {};

  /// Model controls, kept apart from the parameters while editing.
  List<ModelControl> _controls = [];

  /// meta.tts.voice and meta.terminalId; empty for none.
  String _voice = '';
  String _terminal = '';

  /// meta.i18n: the name and description in other languages, and the
  /// language being edited ('' for none).
  Map<String, dynamic> _i18n = {};
  String _locale = '';
  final _locName = TextEditingController();
  final _locDescription = TextEditingController();

  /// meta.voice_avatar: the 3D avatar its voice calls show.
  VoiceAvatarConfig? _avatarConfig;

  /// The model's starter prompts; null uses the server's defaults.
  List<Map<String, dynamic>>? _suggestions;
  bool _idEdited = false;

  /// meta.profile_image_url: a data URL once you pick a photo.
  String? _image;

  bool get _isNew => widget.model == null;
  bool get _connection => widget.connectionModel;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!_isNew) {
      try {
        _m = await ref.read(modelsApiProvider).get(widget.model!.id);
      } catch (_) {
        _m = widget.model;
      }
      final m = _m!;
      _name.text = m.name;
      _id.text = m.id;
      _description.text = m.description;
      _system.text = m.system;
      _base = m.baseModelId;
      _caps = {...m.capabilities};
      _builtin = {
        ...?(m.meta['builtinTools'] as Map?)?.cast<String, dynamic>(),
      };
      _subagents = [
        for (final id
            in (m.meta['subagents'] as Map?)?['model_ids'] as List? ?? const [])
          '$id',
      ];
      _knowledge = {for (final k in m.knowledge) k.$1};
      _tools = m.ids('toolIds').toSet();
      _skills = m.ids('skillIds').toSet();
      _filters = m.ids('filterIds').toSet();
      _defaultFilters = m.ids('defaultFilterIds').toSet();
      _actions = m.ids('actionIds').toSet();
      _params = {...m.params}..remove('system');
      _controls = readModelControls(_params.remove('model_controls'));
      _suggestions = readSuggestions(m.meta['suggestion_prompts']);
      _image = m.meta['profile_image_url'] as String?;
      _voice = '${(m.meta['tts'] as Map?)?['voice'] ?? ''}';
      _terminal = machineIdOf(m.meta, 'machineId') ?? '';
      _avatarConfig = VoiceAvatarConfig.fromMeta(m.meta);
      _i18n = {...?(m.meta['i18n'] as Map?)?.cast<String, dynamic>()};
    } else if (widget.copyOf case final c?) {
      _name.text = '${c.name} (copy)';
      _id.text = modelIdFrom(_name.text);
      _description.text = c.description;
      _system.text = c.system;
      _base = c.baseModelId ?? c.id;
      _caps = {...c.capabilities};
      _builtin = {
        ...?(c.meta['builtinTools'] as Map?)?.cast<String, dynamic>(),
      };
      _subagents = [
        for (final id
            in (c.meta['subagents'] as Map?)?['model_ids'] as List? ?? const [])
          '$id',
      ];
      _knowledge = {for (final k in c.knowledge) k.$1};
      _tools = c.ids('toolIds').toSet();
      _skills = c.ids('skillIds').toSet();
      _filters = c.ids('filterIds').toSet();
      _defaultFilters = c.ids('defaultFilterIds').toSet();
      _actions = c.ids('actionIds').toSet();
      _params = {...c.params}..remove('system');
      _controls = readModelControls(_params.remove('model_controls'));
      _suggestions = readSuggestions(c.meta['suggestion_prompts']);
      _image = c.meta['profile_image_url'] as String?;
      _voice = '${(c.meta['tts'] as Map?)?['voice'] ?? ''}';
      _terminal = machineIdOf(c.meta, 'machineId') ?? '';
      _avatarConfig = VoiceAvatarConfig.fromMeta(c.meta);
      _i18n = {...?(c.meta['i18n'] as Map?)?.cast<String, dynamic>()};
    } else {
      // A new model starts with the abilities the web turns on by default.
      _caps = {for (final k in defaultModelCapabilities) k: true};
    }
    if (mounted) setState(() => _loading = false);
  }

  /// "Preload files" as the web reads it (Open WebUI 0.13.1): unset means
  /// on only with legacy function calling.
  bool get _preloadFiles =>
      _caps['file_context'] as bool? ?? _params['function_calling'] == 'legacy';

  /// The web's Built-in Tools: which of them this model may use, and
  /// (Open WebUI 0.13) the models its sub-agents may run on.
  Widget _builtinTools() {
    final features =
        (ref.watch(serverConfigProvider).value?['features'] as Map?) ??
        const {};
    final tools = [
      for (final (key, label, feature) in builtinToolList)
        if (builtinToolOffered(feature, features) &&
            (key == 'files'
                ? _caps['file_upload'] != false && !_preloadFiles
                : _caps[key] != false))
          (key, label),
    ];
    final on = tools.where((t) => builtinToolOn(_builtin, t.$1)).length;
    final models = ref.watch(nonAgentModelsProvider).value ?? const [];
    final self = _isNew ? modelIdFrom(_id.text.trim()) : _m?.id;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const T('Built-in tools'),
        subtitle: Text(
          on == tools.length ? tr('All allowed') : '$on / ${tools.length}',
        ),
        children: [
          for (final (key, label) in tools) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: T(label),
              value: builtinToolOn(_builtin, key),
              onChanged: (v) => setState(
                () => optInBuiltinTools.contains(key)
                    ? (v ? _builtin[key] = true : _builtin.remove(key))
                    : (v ? _builtin.remove(key) : _builtin[key] = false),
              ),
            ),
            if (key == 'subagents' && _builtin[key] != false)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    T(
                      _subagents.isEmpty
                          ? 'Sub-agents use this same model. Pick others '
                                'to hand research, coding or review to them.'
                          : 'Sub-agents may run on:',
                      style: TextStyle(color: context.nexus.muted),
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final m in models)
                          if (m.id != self)
                            FilterChip(
                              label: Text(m.name),
                              selected: _subagents.contains(m.id),
                              onSelected: (v) => setState(
                                () => v
                                    ? _subagents.add(m.id)
                                    : _subagents.remove(m.id),
                              ),
                            ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  ImageProvider? _avatar() {
    final url = _image ?? '';
    if (url.startsWith('data:image/')) {
      try {
        return MemoryImage(base64Decode(url.substring(url.indexOf(',') + 1)));
      } on FormatException {
        return null;
      }
    }
    if (url.isEmpty || url == '/static/favicon.png') return null;
    final client = ref.read(clientProvider);
    return NetworkImage(
      url.startsWith('http') ? url : client.serverUri(url).toString(),
      headers: client.authHeaders,
    );
  }

  /// Small, as the web shrinks model pictures before saving them.
  Future<void> _pickImage() async {
    final photo = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 250,
      maxHeight: 250,
      imageQuality: 85,
    );
    if (photo == null) return;
    final bytes = await photo.readAsBytes();
    final type = (photo.mimeType ?? 'image/jpeg').contains('png')
        ? 'image/png'
        : 'image/jpeg';
    setState(() => _image = 'data:$type;base64,${base64Encode(bytes)}');
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final id = _isNew ? modelIdFrom(_id.text.trim()) : _m!.id;
    if (name.isEmpty || id.isEmpty || (_base == null && !_connection)) {
      _say(context, 'Name, id and base model are needed');
      return;
    }
    final kbs = ref.read(knowledgeListProvider).value ?? const [];
    final old = _m?.json ?? <String, dynamic>{};
    final source = _m ?? widget.copyOf;
    final meta = {...?source?.meta};
    final params = {
      ..._params,
      if (_controls.isNotEmpty) 'model_controls': writeModelControls(_controls),
    };
    meta['description'] = _description.text.trim();
    _keepTranslation();
    final i18n = prunedTranslations(_i18n);
    if (i18n == null) {
      meta.remove('i18n');
    } else {
      meta['i18n'] = i18n;
    }
    meta['capabilities'] = _caps;
    if (_builtin.isEmpty) {
      meta.remove('builtinTools');
    } else {
      meta['builtinTools'] = _builtin;
    }
    if (_subagents.isEmpty) {
      meta.remove('subagents');
    } else {
      meta['subagents'] = {'model_ids': _subagents};
    }
    meta['toolIds'] = _tools.toList();
    meta['skillIds'] = _skills.toList();
    meta['knowledge'] = [
      for (final id in _knowledge)
        () {
          final k = kbs.where((k) => k.id == id).firstOrNull;
          // Keep how the server stored ones the app can't list.
          final kept = (source?.meta['knowledge'] as List? ?? const [])
              .whereType<Map>()
              .where((m) => m['id'] == id)
              .firstOrNull;
          return kept ??
              {
                'id': id,
                'name': k?.name ?? id,
                'description': k?.description ?? '',
                'type': 'collection',
              };
        }(),
    ];
    meta['suggestion_prompts'] = _suggestions;
    meta['profile_image_url'] = _image ?? '/static/favicon.png';
    // As the web saves them: left out when not set.
    for (final (key, ids) in [
      ('filterIds', _filters),
      ('defaultFilterIds', _defaultFilters),
      ('actionIds', _actions),
    ]) {
      if (ids.isEmpty) {
        meta.remove(key);
      } else {
        meta[key] = ids.toList();
      }
    }
    final tts = {...?(meta['tts'] as Map?)?.cast<String, dynamic>()};
    if (_voice.isEmpty) {
      tts.remove('voice');
    } else {
      tts['voice'] = _voice;
    }
    if (tts.isEmpty) {
      meta.remove('tts');
    } else {
      meta['tts'] = tts;
    }
    if (_avatarConfig != null) {
      meta['voice_avatar'] = _avatarConfig!.toJson();
    } else if (meta.containsKey('voice_avatar')) {
      meta['voice_avatar'] = null;
    }
    // Open WebUI 0.13.5 reads machineId (the web writes it), older
    // servers terminalId: both are kept in step.
    if (_terminal.isEmpty) {
      meta
        ..remove('terminalId')
        ..remove('machineId');
    } else {
      meta
        ..['terminalId'] = _terminal
        ..['machineId'] = _terminal;
    }
    final system = _system.text.trim();
    if (system.isEmpty) {
      params.remove('system');
    } else {
      params['system'] = system;
    }
    setState(() => _busy = true);
    try {
      final create = _isNew || (_connection && !widget.saved);
      await ref.read(modelsApiProvider).save({
        ...old,
        'id': id,
        'name': name,
        'base_model_id': _connection ? null : _base,
        'meta': meta,
        'params': params,
        'is_active': _m?.active ?? true,
        if (_connection && create) 'access_grants': publicModelGrants,
      }, create: create);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        _say(context, '$e');
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(_connection ? 'Reset ${_m!.name}?' : 'Delete ${_m!.name}?'),
        content: Text(
          _connection
              ? 'Your changes to it are removed and it goes back to how its '
                    'connection sends it.'
              : 'This can\'t be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const T('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(_connection ? 'Reset' : 'Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(modelsApiProvider).delete(_m!.id);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) _say(context, '$e');
    }
  }

  Widget _chips(String title, List<(String, String)> all, Set<String> picked) {
    if (all.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(color: context.nexus.muted)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final (id, name) in all)
                FilterChip(
                  label: Text(name),
                  selected: picked.contains(id),
                  onSelected: (on) =>
                      setState(() => on ? picked.add(id) : picked.remove(id)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Filters or actions, as the web's selectors: a global one is always
  /// on (marked Global); a filter people can switch can start switched on
  /// in new chats.
  Widget _functionChips(
    String title,
    String help,
    List<ServerFunction> all,
    Set<String> picked, {
    Set<String>? defaults,
  }) {
    if (all.isEmpty) return const SizedBox.shrink();
    final muted = context.nexus.muted;
    final switchable = [
      for (final f in all)
        if (defaults != null &&
            f.json['meta'] is Map &&
            (f.json['meta'] as Map)['toggle'] == true &&
            (f.global || picked.contains(f.id)))
          f,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(color: muted)),
          Text(help, style: TextStyle(color: muted, fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final f in all)
                FilterChip(
                  label: Text(f.global ? '${f.name} · Global' : f.name),
                  tooltip: f.description.isEmpty ? null : f.description,
                  selected: f.global || picked.contains(f.id),
                  onSelected: f.global
                      ? null
                      : (on) => setState(
                          () => on ? picked.add(f.id) : picked.remove(f.id),
                        ),
                ),
            ],
          ),
          for (final f in switchable)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text('${f.name}: start enabled in new chats'),
              value: defaults!.contains(f.id),
              onChanged: (on) => setState(
                () => on ? defaults.add(f.id) : defaults.remove(f.id),
              ),
            ),
        ],
      ),
    );
  }

  /// The voice its replies are read in (and its calls, without Realtime).
  Widget _voicePicker() {
    final voices = ref.watch(ttsVoicesProvider).value ?? const [];
    if (voices.isEmpty && _voice.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: DropdownButtonFormField<String>(
        initialValue: _voice,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: tr('Speaking voice'),
          helperText: tr('Replies from this model are read aloud in it.'),
        ),
        items: [
          const DropdownMenuItem(value: '', child: T('Default')),
          for (final (id, name) in voices)
            DropdownMenuItem(value: id, child: Text(name)),
          if (_voice.isNotEmpty && !voices.any((v) => v.$1 == _voice))
            DropdownMenuItem(value: _voice, child: Text(_voice)),
        ],
        onChanged: (v) => setState(() => _voice = v ?? ''),
      ),
    );
  }

  /// Puts what's typed for the language being edited into [_i18n].
  void _keepTranslation() {
    if (_locale.isEmpty) return;
    _i18n[_locale] = {
      ...?(_i18n[_locale] as Map?)?.cast<String, dynamic>(),
      'name': _locName.text.trim(),
      'description': _locDescription.text.trim(),
    };
  }

  /// Editing language: the name and description in another language, for
  /// people whose app is in it.
  Widget _translations() {
    final done = {
      for (final e in (prunedTranslations(_i18n) ?? const {}).keys) e,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _locale,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: tr('Editing language'),
            prefixIcon: Icon(Icons.translate),
            helperText: tr('Translate the name and description; * has one.'),
          ),
          items: [
            const DropdownMenuItem(value: '', child: T('Default')),
            for (final (code, title) in editingLanguages)
              DropdownMenuItem(
                value: code,
                child: Text('$title${done.contains(code) ? ' *' : ''}'),
              ),
          ],
          onChanged: (v) => setState(() {
            _keepTranslation();
            _locale = v ?? '';
            final t = (_i18n[_locale] as Map?) ?? const {};
            _locName.text = '${t['name'] ?? ''}';
            _locDescription.text = '${t['description'] ?? ''}';
          }),
        ),
        if (_locale.isNotEmpty) ...[
          TextField(
            controller: _locName,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: tr('Name in this language'),
              hintText: _name.text,
            ),
          ),
          _defaultButtons(_locName, _name),
          TextField(
            controller: _locDescription,
            maxLines: null,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: tr('Description in this language'),
              hintText: _description.text,
            ),
          ),
          _defaultButtons(_locDescription, _description),
        ],
      ],
    );
  }

  /// As the web: Use default clears the translation; Copy default starts
  /// it from the default text.
  Widget _defaultButtons(
    TextEditingController translated,
    TextEditingController fallback,
  ) => Align(
    alignment: Alignment.centerLeft,
    child: translated.text.isNotEmpty
        ? TextButton(
            onPressed: () => setState(translated.clear),
            child: const T('Use default'),
          )
        : fallback.text.trim().isEmpty
        ? const SizedBox(height: 8)
        : TextButton(
            onPressed: () => setState(() => translated.text = fallback.text),
            child: const T('Copy default'),
          ),
  );

  /// The 3D avatar its voice calls show, as the web's Voice avatar.
  Widget _avatarSetting() => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
    leading: const Icon(Icons.face_retouching_natural),
    title: const T('Voice avatar'),
    subtitle: Text(_avatarConfig == null ? 'Default' : 'Custom avatar'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () async {
      final picked = await editVoiceAvatar(
        context,
        ref.read(clientProvider),
        _avatarConfig,
      );
      if (picked != null && mounted) {
        setState(() => _avatarConfig = picked.$1);
      }
    },
  );

  /// The terminal chats with this model start with, as the web's Default
  /// terminal.
  Widget _terminalPicker() {
    final terminals = ref.watch(terminalServersProvider).value ?? const [];
    if (terminals.isEmpty && _terminal.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: DropdownButtonFormField<String>(
        initialValue: _terminal,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: tr('Default terminal'),
          helperText: tr('Chats with this model start with this terminal.'),
        ),
        items: [
          const DropdownMenuItem(value: '', child: T('None')),
          for (final t in terminals)
            DropdownMenuItem(value: t.id, child: Text(t.name)),
          if (_terminal.isNotEmpty && !terminals.any((t) => t.id == _terminal))
            DropdownMenuItem(value: _terminal, child: Text(_terminal)),
        ],
        onChanged: (v) => setState(() => _terminal = v ?? ''),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final models = ref.watch(nonAgentModelsProvider).value ?? const [];
    final kbs = ref.watch(knowledgeListProvider).value ?? const [];
    final tools = ref.watch(toolsProvider).value ?? const [];
    final skills = ref.watch(skillsProvider).value ?? const [];
    final functions = ref.watch(modelFunctionsProvider).value ?? const [];
    final bases = [
      for (final m in models)
        if (m.id != _m?.id) m,
    ];
    final writable = _isNew || (_m?.writable ?? true);
    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'New model' : 'Edit model'),
        actions: [
          if (!_isNew && _m != null)
            CommentsButton(type: 'model', id: _m!.id, title: _m!.name),
          if (!_isNew && (!_connection || widget.saved) && _m != null)
            ItemMenu(
              kind: 'model',
              id: _m!.id,
              name: _m!.name,
              onRestored: () => Navigator.pop(context),
            ),
          if (!_isNew && !_connection)
            IconButton(
              tooltip: tr('Clone'),
              onPressed: _loading
                  ? null
                  : () => Navigator.pushReplacement(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => ModelEditor(copyOf: _m),
                      ),
                    ),
              icon: const Icon(Icons.copy_all_outlined),
            ),
          if (!_isNew && writable && (!_connection || widget.saved))
            IconButton(
              tooltip: _connection ? 'Reset to defaults' : 'Delete',
              onPressed: _busy || _loading ? null : _delete,
              icon: Icon(
                _connection ? Icons.restart_alt : Icons.delete_outline,
              ),
            ),
          if (writable)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton(
                onPressed: _busy || _loading ? null : _save,
                child: Text(_isNew ? 'Create' : 'Save'),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 40),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 28,
                              backgroundImage: _avatar(),
                              child: _avatar() == null
                                  ? const Icon(Icons.smart_toy_outlined)
                                  : null,
                            ),
                            const SizedBox(width: 12),
                            TextButton.icon(
                              icon: const Icon(Icons.photo_outlined),
                              label: const T('Upload profile image'),
                              onPressed: _pickImage,
                            ),
                            if (_image != null &&
                                _image != '/static/favicon.png')
                              IconButton(
                                tooltip: tr('Reset image'),
                                icon: const Icon(Icons.close),
                                onPressed: () => setState(
                                  () => _image = '/static/favicon.png',
                                ),
                              ),
                          ],
                        ),
                      ),
                      TextField(
                        controller: _name,
                        autofocus: _isNew,
                        onChanged: (v) {
                          if (_isNew && !_idEdited) _id.text = modelIdFrom(v);
                        },
                        decoration: InputDecoration(labelText: tr('Name')),
                      ),
                      TextField(
                        controller: _id,
                        enabled: _isNew,
                        onChanged: (_) => _idEdited = true,
                        decoration: InputDecoration(labelText: tr('Id')),
                      ),
                      if (!_connection)
                        DropdownButtonFormField<String>(
                          initialValue: bases.any((m) => m.id == _base)
                              ? _base
                              : null,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: tr('Base model'),
                          ),
                          items: [
                            for (final m in bases)
                              DropdownMenuItem(
                                value: m.id,
                                child: Text(
                                  m.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (v) => setState(() => _base = v),
                        ),
                      TextField(
                        controller: _description,
                        maxLines: null,
                        decoration: InputDecoration(
                          labelText: tr('Description'),
                        ),
                      ),
                      _translations(),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _system,
                        minLines: 4,
                        maxLines: null,
                        decoration: InputDecoration(
                          labelText: tr('System prompt'),
                          alignLabelWithHint: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ),
                ),
                if (ref.watch(sessionProvider).value?.user?['role'] ==
                        'admin' &&
                    writable)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: ProviderDetails(
                      entry: models
                          .where(
                            (m) =>
                                m.id ==
                                (_connection ? _m?.id : (_base ?? _m?.id)),
                          )
                          .firstOrNull
                          ?.raw,
                    ),
                  ),
                _chips('Knowledge', [
                  for (final k in kbs) (k.id, k.name),
                  for (final (id, name)
                      in _m?.knowledge ?? const <(String, String)>[])
                    if (!kbs.any((k) => k.id == id)) (id, name),
                ], _knowledge),
                _chips('Tools', [
                  for (final t in tools) (t.id, t.name),
                ], _tools),
                _chips('Skills', [
                  for (final s in skills) (s.id, s.name),
                ], _skills),
                _functionChips(
                  'Filters',
                  'Process messages before or after the model responds.',
                  functions.where((f) => f.type == 'filter').toList(),
                  _filters,
                  defaults: _defaultFilters,
                ),
                _functionChips(
                  'Actions',
                  'Buttons under its replies.',
                  functions.where((f) => f.type == 'action').toList(),
                  _actions,
                ),
                _voicePicker(),
                _avatarSetting(),
                _terminalPicker(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                  child: T(
                    'Abilities',
                    style: TextStyle(color: context.nexus.muted),
                  ),
                ),
                for (final c in modelCapabilities.entries)
                  if ((c.key != 'video_generation' ||
                          (ref.watch(serverConfigProvider).value?['features']
                                  as Map?)?['enable_video_generation'] ==
                              true) &&
                      (!owui0141Capabilities.contains(c.key) ||
                          isOwui0141(
                            ref.watch(serverConfigProvider).value,
                          ))) ...[
                    SwitchListTile(
                      title: Text(c.value),
                      value: _caps[c.key] == true,
                      onChanged: (on) => setState(() => _caps[c.key] = on),
                    ),
                    // Open WebUI 0.13.1: attached files are no longer put in
                    // the conversation unless this is on (off by default with
                    // native function calling, on with legacy), so a model
                    // without tools needs it to see files.
                    if (c.key == 'file_upload' && _caps['file_upload'] == true)
                      SwitchListTile(
                        title: const T('Preload files'),
                        subtitle: const T(
                          'Put attached files in the conversation, instead of '
                          'the model reading them with its file tools.',
                        ),
                        value: _preloadFiles,
                        onChanged: (on) =>
                            setState(() => _caps['file_context'] = on),
                      ),
                  ],
                if (_caps['builtin_tools'] == true) _builtinTools(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const T('Model parameters'),
                    subtitle: Text(
                      _params.isEmpty
                          ? 'All on default'
                          : '${_params.length} set',
                    ),
                    children: [
                      AdvancedParamsEditor(
                        params: _params,
                        onChanged: (k, v) => setState(
                          () => v == null ? _params.remove(k) : _params[k] = v,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: ModelControlsEditor(
                    value: _controls,
                    onChanged: (v) => setState(() => _controls = v),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: PromptSuggestionsEditor(
                    value: _suggestions,
                    onChanged: (v) => setState(() => _suggestions = v),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Keep in sidebar, copy link and hide or show, as the web's model menu.
class _WorkspaceModelMenu extends ConsumerWidget {
  const _WorkspaceModelMenu({required this.model});
  final WorkspaceModel model;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pinned = ref.watch(pinnedModelsProvider).contains(model.id);
    final hidden = model.meta['hidden'] == true;
    return PopupMenuButton<String>(
      tooltip: tr('More'),
      onSelected: (v) async {
        try {
          switch (v) {
            case 'pin':
              await togglePinnedModel(ref, model.id);
            case 'link':
              await Clipboard.setData(
                ClipboardData(
                  text: modelLink(
                    ref.read(sessionProvider).value?.serverUrl ?? '',
                    model.id,
                  ),
                ),
              );
              if (context.mounted) _say(context, 'Link copied');
            case 'hide':
              await ref.read(modelsApiProvider).save({
                ...model.json,
                'meta': {...model.meta, 'hidden': !hidden},
                if (model.json['access_grants'] is List)
                  'access_grants': writeGrants(
                    readGrants(model.json['access_grants']),
                  ),
              }, create: false);
              ref.invalidate(workspaceModelsProvider);
              ref.invalidate(modelsProvider);
          }
        } catch (e) {
          if (context.mounted) _say(context, '$e');
        }
      },
      itemBuilder: (_) => [
        if (model.writable)
          PopupMenuItem(
            value: 'hide',
            child: Text(hidden ? 'Show Model' : 'Hide Model'),
          ),
        PopupMenuItem(
          value: 'pin',
          child: Text(pinned ? 'Hide from Sidebar' : 'Keep in Sidebar'),
        ),
        const PopupMenuItem(value: 'link', child: T('Copy Link')),
      ],
    );
  }
}

/// Starter prompts as the server keeps them: `{title: [line 1, line 2],
/// content}`.
List<Map<String, dynamic>>? readSuggestions(Object? raw) => raw is! List
    ? null
    : [
        for (final s in raw.whereType<Map>())
          {
            'title': switch (s['title']) {
              final String t => [t, ''],
              final List t => [
                for (final p in t) '$p',
                '',
                '',
              ].take(2).toList(),
              _ => ['', ''],
            },
            'content': '${s['content'] ?? ''}',
          },
      ];

/// The model's prompt suggestions: the server's defaults, or its own list
/// to add to and remove from.
class PromptSuggestionsEditor extends StatelessWidget {
  const PromptSuggestionsEditor({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final List<Map<String, dynamic>>? value;
  final ValueChanged<List<Map<String, dynamic>>?> onChanged;

  Future<Map<String, dynamic>?> _edit(
    BuildContext context, [
    Map<String, dynamic>? s,
  ]) async {
    final title = (s?['title'] as List?) ?? const ['', ''];
    final t1 = TextEditingController(text: '${title[0]}');
    final t2 = TextEditingController(text: '${title[1]}');
    final content = TextEditingController(text: '${s?['content'] ?? ''}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(s == null ? 'Add prompt suggestion' : 'Prompt suggestion'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: t1,
              decoration: InputDecoration(labelText: tr('Title')),
            ),
            TextField(
              controller: t2,
              decoration: InputDecoration(labelText: tr('Subtitle')),
            ),
            TextField(
              controller: content,
              minLines: 2,
              maxLines: 6,
              decoration: InputDecoration(labelText: tr('Prompt')),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const T('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const T('Save'),
          ),
        ],
      ),
    );
    if (ok != true || content.text.trim().isEmpty) return null;
    return {
      'title': [t1.text.trim(), t2.text.trim()],
      'content': content.text.trim(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final list = value;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const T('Prompt suggestions'),
      subtitle: Text(list == null ? 'Default' : 'Custom · ${list.length}'),
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const T('Use default'),
          subtitle: const T("The server's starter prompts"),
          value: list == null,
          onChanged: (on) => onChanged(on ? null : []),
        ),
        if (list != null) ...[
          for (final (i, s) in list.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                [
                  for (final t in s['title'] as List)
                    if ('$t'.isNotEmpty) '$t',
                ].join(' · ').ifEmpty('${s['content']}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${s['content']}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () async {
                final changed = await _edit(context, s);
                if (changed != null) {
                  onChanged([...list]..[i] = changed);
                }
              },
              trailing: IconButton(
                tooltip: tr('Remove prompt suggestion'),
                icon: const Icon(Icons.close),
                onPressed: () => onChanged([...list]..removeAt(i)),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const T('Add prompt suggestion'),
              onPressed: () async {
                final added = await _edit(context);
                if (added != null) onChanged([...list, added]);
              },
            ),
          ),
        ],
      ],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
