import 'package:material_ui/material_ui.dart';

import '../monitoring/monitor.dart';
import '../platforms/tray.dart';
import 'style.dart';
import 'overview.dart';
import 'preferences.dart';
import 'targets.dart';
import 'history_page.dart';

class NetDiagApp extends StatelessWidget {
  const NetDiagApp(this.monitor, this.tray, {super.key});
  final Monitor monitor;
  final Tray tray;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: monitor,
    builder: (context, _) => MaterialApp(
      title: 'NetDiag',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.values.byName(monitor.theme),
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: _Shell(monitor, tray),
    ),
  );
}

const sections = ['网络概览', '实时监控', '深度诊断', '历史记录', '检测目标', '模拟实验室', '设置'];
const icons = [
  Icons.dashboard_outlined,
  Icons.show_chart_rounded,
  Icons.troubleshoot_rounded,
  Icons.history_rounded,
  Icons.my_location_outlined,
  Icons.science_outlined,
  Icons.settings_outlined,
];

class _Shell extends StatefulWidget {
  const _Shell(this.m, this.tray);
  final Monitor m;
  final Tray tray;
  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  int page = 0;
  Monitor get m => widget.m;
  void go(int i) => setState(() => page = i);
  Widget nav(int i, bool wide, bool drawer) {
    final selected = page == i;
    final color = selected ? context.accent : context.muted;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Tooltip(
        message: wide ? '' : sections[i],
        child: Material(
          borderRadius: BorderRadius.circular(8),
          color: selected
              ? context.accent.withValues(alpha: .11)
              : Colors.transparent,
          child: InkWell(
            onTap: () {
              if (drawer) Navigator.pop(context);
              go(i);
            },
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 44,
              child: Row(
                mainAxisAlignment: wide
                    ? MainAxisAlignment.start
                    : MainAxisAlignment.center,
                children: [
                  if (wide) gap(15),
                  Icon(icons[i], color: color, size: 21),
                  if (wide) ...[
                    gap(13),
                    Text(
                      sections[i],
                      style: TextStyle(
                        fontSize: 15,
                        color: color,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget sidebar(bool wide, {bool drawer = false}) => Container(
    padding: EdgeInsets.symmetric(horizontal: wide ? 13 : 9, vertical: 14),
    width: wide ? 192 : 68,
    decoration: BoxDecoration(
      color: context.rail,
      border: Border(right: BorderSide(color: context.line)),
    ),
    child: Column(
      children: [
        SizedBox(
          height: 55,
          child: Row(
            mainAxisAlignment: wide
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              if (wide) gap(10),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: context.accent,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.monitor_heart_outlined,
                  color: context.colors.onPrimary,
                  size: 24,
                ),
              ),
              if (wide) ...[
                gap(10),
                const Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'NetDiag',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.6,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        gap(18),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              for (var i = 0; i < 4; i++) nav(i, wide, drawer),
              gap(11),
              const Divider(),
              gap(14),
              for (var i = 4; i < 7; i++) nav(i, wide, drawer),
            ],
          ),
        ),
        if (wide)
          Padding(
            padding: const EdgeInsets.only(left: 15, bottom: 9),
            child: Row(
              children: [
                Text(
                  'v0.1.0',
                  style: TextStyle(fontSize: 12, color: context.muted),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '退出 NetDiag',
                  onPressed: widget.tray.quit,
                  icon: Icon(
                    Icons.power_settings_new_rounded,
                    size: 19,
                    color: context.muted,
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    final mobile = w < 660, wide = w >= 1050;
    final inset = mobile ? 16.0 : 28.0;
    final active = m.adapter?['up'] == true;
    final state = m.paused
        ? '已暂停'
        : m.enabled.isEmpty
        ? '无启用目标'
        : active
        ? '监控中'
        : m.network.isEmpty
        ? '接口未知'
        : '无默认路由';
    final enabled = m.enabled.isNotEmpty;
    void mark() {
      m.mark();
      toast(
        context,
        m.warning ?? (m.paused ? '已标记，监控仍暂停' : '已标记并请求补测，可在历史记录中查看'),
      );
    }

    Future<void> run() async {
      go(2);
      await m.inspect();
    }

    return Scaffold(
      drawer: mobile
          ? Drawer(
              width: 213,
              child: SafeArea(child: sidebar(true, drawer: true)),
            )
          : null,
      body: SafeArea(
        child: Row(
          children: [
            if (!mobile) sidebar(wide),
            Expanded(
              child: Column(
                children: [
                  Container(
                    height: 76,
                    padding: EdgeInsets.symmetric(
                      horizontal: mobile ? 6 : inset,
                    ),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: context.line)),
                    ),
                    child: Row(
                      children: [
                        if (mobile)
                          Builder(
                            builder: (ctx) => IconButton(
                              tooltip: '导航',
                              onPressed: () => Scaffold.of(ctx).openDrawer(),
                              icon: const Icon(Icons.menu),
                            ),
                          ),
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  sections[page],
                                  style: TextStyle(
                                    fontSize: mobile ? 18 : 23,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (!mobile) ...[
                                gap(18),
                                dot(
                                  m.paused || !enabled
                                      ? context.muted
                                      : active
                                      ? context.good
                                      : context.warn,
                                ),
                                gap(7),
                                Text(
                                  state,
                                  style: TextStyle(
                                    color: context.muted,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (w >= 995 && m.samples.isNotEmpty)
                          Text(
                            '更新于 ${clock(m.samples.last.at)}',
                            style: TextStyle(
                              color: context.muted,
                              fontSize: 12,
                            ),
                          ),
                        gap(8),
                        IconButton(
                          onPressed: widget.tray.toggle,
                          tooltip: m.paused ? '恢复监控' : '暂停监控',
                          icon: Icon(
                            m.paused
                                ? Icons.play_circle_outline_rounded
                                : Icons.pause_circle_outline_rounded,
                            color: context.muted,
                          ),
                        ),
                        if (page != 5) ...[
                          gap(7),
                          if (mobile)
                            IconButton(
                              tooltip: '刚才卡了一下',
                              onPressed: mark,
                              icon: const Icon(Icons.bookmark_add_outlined),
                            )
                          else
                            OutlinedButton.icon(
                              onPressed: mark,
                              icon: const Icon(
                                Icons.bookmark_add_outlined,
                                size: 19,
                              ),
                              label: const Text('刚才卡了一下'),
                            ),
                          if (page != 2) ...[
                            gap(10),
                            if (mobile)
                              IconButton(
                                tooltip: '深度诊断',
                                onPressed: m.busy || !enabled ? null : run,
                                icon: Icon(
                                  Icons.troubleshoot,
                                  color: context.accent,
                                ),
                              )
                            else
                              FilledButton.icon(
                                onPressed: m.busy || !enabled ? null : run,
                                icon: const Icon(Icons.troubleshoot, size: 19),
                                label: Text(m.busy ? '检测中' : '深度诊断'),
                              ),
                          ],
                        ],
                      ],
                    ),
                  ),
                  if (m.warning != null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        m.warning!,
                        style: TextStyle(color: context.colors.error),
                      ),
                    ),
                  Expanded(
                    child: SingleChildScrollView(
                      key: ValueKey(page),
                      padding: EdgeInsets.fromLTRB(inset, 23, inset, 28),
                      child: SizedBox(
                        width: double.infinity,
                        child: switch (page) {
                          0 => Overview(m, go),
                          1 => Realtime(m),
                          2 => Diagnosis(m),
                          3 => HistoryPage(m),
                          4 => TargetsPage(m),
                          5 => const Lab(),
                          _ => SettingsPage(m, widget.tray),
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
