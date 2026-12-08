import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_strings.dart';
import '../../core/theme.dart';
import 'chat_controller.dart';

/// How far a to-do list is: (finished, total), cancelled items counting
/// as finished, as the web's progress does.
(int, int) todoProgress(List<Map<String, dynamic>> todos) {
  var done = 0;
  for (final t in todos) {
    if (const {'completed', 'cancelled'}.contains('${t['status']}')) done++;
  }
  return (done, todos.length);
}

/// The item being worked on now, or null.
Map<String, dynamic>? currentTodo(List<Map<String, dynamic>> todos) {
  for (final t in todos) {
    if (t['status'] == 'in_progress') return t;
  }
  return null;
}

/// The model's to-dos for this chat (Open WebUI 0.14.0), above the
/// message box: one line with the progress, opening to the whole list.
class TodosBar extends ConsumerStatefulWidget {
  const TodosBar({super.key});

  @override
  ConsumerState<TodosBar> createState() => _TodosBarState();
}

class _TodosBarState extends ConsumerState<TodosBar> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final todos = ref.watch(
      chatControllerProvider.select((s) => s.chat?.todos ?? const []),
    );
    if (todos.isEmpty) return const SizedBox.shrink();
    final muted = context.nexus.muted;
    final (done, total) = todoProgress(todos);
    final now = currentTodo(todos);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _open = !_open),
            child: Row(
              children: [
                Icon(Icons.checklist, size: 16, color: muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    now == null
                        ? '${tr('To-dos')} $done/$total'
                        : '$done/$total · ${now['content']}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium
                        ?.copyWith(color: muted),
                  ),
                ),
                SizedBox(
                  width: 48,
                  child: LinearProgressIndicator(
                    value: total == 0 ? 0 : done / total,
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Icon(
                  _open ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: muted,
                ),
              ],
            ),
          ),
          if (_open)
            for (final t in todos)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      switch ('${t['status']}') {
                        'completed' => Icons.check_circle,
                        'in_progress' => Icons.timelapse,
                        'cancelled' => Icons.cancel_outlined,
                        _ => Icons.radio_button_unchecked,
                      },
                      size: 16,
                      color: muted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${t['content']}',
                        style: TextStyle(
                          decoration:
                              const {
                                'completed',
                                'cancelled',
                              }.contains('${t['status']}')
                              ? TextDecoration.lineThrough
                              : null,
                          color: t['status'] == 'pending' ? null : muted,
                        ),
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
