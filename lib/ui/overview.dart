import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../diagnostics/diagnostics.dart';
import '../monitoring/monitor.dart';
import '../statistics/statistics.dart';
import 'style.dart';
import 'chart.dart';

Widget findingCard(BuildContext context, Finding f, {bool expanded = false}) {
  final c = context.severity(f.severity);
  return ExpansionTile(
    tilePadding: EdgeInsets.zero,
    childrenPadding: const EdgeInsets.only(bottom: 16),
    shape: const Border(),
    collapsedShape: const Border(),
    leading: Icon(
      [
        Icons.help_outline_rounded,
        Icons.check_circle_outline_rounded,
        Icons.warning_amber_rounded,
        Icons.error_outline,
      ][f.severity.index],
      color: c,
    ),
    title: Text(
      f.title,
      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c),
    ),
    initiallyExpanded: expanded,
    children: [
      field('置信等级', f.confidence, context),
      if (f.at != null)
        field(
          '观测时段',
          '${clock(f.at!, date: true)} 起，跨度 ${f.duration.inSeconds} 秒',
          context,
        ),
      for (final e in {'判断依据': f.evidence, '矛盾证据': f.conflicts}.entries)
        field(
          e.key,
          e.value.isEmpty
              ? '暂无'
              : e.value
                    .take(8)
                    .map(
                      (s) =>
                          '${clock(s.at)}   ${s.target.name}   ${s.target.protocol.name.toUpperCase()}   ${s.ok ? time(s.ms) : status(s)}${s.stages.length > 1 ? '   ${s.stages.entries.where((e) => e.key != "total").map((e) => "${e.key} ${number(e.value)}").join(" / ")} ms' : ""}',
                    )
                    .join('\n'),
          context,
        ),
      field('其他可能', f.alternative, context),
      field('补充检测', f.check, context),
      field('排查建议', f.advice, context),
    ],
  );
}

class Overview extends StatelessWidget {
  const Overview(this.m, this.go, {super.key});
  final Monitor m;
  final void Function(int index) go;

  @override
  Widget build(BuildContext context) {
    final rows = m.samples;
    final score = qualityScore(rows);
    final icmp = rows.where((s) => s.target.protocol == Protocol.icmp).toList();
    final main =
        icmp.where((s) => s.target.region == Region.domestic).lastOrNull ??
        icmp.where((s) => s.target.region == Region.global).lastOrNull;
    final stats = Stats.of(icmp.where((s) => s.target.id == main?.target.id));
    final dns = rows.where((s) => s.target.protocol == Protocol.dns).lastOrNull;
    final web = rows
        .where((s) => s.target.protocol == Protocol.https)
        .lastOrNull;
    final problems = m.findings;
    final metrics = [
      (
        '可达评分',
        score?.toString() ?? '—',
        '/ 100',
        '每个目标至少 3 次有效测量，按主机等权平均可达率，至少 2 个主机。仅表示可达性。',
      ),
      ('公网延迟', number(stats.current), 'ms', main?.target.name ?? '等待 ICMP 采样'),
      (
        '丢包率',
        stats.lossRate == null ? '—' : number(stats.lossRate! * 100),
        '%',
        '${main?.target.name ?? "ICMP"} · 最近 ${stats.count} 个有效样本，仅计超时',
      ),
      ('抖动', number(stats.jitter), 'ms', '同一 ICMP 目标相邻成功 RTT 的平均绝对差'),
      ('DNS 解析', number(dns?.ms), 'ms', dns?.target.name ?? '等待 DNS 采样'),
      (
        'TLS 握手',
        number(web?.stages['tls']),
        'ms',
        web?.target.name ?? '等待 HTTPS 采样',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final columns = c.maxWidth >= 810
                ? 6
                : c.maxWidth >= 420
                ? 3
                : 2;
            return Wrap(
              runSpacing: 16,
              children: [
                for (final (i, item) in metrics.indexed)
                  SizedBox(
                    width: c.maxWidth / columns,
                    child: Tooltip(
                      message: item.$4,
                      child: Container(
                        padding: EdgeInsets.only(
                          left: i % columns == 0 ? 0 : 18,
                          right: 6,
                        ),
                        decoration: BoxDecoration(
                          border: i % columns == 0
                              ? null
                              : Border(left: BorderSide(color: context.line)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.$1,
                              style: TextStyle(
                                fontSize: 13,
                                color: context.muted,
                              ),
                            ),
                            gap(5),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: item.$2,
                                      style: TextStyle(
                                        fontSize: 29,
                                        height: 1.18,
                                        fontWeight: FontWeight.w600,
                                        color: i == 0 && score != null
                                            ? (score >= 95
                                                  ? context.good
                                                  : context.warn)
                                            : null,
                                      ),
                                    ),
                                    TextSpan(
                                      text: '  ${item.$3}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: context.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        gap(22),
        const Divider(),
        gap(12),
        header(
          '往返延迟',
          TextButton.icon(
            onPressed: () => go(1),
            label: const Text('实时监控'),
            icon: const Icon(Icons.open_in_full_rounded, size: 15),
          ),
        ),
        Timeline(icmp, events: m.events),
        gap(14),
        const Divider(),
        gap(14),
        LayoutBuilder(
          builder: (context, c) {
            final summary = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                header(
                  '诊断结论',
                  TextButton(onPressed: () => go(2), child: const Text('查看详情')),
                ),
                for (final f in problems.take(2)) findingCard(context, f),
                if (m.events.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => go(3),
                    icon: const Icon(Icons.bookmark_outline, size: 17),
                    label: Text(
                      '${clock(m.events.first.at, date: true)}   ${m.events.first.title}',
                    ),
                  ),
              ],
            );
            final activity = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                header(
                  '网络接口',
                  TextButton(
                    onPressed: () => go(6),
                    child: Text(m.adapter?['name'] ?? '未识别'),
                  ),
                ),
                gap(8),
                Wrap(
                  spacing: 25,
                  runSpacing: 8,
                  children: [
                    for (final a in [
                      (Icons.south_rounded, '下载', m.rx),
                      (Icons.north_rounded, '上传', m.tx),
                    ])
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(a.$1, color: context.accent, size: 18),
                          gap(5),
                          Text(a.$2, style: TextStyle(color: context.muted)),
                          gap(7),
                          Text(
                            rate(a.$3),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                gap(14),
                Text(
                  web == null
                      ? '尚无 HTTPS 样本'
                      : '${web.target.name}  ·  TCP ${time(web.stages["tcp"])}    TLS ${time(web.stages["tls"])}',
                  style: TextStyle(fontSize: 13, color: context.muted),
                ),
              ],
            );
            if (c.maxWidth < 775) {
              return Column(children: [summary, gap(18), activity]);
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 6, child: summary),
                gap(36),
                Expanded(flex: 4, child: activity),
              ],
            );
          },
        ),
      ],
    );
  }
}

class Realtime extends StatefulWidget {
  const Realtime(this.m, {super.key});
  final Monitor m;
  @override
  State<Realtime> createState() => _RealtimeState();
}

class _RealtimeState extends State<Realtime> {
  Protocol protocol = Protocol.icmp;
  @override
  Widget build(BuildContext context) {
    final rows = widget.m.samples
        .where((s) => s.target.protocol == protocol)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 6,
          children: [
            for (final p in Protocol.values.where(
              (p) => widget.m.targets.any((t) => t.protocol == p),
            ))
              ChoiceChip(
                showCheckmark: false,
                label: Text(p.name.toUpperCase()),
                selected: p == protocol,
                onSelected: (_) => setState(() => protocol = p),
              ),
          ],
        ),
        gap(14),
        Timeline(
          rows,
          key: ValueKey(protocol),
          height: 260,
          events: widget.m.events,
        ),
        gap(10),
        Text(
          '点击目标隐藏曲线，拖选区间放大。红点表示未取得耗时，竖线表示事件。',
          style: TextStyle(fontSize: 12, color: context.muted),
        ),
        gap(24),
        title('最近 120 次测量'),
        gap(10),
        for (final group in recentSeries(rows))
          Builder(
            builder: (context) {
              final s = Stats.of(group);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(),
                  gap(13),
                  Text(
                    '${group.last.target.name}    ${familyName(group.last.family)}    ${s.count} 次有效测量',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  gap(9),
                  Wrap(
                    spacing: 24,
                    runSpacing: 7,
                    children: [
                      for (final e in {
                        '当前': time(s.current),
                        '平均': time(s.mean),
                        '最小': time(s.min),
                        '最大': time(s.max),
                        '中位数': time(s.median),
                        'P95': time(s.p95),
                        'P99': time(s.p99),
                        '抖动': time(s.jitter),
                        if (protocol == Protocol.icmp)
                          '丢包': percent(s.lossRate),
                        '成功率': percent(s.successRate),
                        '连续失败': '${s.consecutiveFailures} 次',
                      }.entries)
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${e.key}  ',
                                style: TextStyle(color: context.muted),
                              ),
                              TextSpan(text: e.value),
                            ],
                          ),
                        ),
                    ],
                  ),
                  gap(14),
                ],
              );
            },
          ),
        Text(
          'P95 需要 20 个成功样本，P99 需要 100 个。',
          style: TextStyle(color: context.muted, fontSize: 12),
        ),
      ],
    );
  }
}

class Diagnosis extends StatelessWidget {
  const Diagnosis(this.m, {super.key});
  final Monitor m;
  @override
  Widget build(BuildContext context) {
    final targets = m.enabled.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header(
          '综合判断',
          FilledButton.icon(
            onPressed: m.busy || targets.isEmpty
                ? null
                : () async {
                    await m.inspect();
                    if (context.mounted) toast(context, '本轮检测结束，可展开各目标查看原始结果');
                  },
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(m.busy ? '正在检测' : '一键检测'),
          ),
        ),
        if (m.busy) const LinearProgressIndicator(),
        for (final f in m.findings)
          findingCard(context, f, expanded: f.severity != Severity.normal),
        gap(18),
        title('分层检测'),
        gap(14),
        field('本机接口', m.adapter?['name'] ?? '未识别', context),
        field('默认网关', m.network['gateway'] ?? '未识别', context),
        field(
          '系统 DNS',
          (m.network['dns'] as List?)?.join('、') ?? '未知',
          context,
        ),
        field('系统代理', proxyText(m.network['proxy']), context),
        gap(8),
        const Divider(),
        for (final t in targets)
          Builder(
            builder: (context) {
              final s = m.samples.where((r) => r.target.id == t.id).lastOrNull;
              final color = s == null
                  ? context.muted
                  : s.ok
                  ? context.good
                  : s.outcome == Outcome.denied
                  ? context.warn
                  : context.colors.error;
              return ExpansionTile(
                key: ValueKey(t.id),
                tilePadding: EdgeInsets.zero,
                shape: const Border(),
                childrenPadding: const EdgeInsets.only(bottom: 14),
                leading: dot(color),
                title: Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    Text(
                      t.name,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${regionName(t.region)}  ·  ${t.protocol.name.toUpperCase()}',
                      style: TextStyle(color: context.muted, fontSize: 13),
                    ),
                  ],
                ),
                subtitle: s == null
                    ? const Text('等待采样')
                    : Text(
                        '${clock(s.at)}     ${status(s)}    ${time(s.ms)}',
                        style: TextStyle(color: color),
                      ),
                initiallyExpanded: t.protocol == Protocol.https,
                children: [
                  if (s != null) ...[
                    field('目标', t.host, context),
                    field(
                      '解析或地址',
                      s.addresses.isEmpty ? '未知' : s.addresses.join('、'),
                      context,
                    ),
                    field('地址族', familyName(s.family), context),
                    field('代理路径', s.path == 'unknown' ? '未知' : s.path, context),
                    if (s.detail != null) field('测量说明', s.detail!, context),
                    if (s.stages.isNotEmpty) StageBars(s.stages),
                  ],
                ],
              );
            },
          ),
      ],
    );
  }
}

String proxyText(String? v) => v == null
    ? '未知'
    : v
          .split('+')
          .map(
            (s) =>
                const {
                  'auto': '自动检测',
                  'none': '未配置',
                  'manual': '手动配置',
                  'pac': '自动脚本',
                }[s] ??
                '未知',
          )
          .join('、');

class StageBars extends StatelessWidget {
  const StageBars(this.values, {super.key});
  final Map<String, double> values;
  @override
  Widget build(BuildContext context) {
    const names = {
      'dns': 'DNS',
      'tcp': 'TCP',
      'tls': 'TLS',
      'send': '请求发送',
      'ttfb': '等待首字节',
      'download': '读取响应头',
    };
    final sum = values.entries
        .where((e) => e.key != 'total')
        .fold(0.0, (a, b) => a + b.value);

    return Column(
      children: [
        for (final (i, key) in names.keys.indexed)
          if (values[key] != null)
            Builder(
              builder: (context) {
                final value = values[key]!;
                final left = names.keys
                    .take(i)
                    .fold(0.0, (v, k) => v + (values[k] ?? 0));
                return SizedBox(
                  height: 27,
                  child: Row(
                    children: [
                      SizedBox(width: 95, child: Text(names[key]!)),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, c) {
                            final scale = sum == 0 ? 0 : c.maxWidth / sum;
                            return Stack(
                              children: [
                                Container(height: 10, color: context.rail),
                                Positioned(
                                  left: left * scale,
                                  width: (value * scale).clamp(
                                    1,
                                    double.infinity,
                                  ),
                                  top: 0,
                                  bottom: 0,
                                  child: ColoredBox(color: tones[i]),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                      SizedBox(
                        width: 88,
                        child: Text(time(value), textAlign: TextAlign.right),
                      ),
                    ],
                  ),
                );
              },
            ),
        if (values['total'] != null)
          field('总耗时', time(values['total']), context),
      ],
    );
  }
}
