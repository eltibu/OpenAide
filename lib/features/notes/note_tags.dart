/// A note's tags and folder (Open WebUI 0.13.5): notes share colored tags
/// with chats, and a note can be kept in a sidebar folder, where it takes
/// the folder's read or edit access.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/session.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/models/chat.dart' show Folder;
import '../chat/chat_controller.dart' show foldersProvider;
import '../chat/folder_board.dart' show folderColors;
import 'notes_api.dart';

/// The tags sheet of note [id]: its tags, each with a color, a field to
/// add one (with your other tags as suggestions), and remove.
Future<void> editNoteTags(BuildContext context, String id) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _NoteTagsSheet(id: id),
    );

class _NoteTagsSheet extends ConsumerStatefulWidget {
  const _NoteTagsSheet({required this.id});
  final String id;

  @override
  ConsumerState<_NoteTagsSheet> createState() => _NoteTagsSheetState();
}

class _NoteTagsSheetState extends ConsumerState<_NoteTagsSheet> {
  final _field = TextEditingController();
  List<NoteTag>? _tags;
  List<NoteTag> _known = const [];
  Object? _error;
  bool _busy = false;

  NotesApi get _api => NotesApi(ref.read(clientProvider));

  @override
  void initState() {
    super.initState();
    _run(() => _api.tags(widget.id));
    _api.allTags().then((t) {
      if (mounted) setState(() => _known = t);
    });
  }

  Future<void> _run(Future<List<NoteTag>> Function() step) async {
    setState(() => _busy = true);
    try {
      _tags = await step();
      _error = null;
    } catch (e) {
      _error = e;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _add(String name) async {
    final n = name.trim();
    if (n.isEmpty || n.toLowerCase() == 'none') return;
    _field.clear();
    await _run(() => _api.addTag(widget.id, n));
  }

  Future<void> _color(NoteTag t) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (d) => SimpleDialog(
        title: Text(t.name),
        children: [
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              for (final MapEntry(:key, :value) in folderColors.entries)
                IconButton(
                  tooltip: tr(key),
                  icon: Icon(
                    t.color == key ? Icons.check_circle : Icons.circle,
                    color: value,
                    size: 32,
                  ),
                  onPressed: () => Navigator.pop(d, key),
                ),
            ],
          ),
        ],
      ),
    );
    if (picked == null) return;
    await _run(() => _api.setTagColor(widget.id, t.name, picked));
  }

  @override
  Widget build(BuildContext context) {
    final tags = _tags;
    final mine = {for (final t in tags ?? const <NoteTag>[]) tagIdOf(t.name)};
    final suggestions = [
      for (final t in _known)
        if (!mine.contains(tagIdOf(t.name))) t,
    ];
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            T('Tags', style: Theme.of(context).textTheme.titleMedium),
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('$_error'),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in tags ?? const <NoteTag>[])
                  InputChip(
                    avatar: Icon(
                      Icons.circle,
                      size: 12,
                      color: folderColors[t.color] ?? folderColors['gray'],
                    ),
                    label: Text(t.name),
                    onPressed: _busy ? null : () => _color(t),
                    onDeleted: _busy
                        ? null
                        : () => _run(() => _api.removeTag(widget.id, t.name)),
                  ),
                if (tags != null && tags.isEmpty)
                  T(
                    'No tags yet.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
            TextField(
              controller: _field,
              enabled: !_busy,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: tr('Add a tag'),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.add),
                  onPressed: () => _add(_field.text),
                ),
              ),
              onSubmitted: _add,
            ),
            if (suggestions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in suggestions.take(20))
                    ActionChip(
                      avatar: const Icon(Icons.add, size: 16),
                      label: Text(t.name),
                      onPressed: _busy ? null : () => _add(t.name),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Picks the sidebar folder note [id] is kept in. Returns the folder id
/// ('' for none) once moved, or null when nothing changed.
Future<String?> moveNoteToFolder(
  BuildContext context,
  WidgetRef ref,
  String id, {
  String? current,
}) async {
  final folders = await ref
      .read(foldersProvider.future)
      .catchError((_) => const <Folder>[]);
  if (!context.mounted) return null;
  final picked = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: T('Keep in a folder'),
            subtitle: T(
              "The note gets the folder's read or edit access, so the "
              'people working there can use it too.',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.notes),
            title: T('No folder'),
            trailing: current == null ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(ctx, ''),
          ),
          for (final f in folders)
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(f.name),
              trailing: current == f.id ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, f.id),
            ),
        ],
      ),
    ),
  );
  if (picked == null || picked == (current ?? '')) return null;
  await NotesApi(ref.read(clientProvider))
      .moveToFolder(id, picked.isEmpty ? null : picked);
  return picked;
}
