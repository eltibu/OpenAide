import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/session.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/theme.dart';
import '../../core/widgets/empty_state.dart';
import '../chat/chat_controller.dart' show foldersProvider;
import 'tasks_api.dart';

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr(text))));

const _priorities = ['urgent', 'high', 'medium', 'low'];

IconData _statusIcon(String? glyph) => switch (glyph) {
  'backlog' => Icons.circle_outlined,
  'todo' => Icons.radio_button_unchecked,
  'in_progress' => Icons.timelapse,
  'waiting' => Icons.pause_circle_outline,
  'done' => Icons.check_circle,
  'canceled' => Icons.cancel_outlined,
  _ => Icons.circle_outlined,
};

String _priorityName(String? p) =>
    p == null ? 'No priority' : '${p[0].toUpperCase()}${p.substring(1)}';

/// My Tasks (Open WebUI 0.14.0): the folder tasks assigned to you, or
/// that you created, across every project.
class MyTasksScreen extends ConsumerStatefulWidget {
  const MyTasksScreen({super.key});

  @override
  ConsumerState<MyTasksScreen> createState() => _MyTasksScreenState();
}

class _MyTasksScreenState extends ConsumerState<MyTasksScreen> {
  late final TasksApi _api = TasksApi(ref.read(clientProvider));
  bool _created = false;
  bool _showClosed = false;
  List<FolderTask> _items = const [];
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
      _items = await _api.list(assignedToMe: !_created, createdByMe: _created);
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(FolderTask t) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TaskSheet(api: _api, task: t),
    );
    _load();
  }

  Future<void> _new() async {
    final made = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => NewTaskScreen(api: _api)),
    );
    if (made == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final muted = context.nexus.muted;
    final today = DateTime.now();
    final shown = [
      for (final t in _items)
        if (_showClosed || !t.closed) t,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const T('My Tasks'),
        actions: [
          IconButton(
            tooltip: tr(_showClosed ? 'Hide finished' : 'Show finished'),
            icon: Icon(
              _showClosed ? Icons.visibility_off_outlined : Icons.done_all,
            ),
            onPressed: () => setState(() => _showClosed = !_showClosed),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(52),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: false, label: T('Assigned to me')),
                    ButtonSegment(value: true, label: T('Created by me')),
                  ],
                  selected: {_created},
                  onSelectionChanged: (v) {
                    setState(() => _created = v.first);
                    _load();
                  },
                ),
              ),
              if (_loading) const LinearProgressIndicator(minHeight: 2),
            ],
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: tr('New task'),
        onPressed: _new,
        child: const Icon(Icons.add_task),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 88),
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Couldn\'t load tasks.\n$_error'),
              )
            else if (!_loading && shown.isEmpty)
              EmptyState(
                icon: Icons.task_alt,
                title: _created ? 'No tasks you created' : 'Nothing assigned',
                message: 'Tasks live in project folders. Tap + to add one.',
              ),
            for (final t in shown)
              ListTile(
                leading: Icon(_statusIcon(t.statusInfo.glyph)),
                title: Text(
                  t.title,
                  style: t.closed
                      ? TextStyle(
                          color: muted,
                          decoration: TextDecoration.lineThrough,
                        )
                      : null,
                ),
                subtitle: Text(
                  [
                    if (t.folderName != null) t.folderName!,
                    t.statusInfo.name,
                    if (t.priority != null) _priorityName(t.priority),
                    if (t.dueDate != null)
                      '${t.overdue(today) ? 'Overdue' : 'Due'} '
                          '${MaterialLocalizations.of(context).formatShortDate(t.dueDate!)}',
                    if (_created && t.assigneeName != null) t.assigneeName!,
                  ].join(' · '),
                  style: TextStyle(
                    color: t.overdue(today)
                        ? Theme.of(context).colorScheme.error
                        : muted,
                  ),
                ),
                onTap: () => _open(t),
              ),
          ],
        ),
      ),
    );
  }
}

/// One task: its status, priority, due date and assignee to change, and
/// what happened to it.
class TaskSheet extends StatefulWidget {
  const TaskSheet({super.key, required this.api, required this.task});
  final TasksApi api;
  final FolderTask task;

  @override
  State<TaskSheet> createState() => _TaskSheetState();
}

class _TaskSheetState extends State<TaskSheet> {
  late FolderTask _t = widget.task;
  List<Map> _history = const [];
  List<Map> _people = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.api.history(_t.id).then((h) {
      if (mounted) setState(() => _history = h);
    }, onError: (_) {});
    if (_t.writeAccess != false) {
      widget.api.assignees(_t.folderId).then((p) {
        if (mounted) setState(() => _people = p);
      }, onError: (_) {});
    }
  }

  Future<void> _change(Map<String, dynamic> changes) async {
    setState(() => _busy = true);
    try {
      final t = await widget.api.update(_t.id, changes);
      if (mounted) setState(() => _t = t);
    } catch (e) {
      if (mounted) _say(context, '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final muted = context.nexus.muted;
    final canEdit = _t.writeAccess != false && !_busy;
    final l10n = MaterialLocalizations.of(context);
    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (context, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Text(
              '#${_t.number} ${_t.title}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            if (_t.folderName != null)
              Text(_t.folderName!, style: TextStyle(color: muted)),
            const SizedBox(height: 12),
            if (_t.description?.trim().isNotEmpty == true) ...[
              SelectableText(_t.description!.trim()),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PopupMenuButton<String>(
                  enabled: canEdit,
                  onSelected: (s) => _change({'status': s}),
                  itemBuilder: (_) => [
                    for (final s in _t.workflow)
                      PopupMenuItem(
                        value: s.id,
                        child: Row(
                          children: [
                            Icon(_statusIcon(s.glyph), size: 18),
                            const SizedBox(width: 8),
                            Text(s.name),
                          ],
                        ),
                      ),
                  ],
                  child: Chip(
                    avatar: Icon(_statusIcon(_t.statusInfo.glyph), size: 18),
                    label: Text(_t.statusInfo.name),
                  ),
                ),
                PopupMenuButton<String>(
                  enabled: canEdit,
                  onSelected: (p) =>
                      _change({'priority': p.isEmpty ? null : p}),
                  itemBuilder: (_) => [
                    for (final p in ['', ..._priorities])
                      PopupMenuItem(
                        value: p,
                        child: Text(_priorityName(p.isEmpty ? null : p)),
                      ),
                  ],
                  child: Chip(
                    avatar: const Icon(Icons.flag_outlined, size: 18),
                    label: Text(_priorityName(_t.priority)),
                  ),
                ),
                ActionChip(
                  avatar: const Icon(Icons.event_outlined, size: 18),
                  label: Text(
                    _t.dueDate == null
                        ? tr('No due date')
                        : l10n.formatMediumDate(_t.dueDate!),
                  ),
                  onPressed: !canEdit
                      ? null
                      : () async {
                          final now = DateTime.now();
                          final d = await showDatePicker(
                            context: context,
                            initialDate: _t.dueDate ?? now,
                            firstDate: DateTime(now.year - 1),
                            lastDate: DateTime(2100),
                          );
                          if (d != null) _change({'due_date': dueDateText(d)});
                        },
                ),
                if (_t.dueDate != null && canEdit)
                  ActionChip(
                    avatar: const Icon(Icons.event_busy_outlined, size: 18),
                    label: const T('Clear due date'),
                    onPressed: () => _change({'due_date': null}),
                  ),
                PopupMenuButton<String>(
                  enabled: canEdit && _people.isNotEmpty,
                  onSelected: (id) =>
                      _change({'assignee_id': id.isEmpty ? null : id}),
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: '', child: T('Unassigned')),
                    for (final p in _people)
                      PopupMenuItem(
                        value: '${p['id']}',
                        child: Text('${p['name']}'),
                      ),
                  ],
                  child: Chip(
                    avatar: const Icon(Icons.person_outline, size: 18),
                    label: Text(_t.assigneeName ?? tr('Unassigned')),
                  ),
                ),
              ],
            ),
            if (_history.isNotEmpty) ...[
              const SizedBox(height: 20),
              T('History', style: TextStyle(color: muted)),
              for (final h in _history.reversed)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    taskHistoryLine(h),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
            if (canEdit) ...[
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.delete_outline),
                  label: const T('Delete task'),
                  onPressed: () async {
                    final navigator = Navigator.of(context);
                    try {
                      await widget.api.delete(_t.id);
                      navigator.pop();
                    } catch (e) {
                      if (context.mounted) _say(context, '$e');
                    }
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One line of a task's history, such as "Ana: status To do → Done".
String taskHistoryLine(Map h) {
  final who = '${(h['user'] as Map?)?['name'] ?? ''}'.trim();
  final field = '${h['field'] ?? ''}'
      .replaceAll('_id', '')
      .replaceAll('_', ' ');
  final from = h['old_name'] ?? h['old_value'];
  final to = h['new_name'] ?? h['new_value'];
  final change = field == 'created'
      ? 'created it'
      : from == null
      ? '$field ${to ?? ''}'.trim()
      : '$field $from → ${to ?? 'none'}';
  return who.isEmpty ? change : '$who: $change';
}

/// Adding a task to one of your project folders.
class NewTaskScreen extends ConsumerStatefulWidget {
  const NewTaskScreen({super.key, required this.api, this.folderId});
  final TasksApi api;
  final String? folderId;

  @override
  ConsumerState<NewTaskScreen> createState() => _NewTaskScreenState();
}

class _NewTaskScreenState extends ConsumerState<NewTaskScreen> {
  final _title = TextEditingController();
  final _description = TextEditingController();
  late String? _folder = widget.folderId;
  String? _priority;
  DateTime? _due;
  bool _mine = true;
  bool _busy = false;

  Future<void> _save() async {
    if (_folder == null || _title.text.trim().isEmpty) {
      _say(context, 'Pick a folder and give it a title');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.api.create(
        folderId: _folder!,
        title: _title.text.trim(),
        description: _description.text.trim(),
        priority: _priority,
        due: _due,
        assigneeId: _mine
            ? (ref.read(sessionProvider).value?.user?['id'] as String?)
            : null,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        _say(context, '$e');
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final folders = ref.watch(foldersProvider).value ?? const [];
    return Scaffold(
      appBar: AppBar(
        title: const T('New task'),
        actions: [
          TextButton(onPressed: _busy ? null : _save, child: const T('Save')),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            initialValue: _folder,
            decoration: InputDecoration(
              labelText: tr('Folder'),
              border: const OutlineInputBorder(),
            ),
            items: [
              for (final f in folders)
                DropdownMenuItem(value: f.id, child: Text(f.name)),
            ],
            onChanged: (v) => setState(() => _folder = v),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _title,
            autofocus: true,
            decoration: InputDecoration(
              labelText: tr('Title'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _description,
            minLines: 3,
            maxLines: null,
            decoration: InputDecoration(
              labelText: tr('Description'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const T('Assign to me'),
            value: _mine,
            onChanged: (v) => setState(() => _mine = v),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.flag_outlined),
            title: const T('Priority'),
            trailing: DropdownButton<String?>(
              value: _priority,
              items: [
                for (final p in [null, ..._priorities])
                  DropdownMenuItem(value: p, child: Text(_priorityName(p))),
              ],
              onChanged: (v) => setState(() => _priority = v),
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: const T('Due'),
            trailing: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  onPressed: () => setState(
                    () => _due = DateTime.now().add(const Duration(days: 1)),
                  ),
                  child: const T('Tomorrow'),
                ),
                TextButton(
                  onPressed: () async {
                    final now = DateTime.now();
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _due ?? now,
                      firstDate: now.subtract(const Duration(days: 1)),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) setState(() => _due = d);
                  },
                  child: Text(
                    _due == null
                        ? tr('Pick a day')
                        : MaterialLocalizations.of(context)
                              .formatMediumDate(_due!),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
