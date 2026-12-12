import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../monitoring/monitor.dart';
import '../storage/history.dart';
import '../diagnostics/diagnostics.dart';
import '../statistics/statistics.dart';
import 'chart.dart';
import 'overview.dart';
import 'style.dart';

Future<void> exportDialog(
  BuildContext context,
  Monitor m, {
  Event? event,
}) async {
  bool masked = true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, set) => AlertDialog(
        title: const Text('导出诊断报告'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                event == null
                    ? '最近 15 分钟的测量与诊断，最多 3000 条。'
                    : '事件前后各 3 分钟内的测量与诊断。',
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('隐藏目标和地址'),
                value: masked,
                onChanged: (v) => set(() => masked = v),
              ),
              Text(
                masked ? '保留时间、区域、协议、耗时和诊断证据。' : '包含目标名、域名、IP 和解析记录，请谨慎分享。',
                style: TextStyle(color: masked ? context.muted : context.warn),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存 JSON'),
          ),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    final file = await m.export(event: event, redacted: masked);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('报告已保存'),
        content: SelectableText(file.path),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: file.path)),
            child: const Text('复制路径'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  } catch (_) {
    if (context.mounted) toast(context, '未能写入报告，请检查磁盘空间和目录权限。');
  }
}

class HistoryPage extends StatefulWidget {
  const HistoryPage(this.m, {super.key});
  final Monitor m;
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  Event? selected;
  int offset = 0;
  late DateTime end;
  late List<Sample> rows;
  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    final e = selected;
    end =
        e?.at.add(Monitor.contextWindow) ??
        Monitor.now().subtract(Duration(hours: offset));
    rows = e == null
        ? widget.m.store.read(
            end.subtract(const Duration(hours: 1)),
            end: end,
            limit: 10000,
          )
        : widget.m.around(e);
  }

  @override
  Widget build(BuildContext context) {
    final event = selected;
    final before = rows.where((s) => event != null && s.at.isBefore(event.at));
    final after = rows.where((s) => event != null && !s.at.isBefore(event.at));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (event != null)
              TextButton.icon(
                onPressed: () => setState(() {
                  selected = null;
                  load();
                }),
                label: const Text('返回'),
                icon: const Icon(Icons.arrow_back),
              ),
            if (event == null)
              IconButton(
                tooltip: '前一小时',
                onPressed: offset + 1 >= 24 * widget.m.retention
                    ? null
                    : () => setState(() {
                        offset++;
                        load();
                      }),
                icon: const Icon(Icons.chevron_left),
              ),
            title(
              event != null
                  ? '${clock(event.at, date: true)}   ${event.title}'
                  : '${clock(end.subtract(const Duration(hours: 1)), date: true)} 至 ${clock(end)}',
            ),
            if (event == null)
              IconButton(
                tooltip: '后一小时',
                onPressed: offset == 0
                    ? null
                    : () => setState(() {
                        offset--;
                        load();
                      }),
                icon: const Icon(Icons.chevron_right),
              ),
            IconButton(
              tooltip: '刷新历史',
              onPressed: () => setState(load),
              icon: const Icon(Icons.refresh),
            ),
            OutlinedButton.icon(
              onPressed: () => exportDialog(context, widget.m, event: event),
              icon: const Icon(Icons.file_download_outlined, size: 18),
              label: Text(event == null ? '导出最近 15 分钟' : '导出本次事件'),
            ),
          ],
        ),
        gap(15),
        Text(
          'ICMP 往返延迟    ·    本时段共 ${rows.length} 条测量',
          style: TextStyle(color: context.muted),
        ),
        Timeline(
          rows.where((s) => s.target.protocol == Protocol.icmp).toList(),
          key: ValueKey((end, event)),
          minutes: event == null ? 60 : 6,
          end: end,
          dynamicWindow: false,
          events: widget.m.events,
        ),
        if (event != null) ...[
          gap(15),
          title('标记前后各 3 分钟'),
          gap(12),
          Text(
            '标记时的判断    ${widget.m.store.findings(event.id).map((f) => f["title"]).join("  ")}',
          ),
          gap(12),
          for (final id in rows.map((s) => s.target.id).toSet())
            Builder(
              builder: (context) {
                final b = Stats.of(before.where((s) => s.target.id == id)),
                    a = Stats.of(after.where((s) => s.target.id == id));
                final target = rows.firstWhere((s) => s.target.id == id).target;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Wrap(
                    spacing: 18,
                    runSpacing: 5,
                    children: [
                      Text(
                        '${target.name}  ·  ${target.protocol.name.toUpperCase()}',
                      ),
                      Text('均值   ${time(b.mean)} → ${time(a.mean)}'),
                      Text(
                        '成功   ${b.successes}/${b.count} → ${a.successes}/${a.count}',
                      ),
                    ],
                  ),
                );
              },
            ),
          for (final group in {'标记前': before, '标记后': after}.entries) ...[
            gap(12),
            title('${group.key}  ·  ${group.value.length} 条'),
            for (final f in diagnose(
              group.value,
              thresholds: widget.m.thresholds,
            ))
              findingCard(context, f),
          ],
        ] else ...[
          gap(15),
          title('最近事件'),
          gap(8),
          if (widget.m.events.isEmpty)
            const Text('暂无事件。出现卡顿时点击“刚才卡了一下”，在这里查看前后对比。'),
          for (final e in widget.m.events)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                e.kind == 'manual'
                    ? Icons.bookmark_border_rounded
                    : Icons.swap_horiz_rounded,
                color: context.accent,
              ),
              title: Text(e.title),
              subtitle: Text(clock(e.at, date: true)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() {
                selected = e;
                load();
              }),
            ),
        ],
        gap(18),
        title('最近测量'),
        gap(8),
        for (final s in rows.reversed.take(30))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Wrap(
              spacing: 16,
              children: [
                Text(clock(s.at), style: TextStyle(color: context.muted)),
                Text(s.target.name),
                Text(s.target.protocol.name.toUpperCase()),
                Text(status(s)),
                Text(time(s.ms)),
              ],
            ),
          ),
      ],
    );
  }
}
