/// A canvas drawn natively: its cards, shapes, drawings and arrows, to pan
/// and zoom. Editing together (live cursors, comments) stays on the web.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/i18n/app_strings.dart';
import '../../core/widgets/empty_state.dart';
import 'library_api.dart';

/// JSON Canvas colors: "1" to "6" are the preset ones, else a hex color.
Color? canvasColor(String? c) {
  if (c == null || c.isEmpty) return null;
  const presets = {
    '1': Color(0xFFE5484D),
    '2': Color(0xFFF76B15),
    '3': Color(0xFFFFC53D),
    '4': Color(0xFF30A46C),
    '5': Color(0xFF00A2C7),
    '6': Color(0xFF8E4EC6),
  };
  if (presets.containsKey(c)) return presets[c];
  final hex = c.replaceFirst('#', '');
  if (hex.length == 6) {
    final v = int.tryParse(hex, radix: 16);
    if (v != null) return Color(0xFF000000 | v);
  }
  return null;
}

/// The area the drawing covers, with some room around it.
Rect canvasBounds(List<CanvasNode> nodes) {
  if (nodes.isEmpty) return const Rect.fromLTWH(0, 0, 400, 300);
  var left = double.infinity, top = double.infinity;
  var right = -double.infinity, bottom = -double.infinity;
  void add(double x, double y) {
    left = math.min(left, x);
    top = math.min(top, y);
    right = math.max(right, x);
    bottom = math.max(bottom, y);
  }

  for (final n in nodes) {
    add(n.x, n.y);
    add(n.x + n.width, n.y + n.height);
    for (final s in n.strokes) {
      for (final p in s) {
        add(p.$1, p.$2);
      }
    }
  }
  return Rect.fromLTRB(left, top, right, bottom).inflate(40);
}

class CanvasScreen extends StatefulWidget {
  const CanvasScreen({
    super.key,
    required this.api,
    required this.id,
    required this.title,
  });
  final LibraryApi api;
  final String id;
  final String title;

  @override
  State<CanvasScreen> createState() => _CanvasScreenState();
}

class _CanvasScreenState extends State<CanvasScreen> {
  late Future<CanvasBoard> _canvas = widget.api.canvas(widget.id);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        IconButton(
          tooltip: 'Reload',
          icon: const Icon(Icons.refresh),
          onPressed: () =>
              setState(() => _canvas = widget.api.canvas(widget.id)),
        ),
      ],
    ),
    body: FutureBuilder<CanvasBoard>(
      future: _canvas,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        final c = snap.data;
        if (c == null) return const Center(child: CircularProgressIndicator());
        final nodes = c.nodes;
        if (nodes.isEmpty) {
          return const EmptyState(
            icon: Icons.dashboard_outlined,
            title: 'This canvas is empty',
            message: 'Add shapes, notes and drawings in Open WebUI on the web.',
          );
        }
        return CanvasView(canvas: c);
      },
    ),
  );
}

class CanvasView extends StatelessWidget {
  const CanvasView({super.key, required this.canvas});
  final CanvasBoard canvas;

  @override
  Widget build(BuildContext context) {
    final nodes = canvas.nodes;
    final bounds = canvasBounds(nodes);
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final fit = math.min(
          box.maxWidth / bounds.width,
          box.maxHeight / bounds.height,
        );
        return InteractiveViewer(
          constrained: false,
          minScale: 0.05,
          maxScale: 8,
          boundaryMargin: const EdgeInsets.all(2000),
          child: Transform.scale(
            scale: fit.clamp(0.05, 1.5),
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: bounds.width,
              height: bounds.height,
              child: CustomPaint(
                painter: _CanvasPainter(
                  nodes: nodes,
                  edges: canvas.edges,
                  origin: bounds.topLeft,
                  ink: scheme.onSurface,
                  card: scheme.surfaceContainerHigh,
                  textStyle: Theme.of(context).textTheme.bodyMedium!,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CanvasPainter extends CustomPainter {
  _CanvasPainter({
    required this.nodes,
    required this.edges,
    required this.origin,
    required this.ink,
    required this.card,
    required this.textStyle,
  });
  final List<CanvasNode> nodes;
  final List<CanvasEdge> edges;
  final Offset origin;
  final Color ink;
  final Color card;
  final TextStyle textStyle;

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(double x, double y) => Offset(x, y) - origin;
    final byId = {for (final n in nodes) n.id: n};
    final line = Paint()
      ..color = ink.withValues(alpha: 0.6)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    // Groups first, under everything.
    for (final n in nodes.where((n) => n.type == 'group')) {
      final r = Rect.fromLTWH(n.x, n.y, n.width, n.height).shift(-origin);
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(12)),
        Paint()..color = (canvasColor(n.color) ?? ink).withValues(alpha: 0.06),
      );
      _text(
        canvas,
        n.text,
        r.topLeft + const Offset(8, -22),
        n.width,
        bold: true,
      );
    }
    for (final e in edges) {
      final a = byId[e.from], b = byId[e.to];
      if (a == null || b == null) continue;
      final p = at(a.center.$1, a.center.$2), q = at(b.center.$1, b.center.$2);
      canvas.drawLine(p, q, line);
      // Arrow head at the target's edge.
      final dir = (q - p);
      if (dir.distance > 0) {
        final u = dir / dir.distance;
        final tip = q - u * (math.min(b.width, b.height) / 2).clamp(0, 400);
        final side = Offset(-u.dy, u.dx);
        final path = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo((tip - u * 12 + side * 6).dx, (tip - u * 12 + side * 6).dy)
          ..lineTo((tip - u * 12 - side * 6).dx, (tip - u * 12 - side * 6).dy)
          ..close();
        canvas.drawPath(path, Paint()..color = line.color);
      }
      if (e.label != null && e.label!.isNotEmpty) {
        _text(canvas, e.label, (p + q) / 2, 160);
      }
    }
    for (final n in nodes.where((n) => n.type != 'group')) {
      final color = canvasColor(n.color);
      if (n.isDrawing) {
        final pen = Paint()
          ..color = color ?? ink
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
        for (final s in n.strokes) {
          if (s.length < 2) continue;
          final path = Path()
            ..moveTo(
              at(s.first.$1, s.first.$2).dx,
              at(s.first.$1, s.first.$2).dy,
            );
          for (final p in s.skip(1)) {
            final o = at(p.$1, p.$2);
            path.lineTo(o.dx, o.dy);
          }
          canvas.drawPath(path, pen);
        }
        continue;
      }
      if (n.width <= 0 || n.height <= 0) continue;
      final r = Rect.fromLTWH(n.x, n.y, n.width, n.height).shift(-origin);
      final fill = Paint()..color = color?.withValues(alpha: 0.18) ?? card;
      final border = Paint()
        ..color = color ?? ink.withValues(alpha: 0.3)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      final shape = RRect.fromRectAndRadius(r, const Radius.circular(8));
      canvas.drawRRect(shape, fill);
      canvas.drawRRect(shape, border);
      _text(
        canvas,
        n.text,
        r.topLeft + const Offset(10, 8),
        n.width - 20,
        maxHeight: n.height - 16,
      );
    }
  }

  void _text(
    Canvas canvas,
    String? text,
    Offset at,
    double width, {
    double? maxHeight,
    bool bold = false,
  }) {
    if (text == null || text.trim().isEmpty || width <= 4) return;
    final painter = TextPainter(
      text: TextSpan(
        text: text.trim(),
        style: textStyle.copyWith(
          color: ink,
          fontWeight: bold ? FontWeight.w600 : null,
        ),
      ),
      textDirection: TextDirection.ltr,
      ellipsis: '…',
      maxLines: maxHeight == null ? 2 : math.max(1, (maxHeight / 20).floor()),
    )..layout(maxWidth: width);
    painter.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_CanvasPainter old) =>
      old.nodes != nodes || old.ink != ink;
}

/// Shown when a canvas can't be drawn here (kept for a screen reader too).
class CanvasSummary extends StatelessWidget {
  const CanvasSummary({super.key, required this.canvas});
  final CanvasBoard canvas;
  @override
  Widget build(BuildContext context) =>
      T('${canvas.nodes.length} items, ${canvas.edges.length} arrows');
}
