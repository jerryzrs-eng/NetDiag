import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../storage/history.dart';
import '../statistics/statistics.dart';
import 'style.dart';

class Timeline extends StatefulWidget {
  const Timeline(
    this.samples, {
    super.key,
    this.events = const [],
    this.height = 185,
    this.dynamicWindow = true,
    this.minutes = 2,
    this.end,
  });
  final List<Sample> samples;
  final List<Event> events;
  final double height;
  final int minutes;
  final DateTime? end;
  final bool dynamicWindow;
  @override
  State<Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<Timeline> {
  late int minutes = widget.minutes;
  final hidden = <String>{};
  Offset? pointer;
  double? startDrag, stopDrag;
  DateTime? zoomEnd;
  int? zoomSpan;
  @override
  Widget build(BuildContext context) {
    final latest =
        widget.end ?? widget.samples.lastOrNull?.at ?? DateTime.now().toUtc();
    final end = zoomEnd ?? latest;
    final span = zoomSpan ?? minutes * 60000;
    final series = <String, List<Sample>>{};
    for (final s in widget.samples) {
      final d = end.difference(s.at).inMilliseconds;
      if (d >= 0 && d <= span) (series[s.target.id] ??= []).add(s);
    }
    final colors = <String, Color>{
      for (final (i, id) in series.keys.indexed) id: tones[i % tones.length],
    };
    final shown = series.entries.where((e) => !hidden.contains(e.key)).toList();
    final all = shown.expand((e) => e.value).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final e in series.entries)
              InkWell(
                onTap: () => setState(() {
                  if (!hidden.remove(e.key)) hidden.add(e.key);
                }),
                borderRadius: BorderRadius.circular(5),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 5,
                    horizontal: 5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      dot(
                        hidden.contains(e.key) ? context.line : colors[e.key]!,
                      ),
                      gap(7),
                      Flexible(
                        child: Text(
                          e.value.last.target.name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            decoration: hidden.contains(e.key)
                                ? TextDecoration.lineThrough
                                : TextDecoration.none,
                            fontSize: 13,
                            color: context.muted,
                          ),
                        ),
                      ),
                      gap(8),
                      Text(
                        e.value.last.ok
                            ? time(e.value.last.ms)
                            : status(e.value.last),
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      gap(9),
                    ],
                  ),
                ),
              ),
            if (widget.dynamicWindow)
              for (final n in [2, 10, 60])
                InkWell(
                  onTap: () => setState(() {
                    minutes = n;
                    zoomEnd = null;
                    zoomSpan = null;
                  }),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: minutes == n && zoomEnd == null
                          ? context.accent.withValues(alpha: .11)
                          : null,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      n == 60 ? '1 小时' : '$n 分钟',
                      style: TextStyle(
                        fontSize: 12,
                        color: minutes == n && zoomEnd == null
                            ? context.accent
                            : context.muted,
                      ),
                    ),
                  ),
                ),
            if (zoomEnd != null)
              TextButton(
                onPressed: () => setState(() {
                  zoomEnd = null;
                  zoomSpan = null;
                }),
                child: const Text('重置缩放'),
              ),
          ],
        ),
        gap(6),
        SizedBox(
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, c) {
              final width = c.maxWidth;
              final plot = math.max(1.0, width - 60);
              DateTime at(double x) => end.subtract(
                Duration(
                  milliseconds: ((1 - ((x - 45) / plot).clamp(0, 1)) * span)
                      .round(),
                ),
              );
              final focus = pointer == null ? null : at(pointer!.dx);
              final near = <Sample>[];
              if (focus != null) {
                for (final e in shown) {
                  int delta(Sample s) =>
                      s.at.difference(focus).inMilliseconds.abs();
                  final best = e.value.reduce(
                    (a, b) => delta(a) < delta(b) ? a : b,
                  );
                  if (delta(best) <= math.max(1000, span ~/ 22)) near.add(best);
                }
              }
              return MouseRegion(
                cursor: SystemMouseCursors.precise,
                onHover: (e) => setState(() => pointer = e.localPosition),
                onExit: (_) => setState(() => pointer = null),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (d) =>
                      setState(() => startDrag = d.localPosition.dx),
                  onHorizontalDragUpdate: (d) =>
                      setState(() => stopDrag = d.localPosition.dx),
                  onHorizontalDragCancel: () => setState(() {
                    startDrag = null;
                    stopDrag = null;
                  }),
                  onHorizontalDragEnd: (_) => setState(() {
                    if (startDrag != null && stopDrag != null) {
                      final a = at(startDrag!), b = at(stopDrag!);
                      final dt = b.difference(a).inMilliseconds.abs();
                      if (dt > 1000) {
                        zoomSpan = dt;
                        zoomEnd = a.isAfter(b) ? a : b;
                      }
                    }
                    startDrag = null;
                    stopDrag = null;
                  }),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _Trace(
                            shown,
                            colors,
                            end,
                            span,
                            widget.events,
                            context.muted,
                            context.line,
                            context.colors.error,
                            pointer?.dx,
                            startDrag,
                            stopDrag,
                          ),
                        ),
                      ),
                      if (all.isEmpty)
                        Center(
                          child: Text(
                            series.isEmpty ? '时间范围内没有样本' : '点击目标名称显示曲线',
                            style: TextStyle(color: context.muted),
                          ),
                        ),
                      if (near.isNotEmpty)
                        Positioned(
                          left:
                              (pointer!.dx > width * .6
                                      ? pointer!.dx - 215
                                      : pointer!.dx + 12)
                                  .clamp(0, math.max(0, width - 200))
                                  .toDouble(),
                          top: 8,
                          child: IgnorePointer(
                            child: Container(
                              width: 195,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: context.colors.inverseSurface,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                near
                                    .take(5)
                                    .map(
                                      (s) =>
                                          '${clock(s.at)}  ${s.target.name}  ${s.ok ? time(s.ms) : status(s)}',
                                    )
                                    .join('\n'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.colors.onInverseSurface,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Trace extends CustomPainter {
  _Trace(
    this.series,
    this.colors,
    this.end,
    this.span,
    this.events,
    this.muted,
    this.line,
    this.error,
    this.cursor,
    this.drag,
    this.stop,
  );
  final List<MapEntry<String, List<Sample>>> series;
  final Map<String, Color> colors;
  final DateTime end;
  final int span;
  final List<Event> events;
  final Color muted, line, error;
  final double? cursor, drag, stop;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 100) return;
    const left = 45.0, top = 14.0;
    final w = size.width - 60, h = size.height - 42;
    double x(DateTime t) =>
        left + w * (1 - end.difference(t).inMilliseconds / span);
    final max = series
        .expand((s) => s.value)
        .map((s) => s.ms ?? 0.0)
        .fold<double>(1, math.max);
    final step = [
      1,
      2,
      5,
      10,
      20,
      25,
      50,
      100,
      200,
      250,
      500,
      1000,
      2500,
      5000,
      10000,
      20000,
    ].firstWhere((i) => i * 4 >= max, orElse: () => max.ceil() ~/ 4 + 1);
    double y(double n) => top + h * (1 - n / (step * 4));
    void label(String s, double dx, double dy, {bool right = false}) {
      final p = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(fontSize: 11, color: muted, fontFamily: 'Segoe UI'),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      p.paint(
        canvas,
        Offset(
          (dx - (right ? p.width : p.width / 2))
              .clamp(0, size.width - p.width)
              .toDouble(),
          dy,
        ),
      );
      p.dispose();
    }

    for (var i = 0; i <= 4; i++) {
      final pos = y(i * step.toDouble());
      canvas.drawLine(
        Offset(left, pos),
        Offset(left + w, pos),
        Paint()..color = line,
      );
      label(
        i == 4 ? '${i * step} ms' : '${i * step}',
        left - 9,
        pos - 8,
        right: true,
      );
    }
    final ticks = (w / 110).floor().clamp(1, 9);
    for (var i = 0; i <= ticks; i++) {
      label(
        clock(
          end.subtract(
            Duration(milliseconds: (span * (1 - i / ticks)).round()),
          ),
        ),
        left + w * i / ticks,
        top + h + 8,
      );
    }
    for (final ev in events) {
      final dx = x(ev.at);
      if (dx < left || dx > left + w) continue;
      final p = Paint()..color = error;
      for (var y = top; y < h + top; y += 7) {
        canvas.drawLine(Offset(dx, y), Offset(dx, y + 3), p);
      }
      canvas.drawCircle(Offset(dx, top), 3, p);
    }
    for (final e in series) {
      final p = Paint()
        ..color = colors[e.key]!
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      Sample? last;
      for (final s in e.value) {
        if (s.ms == null) {
          canvas.drawCircle(
            Offset(x(s.at), top + 2),
            3,
            Paint()..color = error,
          );
          last = null;
          continue;
        }
        final pt = Offset(x(s.at), y(s.ms!));
        if (last != null &&
            seriesKey(last) == seriesKey(s) &&
            !separated(last, s)) {
          canvas.drawLine(Offset(x(last.at), y(last.ms!)), pt, p);
        }
        if (last == null || s == e.value.last || e.value.length < 40) {
          canvas.drawCircle(pt, s == e.value.last ? 3.6 : 2, p);
        }
        last = s;
      }
    }
    if (cursor != null) {
      canvas.drawLine(
        Offset(cursor!, top),
        Offset(cursor!, top + h),
        Paint()..color = muted,
      );
    }
    if (drag != null && stop != null) {
      canvas.drawRect(
        Rect.fromPoints(Offset(drag!, top), Offset(stop!, top + h)),
        Paint()..color = tones[0].withValues(alpha: .2),
      );
    }
  }

  @override
  bool shouldRepaint(_Trace old) => true;
}
