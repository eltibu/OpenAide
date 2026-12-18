/// Open WebUI 0.14.1 notes: what links to a page (backlinks), and a page's
/// earlier versions to read and restore.
library;

import 'package:flutter/material.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../../core/i18n/app_strings.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/markdown_style.dart';
import '../library/library_api.dart' show secondsOf;
import 'notes_api.dart';

/// "Note › Page" for a backlink.
String backlinkTitle(Map l) {
  final note = '${l['note_title'] ?? ''}'.trim();
  final page = '${l['page_title'] ?? ''}'.trim();
  final name = note.isEmpty ? 'Untitled' : note;
  return page.isEmpty || page == note ? name : '$name › $page';
}

String _when(Object? t) {
  final s = secondsOf(t);
  if (s <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(s * 1000);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

class NoteBacklinks extends StatelessWidget {
  const NoteBacklinks({
    super.key,
    required this.api,
    required this.id,
    this.pageId,
  });
  final NotesApi api;
  final String id;
  final String? pageId;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Map>>(
    future: api.backlinks(id, pageId: pageId),
    builder: (context, snap) {
      if (snap.hasError) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: Text('${snap.error}'),
        );
      }
      final links = snap.data;
      if (links == null) {
        return const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (links.isEmpty) {
        return const EmptyState(
          icon: Icons.call_received,
          title: 'No links to this page yet',
          message: 'Type [[ in another note to link here.',
        );
      }
      return ListView(
        shrinkWrap: true,
        children: [
          for (final l in links)
            ListTile(
              leading: Icon(l['kind'] == 'embed' ? Icons.input : Icons.link),
              title: Text(backlinkTitle(l)),
              subtitle: '${l['context'] ?? ''}'.trim().isEmpty
                  ? null
                  : Text(
                      '${l['context']}'.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
              onTap: () => Navigator.pop(context, l),
            ),
        ],
      );
    },
  );
}

class NoteVersions extends StatefulWidget {
  const NoteVersions({
    super.key,
    required this.api,
    required this.id,
    required this.pageId,
    this.writable = true,
  });
  final NotesApi api;
  final String id;
  final String pageId;
  final bool writable;

  @override
  State<NoteVersions> createState() => _NoteVersionsState();
}

class _NoteVersionsState extends State<NoteVersions> {
  late final Future<List<Map>> _list = widget.api.history(
    widget.id,
    widget.pageId,
  );

  Future<void> _open(Map h) async {
    final text = await widget.api.historyText(widget.id, '${h['id']}');
    if (!mounted) return;
    final restore = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: Text(_when(h['created_at'])),
            actions: [
              if (widget.writable)
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const T('Restore'),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              MarkdownBlock(data: text, config: nexusMarkdown(context)),
            ],
          ),
        ),
      ),
    );
    if (restore != true) return;
    try {
      await widget.api.restoreHistory(widget.id, '${h['id']}');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const T('Version history')),
    body: FutureBuilder<List<Map>>(
      future: _list,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        final list = snap.data;
        if (list == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (list.isEmpty) {
          return const EmptyState(
            icon: Icons.history,
            title: 'No earlier versions yet',
            message:
                'A version is saved when everyone stops editing a page, '
                'and before it is replaced.',
          );
        }
        return ListView(
          children: [
            for (final h in list)
              ListTile(
                leading: const Icon(Icons.history),
                title: Text(_when(h['created_at'])),
                subtitle: '${h['title'] ?? ''}'.isEmpty
                    ? null
                    : Text('${h['title']}'),
                onTap: () => _open(h),
              ),
          ],
        );
      },
    ),
  );
}
