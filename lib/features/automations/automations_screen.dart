import 'package:flutter/material.dart';

import '../../core/widgets/empty_state.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../core/api/server_version.dart';
import '../../core/auth/session.dart';
import '../workspace/access_editor.dart' show editAccess;
import '../../core/theme.dart';
import '../channels/channels_screen.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_drawer.dart' show channelsProvider;
import '../terminal/terminal_screen.dart' show terminalServersProvider;
import '../../core/models/model_info.dart';
import 'automations_api.dart';
import '../../core/i18n/app_strings.dart';

String _time(BuildContext context, int h, int m) =>
    MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay(hour: h, minute: m));

String _when(BuildContext context, DateTime? t) {
  if (t == null) return 'Not scheduled';
  final l10n = MaterialLocalizations.of(context);
  final now = DateTime.now();
  final time = l10n.formatTimeOfDay(TimeOfDay.fromDateTime(t));
  if (t.year == now.year && t.month == now.month && t.day == now.day) {
    return 'Today at $time';
  }
  return '${l10n.formatMediumDate(t)}, $time';
}

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr(text))));

Future<bool> _confirmDelete(BuildContext context, String name) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Delete "$name"?'),
        content: const T('Its schedule stops. This can\'t be undone.'),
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
    ) ==
    true;

/// The server's automations, native.
class AutomationsScreen extends ConsumerStatefulWidget {
  const AutomationsScreen({super.key});

  @override
  ConsumerState<AutomationsScreen> createState() => _AutomationsScreenState();
}

class _AutomationsScreenState extends ConsumerState<AutomationsScreen> {
  late final AutomationsApi _api = AutomationsApi(ref.read(clientProvider));
  List<Automation> _items = const [];
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _items = await _api.list();
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _push(Widget page) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => page),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final muted = context.nexus.muted;
    return Scaffold(
      appBar: AppBar(
        title: const T('Automations'),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: tr('New automation'),
        onPressed: () => _push(AutomationEditor(api: _api)),
        child: const Icon(Icons.add),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 88),
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Couldn\'t load automations.\n$_error'),
              )
            else if (!_loading && _items.isEmpty)
              const EmptyState(
                icon: Icons.schedule,
                title: 'No automations yet',
                message: 'Tap + to have a model run a prompt on a schedule.',
              ),
            for (final a in _items)
              ListTile(
                contentPadding: const EdgeInsets.only(left: 20, right: 8),
                title: Text(a.name),
                subtitle: Text(
                  [
                    Schedule.parse(a.rrule)
                        .describe((h, m) => _time(context, h, m)),
                    if (a.active) 'Next: ${_when(context, a.nextRun)}',
                    if (a.lastStatus == 'error') 'Last run failed',
                  ].join(' · '),
                  style: TextStyle(color: muted),
                ),
                onTap: () => _push(AutomationDetail(api: _api, id: a.id)),
                trailing: Switch(
                  value: a.active,
                  onChanged: (_) async {
                    try {
                      await _api.toggle(a.id);
                    } catch (e) {
                      if (context.mounted) _say(context, '$e');
                    }
                    _load();
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One automation: what it does, when, and its runs.
class AutomationDetail extends ConsumerStatefulWidget {
  const AutomationDetail({super.key, required this.api, required this.id});
  final AutomationsApi api;
  final String id;

  @override
  ConsumerState<AutomationDetail> createState() => _AutomationDetailState();
}

class _AutomationDetailState extends ConsumerState<AutomationDetail> {
  Automation? _a;
  List<AutomationRun> _runs = const [];
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _a = await widget.api.get(widget.id);
      _runs = await widget.api.runs(widget.id);
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() {});
  }

  Future<void> _do(Future<void> Function() action, [String? done]) async {
    setState(() => _busy = true);
    try {
      await action();
      if (done != null && mounted) _say(context, done);
    } catch (e) {
      if (mounted) _say(context, '$e');
    }
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    final muted = context.nexus.muted;
    final models = ref.watch(nonAgentModelsProvider).value ?? const [];
    final channels = ref.watch(channelsProvider).value ?? const [];
    final terminals = ref.watch(terminalServersProvider).value ?? const [];
    String modelName(String id) =>
        models.where((m) => m.id == id).firstOrNull?.name ?? agentLabel(id);
    return Scaffold(
      appBar: AppBar(
        title: Text(a?.name ?? 'Automation'),
        actions: [
          if (a != null) ...[
            IconButton(
              tooltip: tr('Run now'),
              onPressed: _busy
                  ? null
                  : () => _do(() async {
                      await widget.api.run(a.id);
                      // Give the run a moment to show up.
                      await Future<void>.delayed(const Duration(seconds: 2));
                    }, 'Started'),
              icon: const Icon(Icons.play_arrow),
            ),
            IconButton(
              tooltip: tr('Edit'),
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        AutomationEditor(api: widget.api, automation: a),
                  ),
                );
                _load();
              },
              icon: const Icon(Icons.edit_outlined),
            ),
            // Open WebUI 0.13.5: shared automations. The owner and admins
            // get its grants, so only they see Share.
            if (a.accessGrants != null)
              IconButton(
                tooltip: tr('Share'),
                onPressed: () => editAccess(
                  context,
                  ref,
                  kind: 'automation',
                  id: a.id,
                  name: a.name,
                ),
                icon: const Icon(Icons.group_outlined),
              ),
            IconButton(
              tooltip: tr('Duplicate'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => AutomationEditor(api: widget.api, copyOf: a),
                ),
              ),
              icon: const Icon(Icons.copy_all_outlined),
            ),
            IconButton(
              tooltip: tr('Delete'),
              onPressed: () async {
                if (!await _confirmDelete(context, a.name)) return;
                try {
                  await widget.api.delete(a.id);
                  if (context.mounted) Navigator.pop(context);
                } catch (e) {
                  if (context.mounted) _say(context, '$e');
                }
              },
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ],
      ),
      body: _error != null && a == null
          ? Center(child: Text('Couldn\'t load it.\n$_error'))
          : a == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  SwitchListTile(
                    title: Text(a.active ? 'Active' : 'Paused'),
                    value: a.active,
                    onChanged: _busy
                        ? null
                        : (_) => _do(() => widget.api.toggle(a.id)),
                  ),
                  _Row(
                    'Schedule',
                    [
                      for (final r in [a.rrule, ...a.moreSchedules])
                        if (r.trim().isNotEmpty)
                          Schedule.parse(r)
                              .describe((h, m) => _time(context, h, m)),
                    ].join('\n').ifEmpty('Run by hand only'),
                  ),
                  if (a.active) _Row('Next run', _when(context, a.nextRun)),
                  if (a.expiresAt != null)
                    _Row('Stops', _when(context, a.expiresAt)),
                  _Row('Model', modelName(a.modelId)),
                  _Row(
                    'Sends to',
                    a.channelId != null
                        ? '# ${channels.where((c) => c.id == a.channelId).firstOrNull?.name ?? 'channel'}'
                        : 'A new chat',
                  ),
                  if (a.machine case final machine?)
                    _Row(
                      'Terminal',
                      [
                        terminals
                                .where((t) => t.id == machine['server_id'])
                                .firstOrNull
                                ?.name ??
                            '${machine['server_id']}',
                        ?machine['cwd'] as String?,
                      ].join(' · '),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                    child: T(
                      a.isCode ? 'Python action' : 'Instructions',
                      style: TextStyle(color: muted),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: SelectableText(
                      a.isCode ? '${a.data['code'] ?? ''}' : a.prompt,
                      style: a.isCode
                          ? const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                            )
                          : null,
                    ),
                  ),
                  if (isOwui0135(ref.watch(serverConfigProvider).value) &&
                      a.writeAccess != false)
                    ..._webhook(a, muted),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 4),
                    child: T('Runs', style: TextStyle(color: muted)),
                  ),
                  if (_runs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: T('No runs yet', style: TextStyle(color: muted)),
                    ),
                  for (final r in _runs)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                      ),
                      leading: Icon(
                        switch (r.status) {
                          'success' ||
                          'completed' => Icons.check_circle_outline,
                          'error' => Icons.error_outline,
                          _ => Icons.hourglass_empty,
                        },
                        color: r.status == 'error'
                            ? Theme.of(context).colorScheme.error
                            : null,
                      ),
                      title: Text(_when(context, r.at)),
                      subtitle: Text(
                        r.error?.isNotEmpty == true
                            ? r.error!
                            : r.output?.trim().isNotEmpty == true
                            ? r.output!.trim()
                            : r.status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: r.chatId != null
                          ? Tooltip(
                              message: r.chatId!.startsWith('channel:')
                                  ? 'View channel'
                                  : 'View chat',
                              child: const Icon(Icons.chevron_right),
                            )
                          : null,
                      onTap: r.chatId == null
                          ? null
                          : () => _openRun(r.chatId!),
                    ),
                ],
              ),
            ),
    );
  }
}

extension on _AutomationDetailState {
  /// Open WebUI 0.13.5: another service (a form, say) starts the
  /// automation by calling its secret address, passing its answers in.
  List<Widget> _webhook(Automation a, Color muted) {
    final url = a.webhookUrl(ref.read(clientProvider).baseUrl);
    return [
      SwitchListTile(
        title: const T('Start from another service'),
        subtitle: T(
          'A secret web address that runs it, with what the service sends '
          'as variables.',
          style: TextStyle(color: muted),
        ),
        value: a.webhook != null,
        onChanged: _busy
            ? null
            : (on) => _do(
                () => widget.api.save(a.id, {
                  'name': a.name,
                  'data': {
                    ...a.data,
                    'webhook': on
                        ? {'allow_get': a.webhook?['allow_get'] == true}
                        : null,
                  },
                  'is_active': a.active,
                }),
              ),
      ),
      if (url != null) ...[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SelectableText(
            url,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.copy, size: 18),
                label: const T('Copy address'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: url));
                  if (mounted) _say(context, 'Copied');
                },
              ),
              TextButton.icon(
                icon: const Icon(Icons.refresh, size: 18),
                label: const T('New address'),
                onPressed: _busy
                    ? null
                    : () => _do(
                        () => widget.api.regenerateToken(a.id),
                        'The old address no longer works',
                      ),
              ),
            ],
          ),
        ),
      ] else if (a.webhook != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: T(
            'Only its owner sees the address.',
            style: TextStyle(color: muted),
          ),
        ),
    ];
  }

  /// A run went into a chat, or into a channel ("channel:" and its id), as the
  /// web's View chat / View channel.
  Future<void> _openRun(String id) async {
    final navigator = Navigator.of(context);
    if (!id.startsWith('channel:')) {
      ref.read(chatControllerProvider.notifier).open(id);
      navigator.popUntil((r) => r.isFirst);
      return;
    }
    try {
      final channel = await ref
          .read(channelsApiProvider)
          .get(id.substring('channel:'.length));
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ChannelScreen(channel: channel),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't open the channel: $e")),
        );
      }
    }
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(label, style: TextStyle(color: context.nexus.muted)),
        ),
        Expanded(child: Text(value)),
      ],
    ),
  );
}

/// Creating or changing an automation, with the web UI's choices.
class AutomationEditor extends ConsumerStatefulWidget {
  const AutomationEditor({
    super.key,
    required this.api,
    this.automation,
    this.copyOf,
  });
  final AutomationsApi api;

  /// The automation being changed; null for a new one.
  final Automation? automation;

  /// A new automation starts as a copy of this one.
  final Automation? copyOf;

  @override
  ConsumerState<AutomationEditor> createState() => _AutomationEditorState();
}

class _AutomationEditorState extends ConsumerState<AutomationEditor> {
  late final Automation? _a = widget.automation;

  /// Where the fields start from: the automation, or the one copied.
  late final Automation? _from = _a ?? widget.copyOf;
  late final _name = TextEditingController(
    text: widget.copyOf != null
        ? '${widget.copyOf!.name} (copy)'
        : _a?.name ?? '',
  );
  late final _prompt = TextEditingController(text: _from?.prompt ?? '');
  late final _custom = TextEditingController(text: _schedule.custom);
  late final Schedule _schedule = Schedule.parse(_from?.rrule ?? '');
  late String _model = _from?.modelId ?? '';
  late String _channel = _from?.channelId ?? '';
  late String _folder = _from?.folderId ?? '';
  late String _terminal = _from?.terminalId ?? '';
  late final _cwd = TextEditingController(text: _from?.cwd ?? '');

  /// When it stops running (Open WebUI 0.14.0); null for never.
  late DateTime? _expires = _from?.expiresAt;

  Map<String, dynamic>? get _machine => _terminal.isEmpty
      ? null
      : {
          'server_id': _terminal,
          if (_cwd.text.trim().isNotEmpty) 'cwd': _cwd.text.trim(),
        };
  bool _busy = false;

  /// The coding agents the picked terminal offers (Open WebUI 0.13.3).
  List<ModelInfo> _agents = const [];
  bool get _isAgent => _model.startsWith('agent:');

  @override
  void initState() {
    super.initState();
    if (_terminal.isNotEmpty) _loadAgents();
  }

  Future<void> _loadAgents() async {
    final terminal = _terminal;
    if (terminal.isEmpty) {
      _agents = const [];
      return;
    }
    final agents = await widget.api.agentModels(
      terminal,
      cwd: _cwd.text.trim(),
      automationId: _a?.id,
    );
    // A list for a terminal left meanwhile never replaces the current one.
    if (mounted && terminal == _terminal) setState(() => _agents = agents);
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty ||
        _prompt.text.trim().isEmpty ||
        _model.isEmpty) {
      _say(context, 'Name, instructions and model are needed');
      return;
    }
    if (_isAgent && _terminal.isEmpty) {
      _say(context, 'Select a terminal for the agent');
      return;
    }
    if (_schedule.frequency == 'ONCE' &&
        !_schedule.once.isAfter(DateTime.now())) {
      _say(context, 'Pick a time in the future');
      return;
    }
    _schedule.custom = _custom.text.trim();
    setState(() => _busy = true);
    try {
      await widget.api.save(_a?.id, {
        'name': _name.text.trim(),
        'folder_id': (_channel.isNotEmpty && !_isAgent) || _folder.isEmpty
            ? null
            : _folder,
        'data': {
          // Anything else it carries stays as it was.
          ...?_from?.data,
          'prompt': _prompt.text.trim(),
          'model_id': _model,
          'rrule': _schedule.build(),
          // Agents reply into a chat only.
          'target': _channel.isEmpty || _isAgent
              ? {'type': 'chat'}
              : {'type': 'channel', 'channel_id': _channel},
          // Open WebUI 0.13.5 calls it machine, older servers terminal;
          // each ignores the other name.
          'machine': _machine,
          'terminal': _machine,
        },
        'is_active': _a?.active ?? true,
        'expires_at': _expires == null
            ? null
            : _expires!.microsecondsSinceEpoch * 1000,
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        _say(context, '$e');
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final models = ref.watch(nonAgentModelsProvider).value ?? const [];
    final channels = ref.watch(channelsProvider).value ?? const [];
    final folders = ref.watch(foldersProvider).value ?? const [];
    final terminals = ref.watch(terminalServersProvider).value ?? const [];
    if (_model.isEmpty && models.isNotEmpty) _model = models.first.id;
    final s = _schedule;
    Widget dropdown<V>(
      IconData icon,
      V value,
      List<(V, String)> items,
      ValueChanged<V> onChanged,
    ) => ListTile(
      leading: Icon(icon),
      title: DropdownButtonHideUnderline(
        child: DropdownButton<V>(
          value: items.any((i) => i.$1 == value) ? value : null,
          isExpanded: true,
          onChanged: (v) => setState(() => onChanged(v as V)),
          items: [
            for (final (v, label) in items)
              DropdownMenuItem(
                value: v,
                child: Text(label, overflow: TextOverflow.ellipsis),
              ),
          ],
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(_a == null ? 'New automation' : 'Edit automation'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(_a == null ? 'Create' : 'Save'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: TextField(
              controller: _name,
              autofocus: _a == null,
              style: const TextStyle(fontSize: 20),
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: tr('Automation title'),
                border: InputBorder.none,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: TextField(
              controller: _prompt,
              minLines: 5,
              maxLines: null,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: tr('Instructions'),
                hintText: tr('What the model should do each time'),
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          dropdown<String>(
            Icons.repeat,
            s.frequency,
            const [
              ('ONCE', 'Once'),
              ('HOURLY', 'Hourly'),
              ('DAILY', 'Daily'),
              ('WEEKLY', 'Weekly'),
              ('MONTHLY', 'Monthly'),
              ('CUSTOM', 'Custom rule'),
            ],
            (v) {
              if (v == 'CUSTOM' && _custom.text.isEmpty) {
                _custom.text = s.build();
              }
              s.frequency = v;
            },
          ),
          if (s.frequency == 'ONCE')
            ListTile(
              leading: const SizedBox(),
              title: Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: s.once,
                        firstDate: DateTime.now(),
                        lastDate: DateTime(2100),
                      );
                      if (d != null) {
                        setState(
                          () => s.once = DateTime(
                            d.year,
                            d.month,
                            d.day,
                            s.once.hour,
                            s.once.minute,
                          ),
                        );
                      }
                    },
                    child: Text(
                      MaterialLocalizations.of(context)
                          .formatMediumDate(s.once),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final t = await showTimePicker(
                        context: context,
                        initialTime: TimeOfDay.fromDateTime(s.once),
                      );
                      if (t != null) {
                        setState(
                          () => s.once = DateTime(
                            s.once.year,
                            s.once.month,
                            s.once.day,
                            t.hour,
                            t.minute,
                          ),
                        );
                      }
                    },
                    child: Text(_time(context, s.once.hour, s.once.minute)),
                  ),
                ],
              ),
            ),
          if (s.frequency == 'HOURLY')
            dropdown<int>(Icons.timelapse, s.interval, [
              for (final n in [1, 2, 3, 4, 6, 8, 12])
                (n, n == 1 ? 'Every hour' : 'Every $n hours'),
            ], (v) => s.interval = v),
          if (s.frequency == 'HOURLY')
            dropdown<int>(Icons.more_time, s.minute, [
              for (final m in [0, 5, 10, 15, 20, 30, 45]) (m, 'At minute $m'),
            ], (v) => s.minute = v),
          if (s.frequency == 'WEEKLY')
            Padding(
              padding: const EdgeInsets.fromLTRB(72, 0, 16, 0),
              child: Wrap(
                spacing: 6,
                children: [
                  for (final d in Schedule.weekDays)
                    FilterChip(
                      label: Text(d[0] + d.substring(1).toLowerCase()),
                      selected: s.days.contains(d),
                      onSelected: (on) =>
                          setState(() => on ? s.days.add(d) : s.days.remove(d)),
                    ),
                ],
              ),
            ),
          if (s.frequency == 'MONTHLY')
            dropdown<int>(Icons.event, s.monthDay, [
              for (var d = 1; d <= 31; d++) (d, 'On day $d'),
            ], (v) => s.monthDay = v),
          if (['DAILY', 'WEEKLY', 'MONTHLY'].contains(s.frequency))
            ListTile(
              leading: const Icon(Icons.schedule),
              title: const T('At'),
              trailing: TextButton(
                onPressed: () async {
                  final t = await showTimePicker(
                    context: context,
                    initialTime: TimeOfDay(hour: s.hour, minute: s.minute),
                  );
                  if (t != null) {
                    setState(() {
                      s.hour = t.hour;
                      s.minute = t.minute;
                    });
                  }
                },
                child: Text(_time(context, s.hour, s.minute)),
              ),
            ),
          if (s.frequency == 'CUSTOM')
            Padding(
              padding: const EdgeInsets.fromLTRB(72, 0, 20, 8),
              child: TextField(
                controller: _custom,
                maxLines: null,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: tr('RRULE'),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          if (s.frequency != 'ONCE' &&
              isOwui0140(ref.watch(serverConfigProvider).value))
            ListTile(
              leading: const Icon(Icons.event_busy_outlined),
              title: const T('Stop on'),
              subtitle: _from?.moreSchedules.isNotEmpty == true
                  ? T(
                      'Its other schedules stay as they are.',
                      style: TextStyle(color: context.nexus.muted),
                    )
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate:
                            _expires ??
                            DateTime.now().add(const Duration(days: 30)),
                        firstDate: DateTime.now(),
                        lastDate: DateTime(2100),
                      );
                      if (d != null) {
                        setState(
                          () => _expires = DateTime(
                            d.year,
                            d.month,
                            d.day,
                            23,
                            59,
                          ),
                        );
                      }
                    },
                    child: _expires == null
                        ? const T('Never')
                        : Text(
                            MaterialLocalizations.of(context)
                                .formatMediumDate(_expires!),
                          ),
                  ),
                  if (_expires != null)
                    IconButton(
                      tooltip: tr('Never stop'),
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _expires = null),
                    ),
                ],
              ),
            ),
          const Divider(),
          dropdown<String>(Icons.auto_awesome_outlined, _model, [
            for (final m in models) (m.id, m.name),
            for (final m in _agents) (m.id, '${m.name} · agent'),
            // A saved agent while its terminal's list loads.
            if (_isAgent && !_agents.any((m) => m.id == _model))
              (_model, agentLabel(_model)),
          ], (v) => _model = v),
          if (_isAgent)
            const ListTile(
              leading: Icon(Icons.send_outlined),
              title: T('A new chat'),
              subtitle: T('Agents reply in a chat'),
            )
          else
            dropdown<String>(Icons.send_outlined, _channel, [
              ('', 'A new chat'),
              for (final c in channels) (c.id, '# ${c.name}'),
            ], (v) => _channel = v),
          if (_channel.isEmpty || _isAgent)
            dropdown<String>(Icons.folder_outlined, _folder, [
              ('', 'No folder'),
              for (final f in folders) (f.id, f.name),
            ], (v) => _folder = v),
          if (terminals.isNotEmpty || _terminal.isNotEmpty)
            dropdown<String>(
              Icons.terminal,
              _terminal,
              [('', 'No terminal'), for (final t in terminals) (t.id, t.name)],
              (v) {
                if (v == _terminal) return;
                _terminal = v;
                // The old terminal's agents go at once; the new list follows.
                _agents = const [];
                if (_isAgent) _model = '';
                _loadAgents();
              },
            ),
          if (_terminal.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(72, 0, 20, 8),
              child: TextField(
                controller: _cwd,
                onSubmitted: (_) => _loadAgents(),
                decoration: InputDecoration(
                  labelText: tr('Working folder (optional)'),
                  hintText: tr('Where its commands run'),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
