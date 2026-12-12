import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/monitoring/monitor.dart';
import 'package:netdiag/storage/history.dart';

const _gateway = Target(
  id: 'gateway',
  name: '默认网关',
  host: '@gateway',
  protocol: Protocol.icmp,
  region: Region.gateway,
);
const _dns = Target(
  id: 'private-id',
  name: 'private-name',
  host: 'private.test',
  protocol: Protocol.dns,
  dnsServer: '192.0.2.88',
  path: '/private-path',
  group: 'private-group',
);

class _Platform implements NetworkPlatform {
  int index = 1;
  @override
  Future<Map<String, dynamic>> snapshot() async => {
    'defaultIndex': index,
    'gateway': '192.0.2.$index',
    'interfaces': [
      {'index': index, 'rx': 42, 'tx': 45},
    ],
  };
  @override
  Future<Sample> ping(Target target, CancelToken token) =>
      throw StateError('测试必须使用注入的探测器');
}

class _Probe implements Probe {
  final calls = <Target>[];
  bool block = false, simulate = false;
  int cancelled = 0;
  @override
  Future<Sample> run(Target target, CancelToken token) async {
    calls.add(target);
    if (block) {
      await token.whenCancelled;
      cancelled++;
      token.check();
    }
    return Sample(
      target: target,
      at: DateTime.now().toUtc(),
      outcome: Outcome.ok,
      ms: 10,
      simulated: simulate,
    );
  }
}

void main() {
  late History db;
  late Monitor monitor;
  late Directory folder;
  late _Probe probe;
  late _Platform platform;
  setUp(() {
    db = History.openAt(':memory:');
    folder = Directory.systemTemp.createTempSync('netdiag-test-');
    platform = _Platform();
    probe = _Probe();
    monitor = Monitor(db, platform, probe, [_gateway], folder);
  });
  tearDown(() async {
    await monitor.shutdown();
    await folder.delete(recursive: true);
  });

  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await monitor.scheduler.idle;
  }

  test('手动标记保留此前三分钟证据，补测结果与事件前后记录关联', () async {
    await monitor.readNetwork();
    final now = Monitor.now();
    void write(int seconds, double ms) => db.write(
      Sample(
        target: _dns,
        at: now.add(Duration(seconds: seconds)),
        outcome: Outcome.ok,
        ms: ms,
      ),
    );
    write(-200, 12);
    write(-100, 750);
    write(-22, 650);
    monitor.mark();
    await settle();
    expect(probe.calls.single.host, '192.0.2.1');
    final event = monitor.events.single;
    expect(event.kind, 'manual');
    expect(event.title, '刚才卡了一下');
    expect(db.findings(event.id).single['code'], 'dnsSlow');
    db.write(
      Sample(
        target: _dns,
        at: event.at.add(const Duration(seconds: 45)),
        outcome: Outcome.ok,
        ms: 23,
      ),
    );
    db.write(
      Sample(
        target: _dns,
        at: event.at.add(const Duration(seconds: 190)),
        outcome: Outcome.ok,
        ms: 99,
      ),
    );
    expect(monitor.around(event).map((r) => r.ms), [750, 650, 10, 23]);
    final file = await monitor.export(event: event);
    final report = jsonDecode(await file.readAsString());
    expect(report['samples'], 4);
    expect(report['event']['before'], 2);
    expect(report['event']['after'], 2);
    expect(report['beforeFindings'].single['code'], 'dnsSlow');
    expect(report['afterFindings'].single['code'], 'insufficient');
    expect(
      report['beforeFindings'].single['evidence'].first['target'],
      report['measurements'][0]['target'],
    );
    monitor.mark();
    await settle();
    expect(monitor.events, hasLength(2));
    expect(monitor.events.first.id, isNot(event.id));
  });

  for (final invalid in ['future', 'malformed']) {
    test('数据库异常不会恢复默认公网探测 $invalid', () async {
      final history = History.openAt('${folder.path}/netdiag.db');
      if (invalid == 'future') {
        history.db.userVersion = 9;
      } else {
        history.set('theme', 'invalid');
      }
      history.close();
      final recovery = Monitor.open(folder, platform, probe, [_dns]);
      addTearDown(recovery.shutdown);
      await recovery.start();
      expect(recovery.warning, isNotNull);
      expect(recovery.paused, isTrue);
      expect(probe.calls, isEmpty);
      await recovery.shutdown();
    });
  }

  test('暂停中止在途任务，暂停标记不补测，恢复及退出不遗留任务', () async {
    probe.block = true;
    await monitor.start();
    expect(monitor.scheduler.running, 1);
    await monitor.setPaused(true);
    await settle();
    expect(probe.cancelled, 1);
    expect(db.setting('paused'), isTrue);
    expect(monitor.samples, isEmpty);
    monitor.mark();
    await settle();
    expect(monitor.events.single.kind, 'manual');
    expect(probe.calls, hasLength(1));
    probe.block = false;
    platform.index = 2;
    await monitor.setPaused(false);
    await settle();
    expect(db.setting('paused'), isFalse);
    expect(monitor.samples.single.ms, 10);
    expect(probe.calls, hasLength(2));
    expect(probe.calls.last.host, '192.0.2.2');
    expect(monitor.events.first.kind, 'network');
    probe.block = true;
    final pending = monitor.inspect();
    await monitor.shutdown();
    await pending;
    expect(probe.cancelled, 2);
    expect(monitor.scheduler.running, 0);
    expect(monitor.scheduler.pending, 0);
    expect(monitor.scheduler.submit(_gateway), isFalse);
  });

  test('切换默认网络清空实时窗口，保留旧网关记录并重置流量基准', () async {
    await monitor.start();
    await settle();
    expect(monitor.samples.single.target.host, '192.0.2.1');
    await monitor.readNetwork();
    expect(monitor.events, isEmpty);
    platform.index = 2;
    await monitor.readNetwork();
    expect(monitor.events.single.kind, 'network');
    expect(monitor.samples, isEmpty);
    expect(monitor.rx, isNull);
    expect(monitor.tx, isNull);
    expect(monitor.adapter?['index'], 2);
    await monitor.inspect();
    expect(monitor.samples.single.target.host, '192.0.2.2');
    expect(monitor.around(monitor.events.single).map((s) => s.target.host), [
      '192.0.2.1',
      '192.0.2.2',
    ]);
    expect(
      monitor.around(monitor.events.single).map((s) => s.environment).toSet(),
      hasLength(2),
    );
    await monitor.readNetwork();
    expect(monitor.events, hasLength(1));
  });

  test('模拟结果不进入实时窗口、存储或导出，清除历史保留配置', () async {
    probe.simulate = true;
    await monitor.readNetwork();
    await monitor.inspect();
    expect(monitor.samples, isEmpty);
    await monitor.setPaused(true);
    monitor.mark();
    expect(monitor.around(monitor.events.single), isEmpty);
    expect(
      jsonDecode(await (await monitor.export()).readAsString())['samples'],
      0,
    );
    monitor.configure(dns: 600, days: 3);
    monitor.clear();
    expect(monitor.events, isEmpty);
    expect(db.events(), isEmpty);
    expect(db.setting('dnsLimit'), 600);
    expect(db.setting('retention'), 3);
    expect(db.setting('paused'), isTrue);
  });

  test('报告默认剔除地址、配置及任意文本，诊断与测量目标编号一致', () async {
    final now = Monitor.now();
    db.write(
      Sample(
        target: _gateway,
        at: now.subtract(const Duration(seconds: 45)),
        outcome: Outcome.ok,
        ms: 8,
      ),
    );
    for (final offset in [40, 20]) {
      db.write(
        Sample(
          target: _dns,
          at: now.subtract(Duration(seconds: offset)),
          outcome: Outcome.ok,
          ms: 800,
          addresses: const ['192.0.2.99'],
          path: 'private-route',
          detail: 'private-detail',
          stages: const {'dns': 800, 'private-key': 10},
        ),
      );
    }
    final output = await (await monitor.export()).readAsString();
    expect(output, isNot(contains('private')));
    expect(output, isNot(contains('192.0.2.')));
    expect(output, isNot(contains('@gateway')));
    final report = jsonDecode(output);
    expect(report['redacted'], isTrue);
    final evidence = report['findings'].single['evidence'].first;
    expect(evidence['target'], report['measurements'][1]['target']);
    expect(evidence['target'], isNot(report['measurements'][0]['target']));
    expect(evidence['stages'], {'dns': 800});
    expect(
      await (await monitor.export(redacted: false)).readAsString(),
      contains('private.test'),
    );
  });
}
