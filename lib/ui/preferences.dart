import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../diagnostics/diagnostics.dart';
import '../monitoring/monitor.dart';
import '../platforms/tray.dart';
import '../simulation/simulation.dart';
import 'style.dart';
import 'overview.dart';
import 'chart.dart';
import 'history_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.m, this.tray, {super.key});
  final Monitor m;
  final Tray tray;
  @override
  Widget build(BuildContext context) {
    Widget option(String label, Widget input) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          input,
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title('界面与监控'),
        gap(8),
        option(
          '主题',
          DropdownButton<String>(
            value: m.theme,
            items: [
              for (final e in {
                'system': '跟随系统',
                'light': '浅色',
                'dark': '深色',
              }.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) => m.configure(mode: v),
          ),
        ),
        option(
          '关闭窗口后留在托盘',
          Switch(
            value: tray.available && m.closeToTray,
            onChanged: tray.available ? tray.closeToTray : null,
          ),
        ),
        option(
          'DNS 偏慢阈值',
          DropdownButton<int>(
            value: m.dnsLimit,
            items: [
              for (final n in [100, 200, 300, 500, 600, 1000])
                DropdownMenuItem(value: n, child: Text('$n ms')),
            ],
            onChanged: (v) => m.configure(dns: v),
          ),
        ),
        option(
          '历史保留时间',
          DropdownButton<int>(
            value: m.retention,
            items: [
              for (final n in [1, 3, 7, 14, 30])
                DropdownMenuItem(value: n, child: Text('$n 天')),
            ],
            onChanged: (v) async {
              if (v == null) return;
              if (v < m.retention &&
                  !await confirm(context, '缩短历史保留时间', '超过 $v 天的本地历史会立即删除。')) {
                return;
              }
              m.configure(days: v);
            },
          ),
        ),
        gap(8),
        Text('探测频率和超时在“检测目标”中按目标单独设置。', style: TextStyle(color: context.muted)),
        gap(22),
        const Divider(),
        gap(18),
        title('本机与存储'),
        gap(10),
        field(
          '平台能力',
          m.network.isEmpty
              ? '原生网络信息不可用，仍可检测 DNS 和应用连接'
              : 'Win32 接口及路由查询   ·   托盘${tray.available ? "可用" : "不可用"}',
          context,
        ),
        field('当前代理', proxyText(m.network['proxy']), context),
        field('本地目录', m.folder.path, context),
        for (final item in m.network['interfaces'] ?? [])
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            leading: dot(item['up'] ? context.good : context.muted),
            title: Text(item['name']),
            subtitle: Text(item['up'] ? '已连接' : '未连接'),
            children: [
              field('本机地址', item['addresses'].join('、'), context),
              field('网关', item['gateway'] ?? '—', context),
              field('DNS', item['dns'].join('、'), context),
            ],
          ),
        gap(18),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton(
              onPressed: () => exportDialog(context, m),
              child: const Text('导出诊断报告'),
            ),
            TextButton(
              onPressed: () async {
                if (await confirm(
                      context,
                      '清空历史记录',
                      '删除全部测量、聚合数据、网络环境和事件。设置和已导出的报告会保留。',
                    ) &&
                    context.mounted) {
                  try {
                    m.clear();
                    toast(context, '已清空本地历史');
                  } catch (_) {
                    toast(context, '清理失败，请确认没有其他实例使用数据库。');
                  }
                }
              },
              child: Text(
                '清空历史记录',
                style: TextStyle(color: context.colors.error),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

Future<bool> confirm(BuildContext context, String name, String body) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    ) ??
    false;

class Lab extends StatefulWidget {
  const Lab({super.key});
  @override
  State<Lab> createState() => _LabState();
}

class _LabState extends State<Lab> {
  Scenario selected = Scenario.slowDns;
  int seed = 42;
  double delay = 1800;
  late List<Sample> rows = simulate(selected, seed: seed, delayMs: delay);
  void run() =>
      setState(() => rows = simulate(selected, seed: seed, delayMs: delay));
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Icon(Icons.science_outlined, color: context.warn),
          gap(8),
          Expanded(
            child: Text(
              '模拟数据   ·   不发起网络请求，不写入真实历史',
              style: TextStyle(
                color: context.warn,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      gap(18),
      Wrap(
        spacing: 22,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          DropdownButton<Scenario>(
            value: selected,
            items: [
              for (final s in Scenario.values)
                DropdownMenuItem(value: s, child: Text(s.label)),
            ],
            onChanged: (v) {
              if (v != null) {
                selected = v;
                run();
              }
            },
          ),
          DropdownButton<int>(
            value: seed,
            items: [
              for (final s in [42, 73, 2026])
                DropdownMenuItem(value: s, child: Text('种子  $s')),
            ],
            onChanged: (v) {
              if (v != null) {
                seed = v;
                run();
              }
            },
          ),
          DropdownButton<double>(
            value: delay,
            items: [
              for (final d in [600.0, 1800.0, 3000.0])
                DropdownMenuItem(value: d, child: Text('延迟  ${d.toInt()} ms')),
            ],
            onChanged: (v) {
              if (v != null) {
                delay = v;
                run();
              }
            },
          ),
        ],
      ),
      gap(16),
      for (final f in diagnose(rows)) findingCard(context, f, expanded: true),
      gap(16),
      title('模拟测量'),
      gap(8),
      Timeline(rows, key: ValueKey(selected), minutes: 10),
    ],
  );
}
