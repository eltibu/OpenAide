/// Library (Open WebUI 0.14.1): saved artifacts (interactive pages kept with
/// their own saved data and versions), shared canvases (boards of notes,
/// shapes and arrows in JSON Canvas form) and sidebar pins.
library;

import '../../core/api/openwebui_client.dart';

/// One saved artifact, as `/api/v1/artifacts/search` lists it.
class Artifact {
  const Artifact(this.raw);
  final Map raw;

  String get id => '${raw['id']}';
  String get title => '${raw['title'] ?? ''}';
  String? get versionId => raw['version_id'] as String?;
  String? get folderId => raw['folder_id'] as String?;
  bool get writable => raw['write_access'] == true;
  String get owner => '${(raw['user'] as Map?)?['name'] ?? ''}';

  /// The page's files (path, content type, size).
  List<Map> get files => [
    for (final f in ((raw['data'] as Map?)?['files'] as List?) ?? const [])
      if (f is Map) f,
  ];

  /// Tools the page may use with your permission (they need the web app).
  List<String> get tools => [
    for (final t in ((raw['data'] as Map?)?['tools'] as List?) ?? const [])
      t is Map ? '${t['name'] ?? t['id'] ?? ''}' : '$t',
  ];

  /// When it last changed, in seconds (the server counts nanoseconds).
  int get updatedAt => secondsOf(raw['updated_at']);
}

/// One canvas: nodes and edges keyed by id (JSON Canvas).
class CanvasBoard {
  const CanvasBoard(this.raw);
  final Map raw;

  String get id => '${raw['id']}';
  String get title => '${raw['title'] ?? ''}';
  bool get writable => raw['write_access'] == true;
  String get owner => '${(raw['user'] as Map?)?['name'] ?? ''}';
  Map get data => raw['data'] as Map? ?? const {};
  int get updatedAt => secondsOf(raw['updated_at']);

  List<CanvasNode> get nodes => [
    for (final e in ((data['nodes'] as Map?) ?? const {}).entries)
      if (e.value is Map && CanvasNode.from('${e.key}', e.value as Map) != null)
        CanvasNode.from('${e.key}', e.value as Map)!,
  ];

  List<CanvasEdge> get edges => [
    for (final e in ((data['edges'] as Map?) ?? const {}).values)
      if (e is Map && e['fromNode'] != null && e['toNode'] != null)
        CanvasEdge('${e['fromNode']}', '${e['toNode']}', e['label'] as String?),
  ];

  /// The board as a JSON Canvas file (jsoncanvas.org), for other apps.
  Map<String, dynamic> toJsonCanvas() => {
    'nodes': [
      for (final e in ((data['nodes'] as Map?) ?? const {}).entries)
        if (e.value is Map)
          {'id': '${e.key}', ...(e.value as Map).cast<String, dynamic>()},
    ],
    'edges': [
      for (final e in ((data['edges'] as Map?) ?? const {}).entries)
        if (e.value is Map)
          {'id': '${e.key}', ...(e.value as Map).cast<String, dynamic>()},
    ],
  };
}

class CanvasNode {
  const CanvasNode({
    required this.id,
    required this.type,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.text,
    this.color,
    this.strokes = const [],
  });

  /// Null for a node without a place (nothing to draw).
  static CanvasNode? from(String id, Map j) {
    final x = j['x'], y = j['y'];
    if (x is! num || y is! num) return null;
    final type = '${j['type'] ?? 'text'}';
    final raw = j['strokes'] is List ? j['strokes'] as List : [j['points']];
    final strokes = <List<(double, double)>>[
      for (final s in raw)
        if (s is List)
          [
            for (final p in s)
              if (p is List && p.length >= 2 && p[0] is num && p[1] is num)
                (x + (p[0] as num).toDouble(), y + (p[1] as num).toDouble()),
          ],
    ];
    return CanvasNode(
      id: id,
      type: type,
      x: x.toDouble(),
      y: y.toDouble(),
      width: (j['width'] as num?)?.toDouble() ?? 0,
      height: (j['height'] as num?)?.toDouble() ?? 0,
      text: (j['text'] ?? j['label'] ?? j['file'] ?? j['url']) as String?,
      color: j['color'] as String?,
      strokes: strokes,
    );
  }

  final String id;
  final String type;
  final double x;
  final double y;
  final double width;
  final double height;
  final String? text;
  final String? color;
  final List<List<(double, double)>> strokes;

  bool get isDrawing => type == 'drawing' || type == 'line';
  (double, double) get center => (x + width / 2, y + height / 2);
}

class CanvasEdge {
  const CanvasEdge(this.from, this.to, this.label);
  final String from;
  final String to;
  final String? label;
}

/// The server keeps times in nanoseconds (some lists in seconds).
int secondsOf(Object? t) {
  final n = (t as num?)?.toInt() ?? 0;
  if (n > 100000000000000) return n ~/ 1000000000;
  if (n > 100000000000) return n ~/ 1000;
  return n;
}

class LibraryApi {
  LibraryApi(this.client);
  final OpenWebUiClient client;
  static const _artifacts = '/api/v1/artifacts';
  static const _canvases = '/api/v1/canvases';
  static String _id(String id) => Uri.encodeComponent(id);

  /// Artifacts you can open, 60 a page, newest first.
  Future<(List<Artifact>, int)> artifacts({
    String query = '',
    int page = 1,
  }) async {
    final res = await client.send(
      'GET',
      '$_artifacts/search',
      query: {if (query.isNotEmpty) 'query': query, 'page': '$page'},
    ) as Map;
    return (
      [
        for (final a in res['items'] as List? ?? const [])
          if (a is Map) Artifact(a),
      ],
      (res['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<Artifact> artifact(String id) async =>
      Artifact(await client.send('GET', '$_artifacts/${_id(id)}') as Map);

  /// Renames artifact [a] (needs its current version, as the web sends).
  Future<Artifact> renameArtifact(Artifact a, String title) async => Artifact(
    await client.send(
      'POST',
      '$_artifacts/${_id(a.id)}/update',
      body: {'expected_version_id': a.versionId ?? '', 'title': title},
    ) as Map,
  );

  Future<void> deleteArtifact(String id) =>
      client.send('DELETE', '$_artifacts/${_id(id)}/delete');

  /// Earlier versions: `{id, created_at, commit_message, user}`.
  Future<List<Map>> artifactHistory(String id) async => [
    for (final h
        in (await client.send('GET', '$_artifacts/${_id(id)}/history'))
                as List? ??
            const [])
      if (h is Map) h,
  ];

  /// Makes [versionId] the current version again (its saved data stays).
  Future<Artifact> restoreArtifact(Artifact a, String versionId) async =>
      Artifact(
        await client.send(
          'POST',
          '$_artifacts/${_id(a.id)}/update/version',
          body: {
            'version_id': versionId,
            'expected_version_id': a.versionId ?? '',
          },
        ) as Map,
      );

  /// The page's address for you, now (the token in it is the sign-in, so
  /// a web view opens it without the app's headers). [versionId] shows an
  /// earlier version.
  Future<({Uri url, bool usesTools})> viewArtifact(
    String id, {
    String? versionId,
  }) async {
    final origin = Uri.parse(client.baseUrl).origin;
    final res = await client.send(
      'POST',
      '$_artifacts/${_id(id)}/view',
      body: {'origin': origin, 'version_id': ?versionId},
    ) as Map;
    return (
      url: client.serverUri('${res['path']}'),
      usesTools: res['closed'] == true,
    );
  }

  /// Canvases you can open, 60 a page, newest first.
  Future<(List<CanvasBoard>, int)> canvases({
    String query = '',
    int page = 1,
  }) async {
    final res = await client.send(
      'GET',
      '$_canvases/search',
      query: {if (query.isNotEmpty) 'query': query, 'page': '$page'},
    ) as Map;
    return (
      [
        for (final c in res['items'] as List? ?? const [])
          if (c is Map) CanvasBoard(c),
      ],
      (res['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<CanvasBoard> canvas(String id) async =>
      CanvasBoard(await client.send('GET', '$_canvases/${_id(id)}') as Map);

  Future<CanvasBoard> createCanvas(String title, {String? folderId}) async =>
      CanvasBoard(
        await client.send(
          'POST',
          '$_canvases/create',
          body: {
            'title': title,
            'data': {'nodes': <String, Object>{}, 'edges': <String, Object>{}},
            'folder_id': ?folderId,
          },
        ) as Map,
      );

  Future<void> renameCanvas(String id, String title) => client.send(
    'POST',
    '$_canvases/${_id(id)}/update',
    body: {'title': title},
  );

  Future<void> deleteCanvas(String id) =>
      client.send('DELETE', '$_canvases/${_id(id)}/delete');

  /// Your sidebar pins: `{resource_type, resource_id, ...}` in order.
  Future<List<Map>> pins() async => [
    for (final p
        in (await client.send('GET', '/api/v1/pins/')) as List? ?? const [])
      if (p is Map) p,
  ];

  Future<void> pin(String type, String id) => client.send(
    'POST',
    '/api/v1/pins/',
    body: {'resource_type': type, 'resource_id': id},
  );

  Future<void> unpin(String type, String id) =>
      client.send('DELETE', '/api/v1/pins/${_id(type)}/${_id(id)}');
}
