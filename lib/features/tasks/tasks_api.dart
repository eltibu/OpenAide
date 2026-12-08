import '../../core/api/openwebui_client.dart';
import '../notes/notes_api.dart' show fromServerTime;

/// A task in a project folder (Open WebUI 0.14.0): assigned to someone who
/// can edit the folder, with a status from the folder's workflow.
class FolderTask {
  const FolderTask({
    required this.id,
    required this.folderId,
    required this.number,
    required this.title,
    required this.status,
    this.description,
    this.priority,
    this.assigneeId,
    this.assigneeName,
    this.creatorName,
    this.folderName,
    this.dueDate,
    this.statuses = const [],
    this.writeAccess,
    this.chatCount = 0,
    this.updated,
  });

  factory FolderTask.fromJson(Map j) {
    final folder = j['folder'] as Map?;
    return FolderTask(
      id: '${j['id']}',
      folderId: '${j['folder_id'] ?? ''}',
      number: (j['number'] as num?)?.toInt() ?? 0,
      title: '${j['title'] ?? ''}',
      status: '${j['status'] ?? ''}',
      description: j['description'] as String?,
      priority: j['priority'] as String?,
      assigneeId: j['assignee_id'] as String?,
      assigneeName: (j['assignee'] as Map?)?['name'] as String?,
      creatorName: (j['user'] as Map?)?['name'] as String?,
      folderName: folder?['name'] as String?,
      dueDate: DateTime.tryParse('${j['due_date'] ?? ''}'),
      statuses: [
        for (final s in folder?['statuses'] as List? ?? const [])
          if (s is Map) TaskStatus.fromJson(s),
      ],
      writeAccess: j['write_access'] as bool?,
      chatCount: (j['chat_count'] as num?)?.toInt() ?? 0,
      updated: j['updated_at'] is num
          ? fromServerTime(j['updated_at'] as num)
          : null,
    );
  }

  final String id;
  final String folderId;
  final int number;
  final String title;
  final String status;
  final String? description;

  /// urgent, high, medium or low; null for none.
  final String? priority;
  final String? assigneeId;
  final String? assigneeName;
  final String? creatorName;
  final String? folderName;
  final DateTime? dueDate;

  /// The folder's own workflow; empty when it uses the default one.
  final List<TaskStatus> statuses;
  final bool? writeAccess;
  final int chatCount;
  final DateTime? updated;

  /// The statuses this task can move between.
  List<TaskStatus> get workflow =>
      statuses.isEmpty ? TaskStatus.defaults : statuses;

  /// Its status as the folder names it.
  TaskStatus get statusInfo =>
      workflow.where((s) => s.id == status).firstOrNull ??
      TaskStatus(id: status, name: status);

  /// Done or canceled.
  bool get closed => const {'done', 'canceled'}.contains(statusInfo.glyph);

  /// Past its due date and not closed, on [today].
  bool overdue(DateTime today) =>
      !closed &&
      dueDate != null &&
      dueDate!.isBefore(DateTime(today.year, today.month, today.day));
}

/// One step of a folder's workflow. [glyph] is its category: backlog,
/// todo, in_progress, waiting, done or canceled (null for none).
class TaskStatus {
  const TaskStatus({required this.id, required this.name, this.glyph});

  factory TaskStatus.fromJson(Map j) => TaskStatus(
    id: '${j['id']}',
    name: '${j['name'] ?? j['id']}',
    glyph: j['glyph'] as String?,
  );

  final String id;
  final String name;
  final String? glyph;

  /// The workflow of a folder without its own, as the server has it.
  static const defaults = [
    TaskStatus(id: 'backlog', name: 'Backlog', glyph: 'backlog'),
    TaskStatus(id: 'todo', name: 'To do', glyph: 'todo'),
    TaskStatus(id: 'in_progress', name: 'In progress', glyph: 'in_progress'),
    TaskStatus(id: 'done', name: 'Done', glyph: 'done'),
    TaskStatus(id: 'canceled', name: 'Canceled', glyph: 'canceled'),
  ];
}

/// "2026-12-08" for a due date, as the server keeps it.
String dueDateText(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class TasksApi {
  TasksApi(this.client);
  final OpenWebUiClient client;

  static const _base = '/api/v1/tasks';
  String _id(String id) => '$_base/id/${Uri.encodeComponent(id)}';

  /// Tasks across your folders: [assignedToMe], or [createdByMe], or all
  /// you can read; newest change first.
  Future<List<FolderTask>> list({
    bool assignedToMe = false,
    bool createdByMe = false,
    String? folderId,
    String? search,
  }) async {
    final out = <FolderTask>[];
    for (var page = 1; page <= 10; page++) {
      final res = await client.send(
        'GET',
        '$_base/',
        query: {
          if (assignedToMe) 'assigned_to_me': 'true',
          if (createdByMe) 'created_by_me': 'true',
          'folder_id': ?folderId,
          if (search != null && search.trim().isNotEmpty)
            'search': search.trim(),
          'page': '$page',
        },
      ) as Map;
      out.addAll(
        (res['tasks'] as List? ?? const []).whereType<Map>().map(
          FolderTask.fromJson,
        ),
      );
      if (res['has_more'] != true) break;
    }
    return out;
  }

  Future<FolderTask> get(String id) async =>
      FolderTask.fromJson(await client.send('GET', _id(id)) as Map);

  Future<FolderTask> create({
    required String folderId,
    required String title,
    String? description,
    String? assigneeId,
    String? priority,
    DateTime? due,
  }) async => FolderTask.fromJson(
    await client.send(
      'POST',
      '$_base/create',
      body: {
        'folder_id': folderId,
        'title': title,
        if (description != null && description.isNotEmpty)
          'description': description,
        'assignee_id': ?assigneeId,
        'priority': ?priority,
        if (due != null) 'due_date': dueDateText(due),
      },
    ) as Map,
  );

  /// Changes only what [changes] holds; a null value clears it.
  Future<FolderTask> update(String id, Map<String, dynamic> changes) async =>
      FolderTask.fromJson(
        await client.send('POST', '${_id(id)}/update', body: changes) as Map,
      );

  Future<void> delete(String id) => client.send('DELETE', '${_id(id)}/delete');

  /// Who a task in [folderId] can be assigned to: `{id, name}`.
  Future<List<Map>> assignees(String folderId) async {
    final res = await client.send(
      'GET',
      '$_base/assignees',
      query: {'folder_id': folderId},
    );
    return (res as List? ?? const []).whereType<Map>().toList();
  }

  /// What happened to it: `{field, old_name/old_value, new_name/new_value,
  /// user: {name}, created_at}`, oldest first.
  Future<List<Map>> history(String id) async =>
      ((await client.send('GET', '${_id(id)}/history')) as List? ?? const [])
          .whereType<Map>()
          .toList();
}
