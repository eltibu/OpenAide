import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/openwebui_client.dart';
import '../../core/auth/session.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/theme.dart';
import '../../core/widgets/empty_state.dart';
import '../automations/automations_api.dart';
import '../automations/automations_screen.dart';
import '../calendar/calendar_screen.dart';
import '../chat/chat_controller.dart';
import '../notes/notes_api.dart' show fromServerTime;
import '../notes/notes_screen.dart';
import '../tasks/my_tasks_screen.dart';
import '../tasks/tasks_api.dart';

/// One thing that happened (Open WebUI 0.14.0 `/api/v1/activity`).
class ActivityItem {
  const ActivityItem(this.raw);
  final Map raw;

  String get type => '${raw['type'] ?? ''}';
  Map get actor => raw['actor'] as Map? ?? const {};
  Map get object => raw['object'] as Map? ?? const {};
  Map? get target => raw['target'] as Map?;
  Map get data => raw['data'] as Map? ?? const {};
  int get count => (raw['count'] as num?)?.toInt() ?? 1;
  DateTime? get at => raw['created_at'] is num
      ? fromServerTime(raw['created_at'] as num)
      : null;

  /// Waiting for you to approve a tool, listed first.
  bool get waiting => type == 'chat.waiting';
}

/// What [object] is called: its title or name.
String activityObjectName(Map object) {
  final name = '${object['title'] ?? object['name'] ?? ''}'.trim();
  if (object['type'] == 'task' && object['number'] != null) {
    return '#${object['number']} $name'.trim();
  }
  return name.isEmpty ? 'Untitled' : name;
}

/// One line for [item], in the web's words: "Ana wrote in Trip plans".
String activityLine(ActivityItem item) {
  final who = '${item.actor['name'] ?? ''}'.trim().isEmpty
      ? 'Someone'
      : '${item.actor['name']}'.trim();
  final what = activityObjectName(item.object);
  final times = item.count > 1 ? ' (${item.count}×)' : '';
  final member = item.data['member'] as Map?;
  final line = switch (item.type) {
    'chat.waiting' => '$what is waiting for your approval',
    'chat.wrote' => '$who wrote in $what',
    'chat.working' => '$who is replying in $what',
    'chat.replied' => '$who replied in $what',
    'chat.failed' => '$who couldn\'t reply in $what',
    'chat.shared' => '$who shared $what',
    'automation.ran' => '$what ran',
    'task.created' => '$who created $what',
    'task.updated' => '$who updated $what',
    'channel.posted' => '$who posted in # $what',
    'channel.pinned' => '$who pinned a message in # $what',
    'channel.added' => '$who added ${member?['name'] ?? 'someone'} to # $what',
    'comment.created' => '$who commented on $what',
    'note.created' => '$who wrote the note $what',
    'calendar.scheduled' => '$who scheduled $what',
    'calendar.answered' =>
      '$who answered $what${item.data['status'] != null ? ': ${item.data['status']}' : ''}',
    'knowledge.created' => '$who made the knowledge base $what',
    'knowledge.file_added' =>
      '$who added ${item.data['file'] ?? 'a file'} to $what',
    'team.added' => '$who added ${member?['name'] ?? 'someone'} to $what',
    _ when item.type.endsWith('.updated') => '$who updated $what',
    _ when item.type.endsWith('.created') => '$who made $what',
    _ => '$who: $what',
  };
  return '$line$times';
}

IconData _icon(String type) => switch (type.split('.').first) {
  'chat' => Icons.chat_bubble_outline,
  'automation' => Icons.schedule,
  'task' => Icons.task_alt,
  'channel' => Icons.tag,
  'comment' => Icons.comment_outlined,
  'note' => Icons.sticky_note_2_outlined,
  'calendar' => Icons.event_outlined,
  'knowledge' => Icons.menu_book_outlined,
  'team' => Icons.groups_outlined,
  _ => Icons.auto_awesome_outlined,
};

/// The kinds the web's Show filter offers.
const activityKinds = [
  ('', 'Everything'),
  ('chats', 'Chats'),
  ('automations', 'Automations'),
  ('tasks', 'Tasks'),
  ('channels', 'Channels'),
  ('comments', 'Comments'),
  ('notes', 'Notes'),
  ('calendar', 'Calendar'),
  ('knowledge', 'Knowledge'),
  ('workspace', 'Workspace'),
  ('teams', 'Teams'),
];

Future<({List<ActivityItem> items, bool moreWaiting})> fetchActivity(
  OpenWebUiClient client, {
  String show = '',
  String actor = '',
  int limit = 50,
}) async {
  final res = await client.send(
    'GET',
    '/api/v1/activity/',
    query: {
      'limit': '$limit',
      if (show.isNotEmpty) 'show': show,
      if (actor.isNotEmpty) 'actor': actor,
    },
  );
  final map = res is Map ? res : const {};
  return (
    items: [
      for (final i in map['items'] as List? ?? const [])
        if (i is Map) ActivityItem(i),
    ],
    moreWaiting: map['more_waiting'] == true,
  );
}

/// Recent activity in the places you can open (Open WebUI 0.14.0), with
/// chats waiting for your approval first.
class ActivityScreen extends ConsumerStatefulWidget {
  const ActivityScreen({super.key});

  @override
  ConsumerState<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends ConsumerState<ActivityScreen> {
  String _show = '';
  String _actor = '';
  List<ActivityItem> _items = const [];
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
      _items = (await fetchActivity(
        ref.read(clientProvider),
        show: _show,
        actor: _actor,
      )).items;
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(ActivityItem item) async {
    final o = item.object;
    final id = '${o['id'] ?? ''}';
    final client = ref.read(clientProvider);
    final navigator = Navigator.of(context);
    Future<void> push(Widget page) =>
        navigator.push(MaterialPageRoute<void>(builder: (_) => page));
    switch (o['type']) {
      case 'chat':
        ref.read(chatControllerProvider.notifier).open(id);
        navigator.popUntil((r) => r.isFirst);
      case 'task':
        final api = TasksApi(client);
        try {
          final t = await api.get(id);
          if (!mounted) return;
          await showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (_) => TaskSheet(api: api, task: t),
          );
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('$e')));
          }
        }
      case 'automation':
        await push(AutomationDetail(api: AutomationsApi(client), id: id));
      case 'note':
        await push(const NotesScreen());
      case 'calendar' || 'event':
        await push(const CalendarScreen());
      default:
        return;
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final muted = context.nexus.muted;
    final l10n = MaterialLocalizations.of(context);
    String when(DateTime? t) {
      if (t == null) return '';
      final now = DateTime.now();
      final time = l10n.formatTimeOfDay(TimeOfDay.fromDateTime(t));
      return t.year == now.year && t.month == now.month && t.day == now.day
          ? time
          : '${l10n.formatShortDate(t)} $time';
    }

    return Scaffold(
      appBar: AppBar(
        title: const T('Activity'),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  for (final (value, label) in const [
                    ('', 'Everyone'),
                    ('me', 'You'),
                    ('people', 'People'),
                    ('agents', 'Agents'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: T(label),
                        selected: _actor == value,
                        onSelected: (_) {
                          setState(() => _actor = value);
                          _load();
                        },
                      ),
                    ),
                  const SizedBox(width: 6),
                  DropdownButton<String>(
                    value: _show,
                    underline: const SizedBox(),
                    items: [
                      for (final (value, label) in activityKinds)
                        DropdownMenuItem(value: value, child: T(label)),
                    ],
                    onChanged: (v) {
                      setState(() => _show = v ?? '');
                      _load();
                    },
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Couldn\'t load activity.\n$_error'),
              )
            else if (!_loading && _items.isEmpty)
              const EmptyState(
                icon: Icons.history,
                title: 'Nothing yet',
                message: 'Replies, tasks, notes and more show up here.',
              ),
            for (final item in _items)
              ListTile(
                leading: Icon(
                  item.waiting ? Icons.front_hand_outlined : _icon(item.type),
                  color: item.waiting
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                title: Text(activityLine(item)),
                subtitle: Text(
                  [
                    if (item.target?['title'] != null &&
                        item.target?['type'] == 'folder')
                      '${item.target!['title']}',
                    when(item.at),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  style: TextStyle(color: muted),
                ),
                onTap: () => _open(item),
              ),
          ],
        ),
      ),
    );
  }
}
