import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/openwebui_client.dart';
import '../../core/auth/session.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/theme.dart';
import '../../core/widgets/empty_state.dart';

/// A team (Open WebUI 0.14.0): people who share project folders, models
/// and knowledge, public or invite-only, with subteams.
class Team {
  const Team(this.raw);
  final Map raw;

  String get id => '${raw['id']}';
  String get name => '${raw['name'] ?? ''}';
  String get description => '${raw['description'] ?? ''}'.trim();
  bool get isPrivate => raw['is_private'] != false;
  int get members => (raw['member_count'] as num?)?.toInt() ?? 0;

  /// Your role: owner, member, or null when you aren't in it.
  String? get role => raw['role'] as String?;
  bool get archived => raw['archived_at'] != null;
}

/// What a team page lists: the kinds shared with it, in the web's order.
const teamItemKinds = [
  ('folder', 'Projects', Icons.folder_outlined),
  ('model', 'Models', Icons.auto_awesome_outlined),
  ('knowledge', 'Knowledge', Icons.menu_book_outlined),
  ('prompt', 'Prompts', Icons.short_text),
  ('tool', 'Tools', Icons.build_outlined),
  ('skill', 'Skills', Icons.psychology_outlined),
  ('team', 'Subteams', Icons.groups_outlined),
];

class TeamsApi {
  TeamsApi(this.client);
  final OpenWebUiClient client;
  static const _base = '/api/v1/teams';
  String _id(String id) => '$_base/id/${Uri.encodeComponent(id)}';

  Future<List<Team>> mine() async => [
    for (final t in (await client.send('GET', '$_base/')) as List? ?? const [])
      if (t is Map) Team(t),
  ];

  Future<List<Team>> joinable() async => [
    for (final t
        in (await client.send('GET', '$_base/joinable')) as List? ?? const [])
      if (t is Map) Team(t),
  ];

  Future<Team> create(String name, String description, bool isPrivate) async =>
      Team(
        await client.send(
          'POST',
          '$_base/create',
          body: {
            'name': name,
            if (description.isNotEmpty) 'description': description,
            'is_private': isPrivate,
          },
        ) as Map,
      );

  Future<void> join(String id) => client.send('POST', '${_id(id)}/join');

  Future<void> leave(String id, String me) => client.send(
    'POST',
    '${_id(id)}/members/remove',
    body: {
      'user_ids': [me],
    },
  );

  /// `{id, name, email, role}` of each member.
  Future<List<Map>> members(String id) async {
    final res = await client.send('GET', '${_id(id)}/members');
    return ((res as Map?)?['items'] as List? ?? const [])
        .whereType<Map>()
        .toList();
  }

  /// What is shared with it, by kind (see [teamItemKinds]), plus `pinned`.
  Future<Map> items(String id) async =>
      (await client.send('GET', '${_id(id)}/items')) as Map? ?? const {};
}

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr(text))));

/// Your teams and the public ones you can join.
class TeamsScreen extends ConsumerStatefulWidget {
  const TeamsScreen({super.key});

  @override
  ConsumerState<TeamsScreen> createState() => _TeamsScreenState();
}

class _TeamsScreenState extends ConsumerState<TeamsScreen> {
  late final TeamsApi _api = TeamsApi(ref.read(clientProvider));
  List<Team> _mine = const [];
  List<Team> _joinable = const [];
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
      _mine = await _api.mine();
      _joinable = await _api.joinable().catchError((_) => <Team>[]);
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _create() async {
    final name = TextEditingController();
    final about = TextEditingController();
    var private = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: const T('New team'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: InputDecoration(labelText: tr('Name')),
              ),
              TextField(
                controller: about,
                decoration: InputDecoration(labelText: tr('Description')),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const T('Invite only'),
                subtitle: const T('Off: anyone can find and join it'),
                value: private,
                onChanged: (v) => setD(() => private = v),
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
              child: const T('Create'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    try {
      await _api.create(name.text.trim(), about.text.trim(), private);
    } catch (e) {
      if (mounted) _say(context, '$e');
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final muted = context.nexus.muted;
    Widget tile(Team t, {bool join = false}) => ListTile(
      leading: CircleAvatar(
        child: Text(t.name.isEmpty ? '?' : t.name[0].toUpperCase()),
      ),
      title: Text(t.name),
      subtitle: Text(
        [
          '${t.members} ${t.members == 1 ? tr('member') : tr('members')}',
          if (t.role == 'owner') tr('Owner'),
          if (!t.isPrivate) tr('Public'),
          if (t.description.isNotEmpty) t.description,
        ].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: muted),
      ),
      trailing: join
          ? TextButton(
              onPressed: () async {
                try {
                  await _api.join(t.id);
                } catch (e) {
                  if (context.mounted) _say(context, '$e');
                }
                _load();
              },
              child: const T('Join'),
            )
          : null,
      onTap: join
          ? null
          : () async {
              await Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => TeamScreen(api: _api, team: t),
                ),
              );
              _load();
            },
    );
    return Scaffold(
      appBar: AppBar(
        title: const T('Teams'),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: tr('New team'),
        onPressed: _create,
        child: const Icon(Icons.group_add_outlined),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 88),
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Couldn\'t load teams.\n$_error'),
              )
            else if (!_loading && _mine.isEmpty && _joinable.isEmpty)
              const EmptyState(
                icon: Icons.groups_outlined,
                title: 'No teams yet',
                message: 'Tap + to start one and share projects with it.',
              ),
            for (final t in _mine) tile(t),
            if (_joinable.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                child: T('Teams you can join', style: TextStyle(color: muted)),
              ),
              for (final t in _joinable) tile(t, join: true),
            ],
          ],
        ),
      ),
    );
  }
}

/// One team: what is pinned and shared with it, and its members.
class TeamScreen extends ConsumerStatefulWidget {
  const TeamScreen({super.key, required this.api, required this.team});
  final TeamsApi api;
  final Team team;

  @override
  ConsumerState<TeamScreen> createState() => _TeamScreenState();
}

class _TeamScreenState extends ConsumerState<TeamScreen> {
  Map _items = const {};
  List<Map> _members = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final id = widget.team.id;
    try {
      _items = await widget.api.items(id);
    } catch (_) {
      _items = const {};
    }
    try {
      _members = await widget.api.members(id);
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final muted = context.nexus.muted;
    final t = widget.team;
    final me = '${ref.read(sessionProvider).value?.user?['id'] ?? ''}';
    final pinned = (_items['pinned'] as List? ?? const []).whereType<Map>();
    return Scaffold(
      appBar: AppBar(
        title: Text(t.name),
        actions: [
          if (t.role == 'member')
            TextButton(
              onPressed: () async {
                final navigator = Navigator.of(context);
                try {
                  await widget.api.leave(t.id, me);
                  navigator.pop();
                } catch (e) {
                  if (context.mounted) _say(context, '$e');
                }
              },
              child: const T('Leave'),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                if (t.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Text(t.description),
                  ),
                if (pinned.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: T('Pinned', style: TextStyle(color: muted)),
                  ),
                  for (final p in pinned)
                    ListTile(
                      leading: Icon(
                        teamItemKinds
                                .where((k) => k.$1 == p['type'])
                                .firstOrNull
                                ?.$3 ??
                            Icons.push_pin_outlined,
                      ),
                      title: Text('${p['name'] ?? ''}'),
                    ),
                ],
                for (final (kind, label, icon) in teamItemKinds)
                  if ((_items[kind] as List? ?? const []).isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: T(label, style: TextStyle(color: muted)),
                    ),
                    for (final i in (_items[kind] as List).whereType<Map>())
                      ListTile(
                        leading: Icon(icon),
                        title: Text('${i['name'] ?? ''}'),
                      ),
                  ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(
                    '${tr('Members')} (${_members.length})',
                    style: TextStyle(color: muted),
                  ),
                ),
                for (final m in _members)
                  ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: Text('${m['name'] ?? ''}'),
                    subtitle: Text('${m['email'] ?? ''}'),
                    trailing: m['role'] == 'owner' ? const T('Owner') : null,
                  ),
              ],
            ),
    );
  }
}
