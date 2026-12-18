/// Library (Open WebUI 0.14.1): Artifacts and CanvasBoard side by side, as the
/// web's Library in the sidebar (Notes have their own screen).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/auth/session.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/platform_caps.dart';
import '../../core/widgets/empty_state.dart';
import 'canvas_view.dart';
import 'library_api.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, this.artifacts = true, this.canvases = true});

  /// Which tabs the server has turned on.
  final bool artifacts;
  final bool canvases;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  @override
  Widget build(BuildContext context) {
    final tabs = [
      if (widget.artifacts)
        (const Tab(text: 'Artifacts'), const _ArtifactsTab()),
      if (widget.canvases) (const Tab(text: 'Canvas'), const _CanvasesTab()),
    ];
    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        appBar: AppBar(
          title: const T('Library'),
          bottom: tabs.length > 1
              ? TabBar(tabs: [for (final t in tabs) t.$1])
              : null,
        ),
        body: tabs.isEmpty
            ? const EmptyState(
                icon: Icons.collections_bookmark_outlined,
                title: 'The Library is turned off on this server',
              )
            : TabBarView(children: [for (final t in tabs) t.$2]),
      ),
    );
  }
}

Future<String?> _askTitle(BuildContext context, String title, String start) {
  final text = TextEditingController(text: start);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: text,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Title'),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const T('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, text.text.trim()),
          child: const T('Save'),
        ),
      ],
    ),
  );
}

Future<bool> _confirmDelete(BuildContext context, String what) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "$what"?'),
        content: const T('This deletes it for everyone it is shared with.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const T('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const T('Delete'),
          ),
        ],
      ),
    ) ==
    true;

void _say(BuildContext context, Object message) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$message')));

/// A searchable list of one kind of Library item.
abstract class _ListTab<I> extends ConsumerStatefulWidget {
  const _ListTab({super.key});
}

abstract class _ListTabState<I, W extends _ListTab<I>>
    extends ConsumerState<W> {
  final _query = TextEditingController();
  List<I>? _items;
  Object? _error;

  LibraryApi get api => LibraryApi(ref.read(clientProvider));
  Future<List<I>> fetch(String query);

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final items = await fetch(_query.text.trim());
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Widget tile(I item);
  IconData get icon;
  String get emptyTitle;
  String get emptyMessage;
  Widget? get fab => null;

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      floatingActionButton: fab,
      body: RefreshIndicator(
        onRefresh: load,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                controller: _query,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: (_) => load(),
              ),
            ),
            if (_error != null)
              ListTile(
                leading: const Icon(Icons.error_outline),
                title: Text('$_error'),
                trailing: TextButton(onPressed: load, child: const T('Retry')),
              )
            else if (items == null)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (items.isEmpty)
              EmptyState(icon: icon, title: emptyTitle, message: emptyMessage)
            else
              for (final i in items) tile(i),
          ],
        ),
      ),
    );
  }
}

class _ArtifactsTab extends _ListTab<Artifact> {
  const _ArtifactsTab();
  @override
  ConsumerState<_ArtifactsTab> createState() => _ArtifactsTabState();
}

class _ArtifactsTabState extends _ListTabState<Artifact, _ArtifactsTab> {
  @override
  IconData get icon => Icons.web_outlined;
  @override
  String get emptyTitle => 'No saved artifacts';
  @override
  String get emptyMessage =>
      'Ask the assistant to build an interactive page, or Save an HTML '
      'preview, and it is kept here.';

  @override
  Future<List<Artifact>> fetch(String query) async =>
      (await api.artifacts(query: query)).$1;

  @override
  Widget tile(Artifact a) => ListTile(
    leading: const Icon(Icons.web_outlined),
    title: Text(a.title.isEmpty ? 'Untitled' : a.title),
    subtitle: Text(
      [
        if (a.owner.isNotEmpty) a.owner,
        if (a.tools.isNotEmpty) 'uses tools',
      ].join(' · '),
    ),
    onTap: () => openArtifact(context, api, a),
    trailing: PopupMenuButton<String>(
      onSelected: (v) => _act(v, a),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'open', child: T('Open')),
        const PopupMenuItem(value: 'history', child: T('Versions')),
        const PopupMenuItem(value: 'pin', child: T('Pin to sidebar')),
        if (a.writable)
          const PopupMenuItem(value: 'rename', child: T('Rename')),
        if (a.writable)
          const PopupMenuItem(value: 'delete', child: T('Delete')),
      ],
    ),
  );

  Future<void> _act(String action, Artifact a) async {
    try {
      switch (action) {
        case 'open':
          await openArtifact(context, api, a);
        case 'history':
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ArtifactVersions(api: api, artifact: a),
            ),
          );
          await load();
        case 'pin':
          await api.pin('artifact', a.id);
          if (mounted) _say(context, 'Pinned');
        case 'rename':
          final t = await _askTitle(context, 'Rename artifact', a.title);
          if (t == null || t.isEmpty) return;
          await api.renameArtifact(a, t);
          await load();
        case 'delete':
          if (!await _confirmDelete(context, a.title)) return;
          await api.deleteArtifact(a.id);
          await load();
      }
    } catch (e) {
      if (mounted) _say(context, e);
    }
  }
}

/// Opens artifact [a] (or one of its [versionId]s) in an in-app browser,
/// or the device's browser where there is none.
Future<void> openArtifact(
  BuildContext context,
  LibraryApi api,
  Artifact a, {
  String? versionId,
}) async {
  try {
    final view = await api.viewArtifact(a.id, versionId: versionId);
    if (!context.mounted) return;
    if (!PlatformCaps.webView) {
      await launchUrl(view.url, mode: LaunchMode.externalApplication);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ArtifactPage(
          title: a.title,
          url: view.url,
          usesTools: view.usesTools,
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) _say(context, e);
  }
}

class ArtifactPage extends StatefulWidget {
  const ArtifactPage({
    super.key,
    required this.title,
    required this.url,
    this.usesTools = false,
  });
  final String title;
  final Uri url;
  final bool usesTools;

  @override
  State<ArtifactPage> createState() => _ArtifactPageState();
}

class _ArtifactPageState extends State<ArtifactPage> {
  late final _web = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..loadRequest(widget.url);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        IconButton(
          tooltip: 'Reload',
          icon: const Icon(Icons.refresh),
          onPressed: _web.reload,
        ),
      ],
    ),
    body: Column(
      children: [
        if (widget.usesTools)
          const MaterialBanner(
            content: T(
              'This page uses tools with your permission; those parts work '
              'in Open WebUI on the web.',
            ),
            actions: [SizedBox.shrink()],
          ),
        Expanded(child: WebViewWidget(controller: _web)),
      ],
    ),
  );
}

class ArtifactVersions extends StatefulWidget {
  const ArtifactVersions({
    super.key,
    required this.api,
    required this.artifact,
  });
  final LibraryApi api;
  final Artifact artifact;

  @override
  State<ArtifactVersions> createState() => _ArtifactVersionsState();
}

class _ArtifactVersionsState extends State<ArtifactVersions> {
  late Artifact _artifact = widget.artifact;
  late Future<List<Map>> _history = widget.api.artifactHistory(_artifact.id);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Versions of ${_artifact.title}')),
    body: FutureBuilder<List<Map>>(
      future: _history,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        final list = snap.data;
        if (list == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (list.isEmpty) {
          return const EmptyState(
            icon: Icons.history,
            title: 'No earlier versions',
          );
        }
        return ListView(
          children: [
            for (final h in list)
              ListTile(
                leading: Icon(
                  h['id'] == _artifact.versionId
                      ? Icons.radio_button_checked
                      : Icons.history,
                ),
                title: Text(
                  '${h['commit_message'] ?? ''}'.trim().isEmpty
                      ? 'Version'
                      : '${h['commit_message']}',
                ),
                subtitle: Text(
                  [
                    if ((h['user'] as Map?)?['name'] != null)
                      '${(h['user'] as Map)['name']}',
                    _when(secondsOf(h['created_at'])),
                  ].join(' · '),
                ),
                onTap: () => openArtifact(
                  context,
                  widget.api,
                  _artifact,
                  versionId: '${h['id']}',
                ),
                trailing: _artifact.writable && h['id'] != _artifact.versionId
                    ? TextButton(
                        onPressed: () async {
                          try {
                            final a = await widget.api.restoreArtifact(
                              _artifact,
                              '${h['id']}',
                            );
                            setState(() {
                              _artifact = a;
                              _history = widget.api.artifactHistory(a.id);
                            });
                          } catch (e) {
                            if (context.mounted) _say(context, e);
                          }
                        },
                        child: const T('Restore'),
                      )
                    : null,
              ),
          ],
        );
      },
    ),
  );
}

String _when(int seconds) {
  if (seconds <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

class _CanvasesTab extends _ListTab<CanvasBoard> {
  const _CanvasesTab();
  @override
  ConsumerState<_CanvasesTab> createState() => _CanvasesTabState();
}

class _CanvasesTabState extends _ListTabState<CanvasBoard, _CanvasesTab> {
  @override
  IconData get icon => Icons.dashboard_outlined;
  @override
  String get emptyTitle => 'No canvases yet';
  @override
  String get emptyMessage =>
      'A canvas is a shared board of notes, shapes and arrows. Make one with +.';

  @override
  Future<List<CanvasBoard>> fetch(String query) async =>
      (await api.canvases(query: query)).$1;

  @override
  Widget? get fab => FloatingActionButton(
    tooltip: 'New canvas',
    onPressed: () async {
      final t = await _askTitle(context, 'New canvas', 'Untitled canvas');
      if (t == null || t.isEmpty) return;
      try {
        final c = await api.createCanvas(t);
        await load();
        if (mounted) _open(c);
      } catch (e) {
        if (mounted) _say(context, e);
      }
    },
    child: const Icon(Icons.add),
  );

  void _open(CanvasBoard c) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => CanvasScreen(api: api, id: c.id, title: c.title),
    ),
  );

  @override
  Widget tile(CanvasBoard c) => ListTile(
    leading: const Icon(Icons.dashboard_outlined),
    title: Text(c.title.isEmpty ? 'Untitled' : c.title),
    subtitle: c.owner.isEmpty ? null : Text(c.owner),
    onTap: () => _open(c),
    trailing: PopupMenuButton<String>(
      onSelected: (v) => _act(v, c),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'export', child: T('Copy as JSON Canvas')),
        const PopupMenuItem(value: 'pin', child: T('Pin to sidebar')),
        const PopupMenuItem(value: 'rename', child: T('Rename')),
        const PopupMenuItem(value: 'delete', child: T('Delete')),
      ],
    ),
  );

  Future<void> _act(String action, CanvasBoard c) async {
    try {
      switch (action) {
        case 'export':
          final full = await api.canvas(c.id);
          await Clipboard.setData(
            ClipboardData(
              text: const JsonEncoder.withIndent('  ')
                  .convert(full.toJsonCanvas()),
            ),
          );
          if (mounted) _say(context, 'Copied');
        case 'pin':
          await api.pin('canvas', c.id);
          if (mounted) _say(context, 'Pinned');
        case 'rename':
          final t = await _askTitle(context, 'Rename canvas', c.title);
          if (t == null || t.isEmpty) return;
          await api.renameCanvas(c.id, t);
          await load();
        case 'delete':
          if (!await _confirmDelete(context, c.title)) return;
          await api.deleteCanvas(c.id);
          await load();
      }
    } catch (e) {
      if (mounted) _say(context, e);
    }
  }
}
