/// Admin > Router models (Open WebUI 0.13.5, which replaces arena models):
/// one model in the picker that hands each question to another model.
/// Each route names a model and when it is used: when the question matches
/// a text pattern, when a small "decisions" model says the question fits a
/// description, or always (a default). The router takes the first route
/// that fits, or picks one of the fitting models at random.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/session.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/theme.dart';
import '../chat/chat_controller.dart'
    show modelsProvider, nonAgentModelsProvider;
import '../workspace/models_api.dart' show modelIdFrom;

const routerModelsPath = '/api/v1/configs/router_models';

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr(text))));

/// One route of a router model: [modelId] answers when [pattern] (a
/// regular expression) matches the question, or when the decisions model
/// finds the question fits [condition]; with neither it is a default.
class RouterRoute {
  const RouterRoute(this.modelId, {this.pattern, this.condition});

  factory RouterRoute.fromJson(Map m) {
    String? text(Object? v) =>
        v is String && v.trim().isNotEmpty ? v.trim() : null;
    return RouterRoute(
      '${m['model_id'] ?? ''}',
      pattern: text(m['pattern']),
      condition: text(m['condition']),
    );
  }

  final String modelId;
  final String? pattern;
  final String? condition;

  /// 'pattern', 'condition' or 'default'.
  String get kind => pattern != null
      ? 'pattern'
      : condition != null
      ? 'condition'
      : 'default';

  Map<String, dynamic> toJson() => {
    'model_id': modelId,
    'pattern': ?pattern,
    'condition': ?condition,
  };
}

/// The routes in the order the server tries them: patterns, then
/// conditions, then defaults.
List<RouterRoute> orderedRoutes(Iterable<RouterRoute> routes) => [
  for (final k in const ['pattern', 'condition', 'default'])
    ...routes.where((r) => r.kind == k),
];

/// A router model as the server keeps it. Conditions need a decisions
/// model, so [decisions] is sent only when a route has one.
Map<String, dynamic> routerModel({
  required String id,
  required String name,
  Map<String, dynamic> meta = const {},
  Map<String, dynamic> config = const {},
  String description = '',
  required List<RouterRoute> routes,
  String strategy = 'first',
  Map<String, dynamic>? decisions,
}) {
  final ordered = orderedRoutes(routes);
  final conditions = ordered.any((r) => r.condition != null);
  return {
    'id': id,
    'name': name,
    'meta': {
      ...meta,
      'description': description.trim().isEmpty ? null : description.trim(),
      'routes': [for (final r in ordered) r.toJson()],
      'strategy': strategy == 'random' ? 'random' : 'first',
    }..remove('access_grants'),
    'config': {...config, 'decisions': conditions ? decisions : null},
  };
}

/// What a router model does, in words.
String routerSummary(Map meta, Map<String, String> names) {
  final routes = [
    for (final r in meta['routes'] as List? ?? const [])
      if (r is Map) RouterRoute.fromJson(r),
  ];
  if (routes.isEmpty) return 'No routes';
  String n(RouterRoute r) => names[r.modelId] ?? r.modelId;
  final parts = [
    for (final r in orderedRoutes(routes))
      switch (r.kind) {
        'pattern' => '/${r.pattern}/ → ${n(r)}',
        'condition' => '"${r.condition}" → ${n(r)}',
        _ => 'else ${n(r)}',
      },
  ];
  return '${meta['strategy'] == 'random' ? 'Random' : 'First match'}: '
      '${parts.join(', ')}';
}

/// The admin list of router models.
class RouterModelsScreen extends ConsumerStatefulWidget {
  const RouterModelsScreen({super.key});

  @override
  ConsumerState<RouterModelsScreen> createState() => _RouterModelsState();
}

class _RouterModelsState extends ConsumerState<RouterModelsScreen> {
  List<Map<String, dynamic>>? _models;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _take(Object? res) {
    _models = [
      for (final m in (res as Map?)?['ROUTER_MODELS'] as List? ?? const [])
        if (m is Map) m.cast<String, dynamic>(),
    ];
  }

  Future<void> _load() async {
    try {
      _take(await ref.read(clientProvider).send('GET', routerModelsPath));
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() {});
  }

  Future<void> _save(List<Map<String, dynamic>> list) async {
    setState(() => _busy = true);
    try {
      _take(
        await ref
            .read(clientProvider)
            .send('POST', routerModelsPath, body: {'ROUTER_MODELS': list}),
      );
      // Router models show up in the model list.
      ref.invalidate(modelsProvider);
    } catch (e) {
      if (mounted) _say(context, '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _edit([int? index]) async {
    final list = [...?_models];
    final model = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => RouterModelEditor(
          model: index == null ? null : list[index],
          taken: {
            for (final (i, m) in list.indexed)
              if (i != index) '${m['id']}',
          },
        ),
      ),
    );
    if (model == null) return;
    if (index == null) {
      list.add(model);
    } else {
      list[index] = model;
    }
    await _save(list);
  }

  Future<void> _delete(int index) async {
    final list = [...?_models];
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${tr('Delete')} ${list[index]['name']}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const T('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const T('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _save(list..removeAt(index));
  }

  @override
  Widget build(BuildContext context) {
    final models = _models;
    final muted = context.nexus.muted;
    final names = <String, String>{
      for (final m in ref.watch(modelsProvider).value ?? const []) m.id: m.name,
    };
    return Scaffold(
      appBar: AppBar(title: const T('Router models')),
      floatingActionButton: models == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : _edit,
              icon: const Icon(Icons.add),
              label: const T('Add router'),
            ),
      body: models == null
          ? Center(
              child: _error != null
                  ? Text("${tr("Couldn't load the settings.")}\n$_error")
                  : const CircularProgressIndicator(),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                if (_busy) const LinearProgressIndicator(minHeight: 2),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: T(
                    'A router is one model in the picker that sends each '
                    'question to another model: by a text pattern, by a '
                    'description of the question, or by default. Arena '
                    'models became random routers.',
                    style: TextStyle(color: muted),
                  ),
                ),
                if (models.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: T('No routers yet.', style: TextStyle(color: muted)),
                  ),
                for (final (i, m) in models.indexed)
                  ListTile(
                    leading: const Icon(Icons.alt_route),
                    title: Text('${m['name']}'),
                    subtitle: Text(
                      routerSummary(m['meta'] as Map? ?? const {}, names),
                      style: TextStyle(color: muted),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: _busy ? null : () => _edit(i),
                    trailing: IconButton(
                      tooltip: tr('Delete'),
                      icon: const Icon(Icons.delete_outline),
                      onPressed: _busy ? null : () => _delete(i),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _RouteRow {
  _RouteRow(RouterRoute r)
    : modelId = r.modelId,
      kind = r.kind,
      text = TextEditingController(text: r.pattern ?? r.condition ?? '');
  String modelId;
  String kind;
  final TextEditingController text;

  RouterRoute get route {
    final t = text.text.trim();
    return switch (kind) {
      'pattern' when t.isNotEmpty => RouterRoute(modelId, pattern: t),
      'condition' when t.isNotEmpty => RouterRoute(modelId, condition: t),
      _ => RouterRoute(modelId),
    };
  }
}

/// Adds or changes one router model.
class RouterModelEditor extends ConsumerStatefulWidget {
  const RouterModelEditor({super.key, this.model, required this.taken});
  final Map<String, dynamic>? model;
  final Set<String> taken;

  @override
  ConsumerState<RouterModelEditor> createState() => _RouterModelEditorState();
}

class _RouterModelEditorState extends ConsumerState<RouterModelEditor> {
  late final Map<String, dynamic> _meta = {
    ...?(widget.model?['meta'] as Map?)?.cast<String, dynamic>(),
  };
  late final Map<String, dynamic> _config = {
    ...?(widget.model?['config'] as Map?)?.cast<String, dynamic>(),
  };
  late final Map<String, dynamic> _decisions = {
    ...?(_config['decisions'] as Map?)?.cast<String, dynamic>(),
  };
  late final _name = TextEditingController(
    text: '${widget.model?['name'] ?? ''}',
  );
  late final _id = TextEditingController(text: '${widget.model?['id'] ?? ''}');
  late final _description = TextEditingController(
    text: '${_meta['description'] ?? ''}',
  );
  late String _strategy = _meta['strategy'] == 'random' ? 'random' : 'first';
  late final List<_RouteRow> _routes = [
    for (final r in _meta['routes'] as List? ?? const [])
      if (r is Map) _RouteRow(RouterRoute.fromJson(r)),
  ];
  late final _apiUrl = TextEditingController(
    text: '${_decisions['api_base_url'] ?? 'https://api.openai.com/v1'}',
  );
  late final _apiKey = TextEditingController(
    text: '${_decisions['api_key'] ?? ''}',
  );
  late final _decider = TextEditingController(
    text: '${_decisions['model'] ?? ''}',
  );
  late double _threshold = (_decisions['threshold'] as num?)?.toDouble() ?? 0.5;
  bool _idEdited = false;

  bool get _isNew => widget.model == null;

  void _done() {
    final name = _name.text.trim();
    final id = _isNew ? modelIdFrom(_id.text.trim()) : '${widget.model!['id']}';
    if (name.isEmpty || id.isEmpty) return _say(context, 'Give it a name');
    if (widget.taken.contains(id)) {
      return _say(
        context,
        'Model name already exists, please choose a different one',
      );
    }
    final routes = [
      for (final r in _routes)
        if (r.modelId.isNotEmpty) r.route,
    ];
    if (routes.isEmpty) return _say(context, 'Add at least one route');
    final conditions = routes.any((r) => r.condition != null);
    if (conditions && _decider.text.trim().isEmpty) {
      return _say(context, 'Routes with a description need a decisions model');
    }
    Navigator.pop(
      context,
      routerModel(
        id: id,
        name: name,
        meta: _meta,
        config: _config,
        description: _description.text,
        routes: routes,
        strategy: _strategy,
        decisions: {
          ..._decisions,
          'api_base_url': _apiUrl.text.trim(),
          'api_key': _apiKey.text.trim(),
          'model': _decider.text.trim(),
          'threshold': _threshold,
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final models = [
      for (final m in ref.watch(nonAgentModelsProvider).value ?? const [])
        // A route can't use another router.
        if (m.raw['owned_by'] != 'router' && m.id != widget.model?['id']) m,
    ];
    final muted = context.nexus.muted;
    final conditions = _routes.any((r) => r.kind == 'condition');
    return Scaffold(
      appBar: AppBar(
        title: T(_isNew ? 'Add router' : 'Edit router'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: _done, child: const T('Done')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _name,
            autofocus: _isNew,
            decoration: InputDecoration(labelText: tr('Name')),
            onChanged: (v) {
              if (_isNew && !_idEdited) _id.text = modelIdFrom(v);
            },
          ),
          TextField(
            controller: _id,
            enabled: _isNew,
            decoration: InputDecoration(labelText: tr('ID')),
            onChanged: (_) => _idEdited = true,
          ),
          TextField(
            controller: _description,
            maxLines: null,
            decoration: InputDecoration(labelText: tr('Description')),
          ),
          const SizedBox(height: 16),
          T('When several routes fit', style: TextStyle(color: muted)),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'first', label: T('First one')),
                ButtonSegment(value: 'random', label: T('Random')),
              ],
              selected: {_strategy},
              onSelectionChanged: (v) => setState(() => _strategy = v.first),
            ),
          ),
          const SizedBox(height: 16),
          T('Routes', style: Theme.of(context).textTheme.titleSmall),
          for (final (i, r) in _routes.indexed)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 6),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButton<String>(
                            isExpanded: true,
                            value: models.any((m) => m.id == r.modelId)
                                ? r.modelId
                                : null,
                            hint: Text(
                              r.modelId.isEmpty ? tr('Model') : r.modelId,
                            ),
                            items: [
                              for (final m in models)
                                DropdownMenuItem(
                                  value: m.id,
                                  child: Text(
                                    m.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (v) =>
                                setState(() => r.modelId = v ?? ''),
                          ),
                        ),
                        IconButton(
                          tooltip: tr('Remove'),
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() => _routes.removeAt(i)),
                        ),
                      ],
                    ),
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 'pattern', label: T('Pattern')),
                        ButtonSegment(
                          value: 'condition',
                          label: T('Description'),
                        ),
                        ButtonSegment(value: 'default', label: T('Default')),
                      ],
                      selected: {r.kind},
                      onSelectionChanged: (v) =>
                          setState(() => r.kind = v.first),
                    ),
                    if (r.kind != 'default')
                      TextField(
                        controller: r.text,
                        maxLines: r.kind == 'condition' ? null : 1,
                        decoration: InputDecoration(
                          labelText: tr(
                            r.kind == 'pattern'
                                ? 'Text pattern (regular expression)'
                                : 'Questions it handles',
                          ),
                          hintText: r.kind == 'pattern'
                              ? r'(?i)\b(code|python|bug)\b'
                              : tr('Coding and programming questions'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const T('Add route'),
              onPressed: () => setState(
                () => _routes.add(
                  _RouteRow(RouterRoute(models.isEmpty ? '' : models.first.id)),
                ),
              ),
            ),
          ),
          T(
            'Patterns are tried first, then descriptions, then defaults.',
            style: TextStyle(color: muted),
          ),
          if (conditions) ...[
            const SizedBox(height: 16),
            T('Decisions model', style: Theme.of(context).textTheme.titleSmall),
            T(
              'A model that reads each question and says which description '
              'fits it.',
              style: TextStyle(color: muted),
            ),
            TextField(
              controller: _apiUrl,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(labelText: tr('API address')),
            ),
            TextField(
              controller: _apiKey,
              obscureText: true,
              decoration: InputDecoration(labelText: tr('API key')),
            ),
            TextField(
              controller: _decider,
              decoration: InputDecoration(labelText: tr('Model')),
            ),
            const SizedBox(height: 8),
            Text(
              '${tr('How sure it must be')}: ${_threshold.toStringAsFixed(2)}',
            ),
            Slider(
              value: _threshold.clamp(0, 1),
              divisions: 20,
              onChanged: (v) => setState(() => _threshold = v),
            ),
          ],
        ],
      ),
    );
  }
}
