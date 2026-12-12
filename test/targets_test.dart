import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/monitoring/monitor.dart';
import 'package:netdiag/storage/history.dart';
import 'package:netdiag/ui/style.dart';
import 'package:netdiag/ui/targets.dart';

const local = Target(
  id: 'local',
  name: '本地站点',
  group: '测试组',
  host: 'example.test',
  protocol: Protocol.https,
);

class _Fixture implements NetworkPlatform, Probe {
  final calls = <Target>[];
  @override
  Future<Map<String, dynamic>> snapshot() async => {'gateway': '192.0.2.1'};
  @override
  Future<Sample> ping(Target target, CancelToken token) =>
      throw StateError('unexpected');
  @override
  Future<Sample> run(Target target, CancelToken token) async {
    calls.add(target);
    return Sample(
      target: target,
      at: Monitor.now(),
      outcome: Outcome.ok,
      ms: 17,
    );
  }
}

Finder input(String label) => find.byKey(ValueKey(label));

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> choose(WidgetTester tester, String label, String value) async {
  await tap(tester, input(label));
  await tap(tester, find.text(value).last);
}

void main() {
  late Monitor monitor;
  late _Fixture fixture;

  Future<void> mount(
    WidgetTester tester,
    List<Target> targets, {
    bool narrow = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = narrow
        ? const Size(320, 550)
        : const Size(1100, 760);
    addTearDown(tester.view.reset);
    final store = History.openAt(':memory:')..set('paused', true);
    fixture = _Fixture();
    monitor = Monitor(store, fixture, fixture, targets, Directory.systemTemp);
    addTearDown(monitor.shutdown);
    await monitor.readNetwork();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme(narrow ? Brightness.dark : Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: TargetsPage(monitor),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('添加并编辑 DNS 目标，分组、地址族和探测参数写入配置', (tester) async {
    await mount(tester, []);
    await tap(tester, find.text('添加目标'));
    await tester.enterText(input('目标名称'), '实验解析');
    await tester.enterText(input('分组'), '专用解析');
    await tester.enterText(input('IP 或域名'), 'Example.Test');
    await choose(tester, '协议', 'DNS');
    await choose(tester, '解析方式', 'UDP');
    await choose(tester, '地址族', 'IPv6');
    await tester.enterText(input('DNS 服务器 IP'), '192.0.2.53');
    await tester.enterText(input('端口'), '5353');
    await tester.enterText(input('间隔（秒）'), '45');
    await tester.enterText(input('超时（毫秒）'), '1200');
    await tap(tester, find.text('保存'));
    final target = monitor.targets.single;
    expect(target.host, 'example.test');
    expect(target.name, '实验解析');
    expect(target.group, '专用解析');
    expect(target.protocol, Protocol.dns);
    expect(target.dnsMode, DnsMode.udp);
    expect(target.dnsServer, '192.0.2.53');
    expect(target.port, 5353);
    expect(target.family, Family.ipv6);
    expect(target.intervalSec, 45);
    expect(target.timeoutMs, 1200);
    expect(find.text('专用解析'), findsOneWidget);
    expect(monitor.store.setting('targets'), [target.toJson()]);
    await tap(tester, find.byTooltip('编辑目标'));
    await choose(tester, '协议', 'HTTP');
    await tester.enterText(input('分组'), '网站');
    await tap(tester, find.text('保存'));
    final updated = monitor.targets.single;
    expect(updated.id, target.id);
    expect(updated.group, '网站');
    expect(updated.dnsServer, isNull);
    expect(updated.dnsMode, DnsMode.system);
    expect(updated.effectivePort, 80);
    expect(updated.path, '/');
    expect(fixture.calls, isEmpty);
  });

  testWidgets('暂停中单次探测，开关与删除确认互不干扰', (tester) async {
    await mount(tester, [local]);
    await tap(tester, find.byType(Switch));
    expect(monitor.targets.single.enabled, isFalse);
    await tap(tester, find.byTooltip('单次探测'));
    expect(fixture.calls.single.id, local.id);
    expect(monitor.paused, isTrue);
    expect(monitor.targets.single.enabled, isFalse);
    expect(find.text('本地站点 · 正常 · 17 ms'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tap(tester, find.byType(Switch));
    expect(monitor.targets.single.enabled, isTrue);
    await tap(tester, find.byTooltip('删除目标'));
    await tap(tester, find.text('取消'));
    expect(monitor.targets.single.id, local.id);
    await tap(tester, find.byTooltip('删除目标'));
    await tap(tester, find.text('删除'));
    expect(monitor.targets, isEmpty);
    expect(monitor.store.read(DateTime.utc(2000)), hasLength(1));
  });

  testWidgets('窄屏深色模式中拒绝凭据、路径、批量地址、非法端口和采样参数', (tester) async {
    await mount(tester, [local], narrow: true);
    await tap(tester, find.byTooltip('编辑目标'));
    await tester.enterText(input('端口'), '65536');
    await tester.enterText(input('间隔（秒）'), '1');
    await tester.enterText(input('超时（毫秒）'), '0');
    await tap(tester, find.text('保存'));
    expect(find.text('范围 1–65535'), findsOneWidget);
    expect(find.text('范围 2–86400'), findsOneWidget);
    expect(find.text('范围 100–30000'), findsOneWidget);
    await tester.enterText(input('端口'), '443');
    await tester.enterText(input('间隔（秒）'), '30');
    await tester.enterText(input('超时（毫秒）'), '4000');
    for (final invalid in [
      'https://user@example.test',
      'example.test/secret',
      'example.test?arg=1',
      '*.test',
      '192.0.2.0/24',
      '192.0.2.1,192.0.2.2',
      '300.3.4.5',
      'ff02::1',
      '0.0.0.0',
      '@gateway',
    ]) {
      await tester.enterText(input('IP 或域名'), invalid);
      await tap(tester, find.text('保存'));
      expect(find.byType(Dialog), findsOneWidget, reason: invalid);
      expect(monitor.store.setting('targets'), isNull);
    }
    await tester.enterText(input('IP 或域名'), '2001:db8::2');
    await tap(tester, find.text('保存'));
    expect(monitor.targets.single.host, '2001:db8::2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认网关保存动态地址，隐藏不适用的选项并按当前网络探测', (tester) async {
    await mount(tester, [local]);
    await tap(tester, find.byTooltip('编辑目标'));
    await choose(tester, '目标类型', '默认网关');
    expect(input('IP 或域名'), findsNothing);
    expect(input('协议'), findsNothing);
    await tap(tester, find.text('保存'));
    final gateway = monitor.targets.single;
    expect(gateway.host, '@gateway');
    expect(gateway.region, Region.gateway);
    expect(gateway.protocol, Protocol.icmp);
    expect(gateway.port, isNull);
    await tap(tester, find.byTooltip('单次探测'));
    expect(fixture.calls.single.host, '192.0.2.1');
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('空地址旁路由需要先补全地址，取消后保持停用', (tester) async {
    await mount(tester, [
      local.withChanges({'host': '', 'enabled': false}),
    ]);
    expect(find.byTooltip('单次探测'), findsNothing);
    await tap(tester, find.byType(Switch));
    await tap(tester, find.text('取消'));
    expect(monitor.targets.single.enabled, isFalse);
    await tap(tester, find.byType(Switch));
    await tester.enterText(input('IP 或域名'), '192.0.2.2');
    await tap(tester, find.text('保存'));
    expect(monitor.targets.single.enabled, isTrue);
    expect(monitor.targets.single.host, '192.0.2.2');
  });

  testWidgets('达到 64 个目标时隐藏新增入口', (tester) async {
    await mount(
      tester,
      List.generate(64, (i) => local.withChanges({'id': 't$i'})),
    );
    expect(find.text('添加目标'), findsNothing);
    expect(find.text('已达 64 个上限'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
