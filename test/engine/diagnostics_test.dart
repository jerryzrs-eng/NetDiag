import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/diagnostics/diagnostics.dart';
import 'package:netdiag/simulation/simulation.dart';

import 'fixtures.dart';

void main() {
  test('跨层异常只取观测时段交集，错时出现的症状单独报告', () {
    final dns = service('resolver.test', Protocol.dns);
    final app = service('app.test', Protocol.tls);
    final slow = [for (var i = 0; i < 3; i++) point(i, target: dns, ms: 800)];
    final later = [
      for (var i = 3; i < 5; i++)
        point(i, target: app, outcome: Outcome.tlsError),
    ];
    final separate = diagnose([...slow, ...later]);
    expect(
      separate.map((f) => f.code),
      unorderedEquals(['dnsSlow', 'tlsFailure']),
    );
    final combined = diagnose([
      ...slow,
      point(1, target: app, outcome: Outcome.tlsError),
      ...later,
    ]);
    expect(combined.first.code, 'multiple');
    expect(combined.first.at, slow[1].at);
    expect(combined.first.duration, const Duration(seconds: 5));
  });

  final app = service('service.test', Protocol.https);
  List<Sample> request(
    Map<String, double> stages, {
    Outcome result = Outcome.ok,
    int? status,
  }) => [
    for (var i = 0; i < 4; i++)
      point(
        i,
        target: app,
        stages: stages,
        outcome: result,
        status: status,
        ms: 6000,
      ),
  ];
  test('未测量阶段保持未知，总耗时不能替代分阶段数据', () {
    for (final stages in <Map<String, double>>[
      {'total': 9000},
      {'ttfb': 1400},
      {'tcp': 800},
      {'tls': 1000},
      {'tcp': 15, 'ttfb': 1800},
    ]) {
      expect(diagnose(request(stages)).single.code, 'insufficient');
    }
    expect(diagnose(request({'dns': 120, 'tcp': 600})).single.code, 'tcpSlow');
    expect(
      diagnose(
        request({'dns': 120, 'tcp': 600}),
        thresholds: const Thresholds(tcpMs: 700),
      ).single.code,
      'insufficient',
    );
    expect(diagnose(request({'tcp': 40, 'tls': 800})).single.code, 'tlsSlow');
    expect(
      diagnose(request({'tcp': 40, 'tls': 300, 'ttfb': 1800})).single.code,
      'ttfbSlow',
    );
    expect(
      diagnose(request({'tcp': 40, 'tls': 900, 'ttfb': 1800})).single.code,
      'tlsSlow',
    );
  });
  test('不把应用拒绝、服务失败、单目标故障误判为断网', () {
    for (final code in [401, 403]) {
      final finding = diagnose(
        request({}, result: Outcome.denied, status: code),
      ).single;
      expect(finding.code, 'denied');
      expect(finding.evidence.first.statusCode, code);
      expect(finding.at, DateTime.utc(2025));
      expect(finding.duration, const Duration(seconds: 15));
    }
    expect(
      diagnose(request({}, result: Outcome.httpError, status: 500)).single.code,
      'service',
    );
    expect(
      diagnose(request({}, result: Outcome.timeout)).single.code,
      'service',
    );
    expect(
      diagnose([for (var i = 0; i < 6; i++) point(i, outcome: Outcome.timeout)])
          .single
          .code,
      'noEcho',
    );
  });
  test('单个公网目标不足以定位出口，冲突证据降低置信', () {
    final gw = service('router.test', Protocol.icmp, region: Region.gateway);
    final pub = service(
      'external.test',
      Protocol.icmp,
      region: Region.domestic,
    );
    final one = [
      for (var i = 0; i < 6; i++) point(i, target: gw),
      for (var i = 0; i < 6; i++) point(i, outcome: Outcome.timeout),
    ];
    expect(diagnose(one).map((f) => f.code), isNot(contains('uplink')));
    final both = [
      ...one,
      for (var i = 0; i < 6; i++)
        point(i, target: pub, outcome: Outcome.timeout),
    ];
    final finding = diagnose(both).first;
    expect(finding.code, 'uplink');
    expect(finding.evidence.map((r) => r.target.host).toSet(), hasLength(3));
    expect(finding.confidence, '中');
    final conflict = diagnose([
      ...both,
      for (var i = 0; i < 6; i++)
        point(
          i,
          target: service('site.test', Protocol.https, region: Region.domestic),
        ),
    ]).first;
    expect(conflict.code, 'uplink');
    expect(conflict.confidence, '低');
    expect(conflict.conflicts, isNotEmpty);
  });
  test('避免用单目标或单协议推断整体中断', () {
    final sameHost = service('node.test', Protocol.tcp);
    final second = service('second.test', Protocol.icmp);
    final data = [
      for (var i = 0; i < 4; i++) point(i, outcome: Outcome.timeout),
    ];
    for (final other in [sameHost, second]) {
      expect(
        diagnose([
          ...data,
          for (var i = 0; i < 4; i++)
            point(i, target: other, outcome: Outcome.timeout),
        ]).map((f) => f.code),
        isNot(contains('outage')),
      );
    }
    final global = service(
      'international.test',
      Protocol.icmp,
      region: Region.global,
    );
    expect(
      diagnose([
        for (var i = 0; i < 8; i++) point(i),
        for (var i = 0; i < 8; i++) point(i, target: global, ms: 300),
      ]).single.code,
      'normal',
    );
  });
  test('负载对比仅接受同一序列显式提供的空闲记录', () {
    final loaded = [for (var i = 1; i < 10; i++) point(i, ms: 120)];
    final idle = [for (var i = 1; i < 10; i++) point(i, ms: 15)];
    expect(diagnose(loaded, idleSamples: idle).single.code, 'queue');
    expect(diagnose(loaded).single.code, 'insufficient');
    expect(
      diagnose(loaded, idleSamples: idle.take(2)).single.code,
      'insufficient',
    );
    expect(
      diagnose(
        loaded,
        idleSamples: [for (var i = 1; i < 10; i++) point(i, path: 'other')],
      ).single.code,
      'insufficient',
    );
  });
  test('P95 与 P99 尾延迟规则，恒定延迟与样本过少不触发', () {
    for (final size in [20, 100]) {
      final data = [
        for (var i = 0; i < size; i++) point(i, ms: i < 2 ? 450 : 15),
      ];
      expect(diagnose(data).map((f) => f.code), contains('tail'));
      expect(
        diagnose(data.take(19)).map((f) => f.code),
        isNot(contains('tail')),
      );
    }
    expect(
      diagnose([for (var i = 0; i < 25; i++) point(i, ms: 450)]).single.code,
      'latency',
    );
  });
  test('原始数据、错误和受限能力均不足时明确提示，取消本身不构成故障', () {
    expect(diagnose([]).single.severity, Severity.unknown);
    final dns = service('dns.test', Protocol.dns);
    expect(
      diagnose([
        point(0, target: dns, outcome: Outcome.cancelled),
        point(1, target: dns, outcome: Outcome.servfail),
      ]).single.code,
      'insufficient',
    );
    for (final outcome in [
      Outcome.cancelled,
      Outcome.unsupported,
      Outcome.error,
    ]) {
      expect(
        diagnose([point(0, outcome: outcome), point(1, outcome: outcome)])
            .single
            .code,
        'insufficient',
      );
    }
  });
  test('默认导出剔除目标、解析地址、路径和详情中的自由文本', () {
    const secret = 'private-value';
    final result = diagnose([
      for (var i = 1; i <= 3; i++)
        point(
          i,
          target: service('$secret.test', Protocol.dns),
          ms: 500,
          detail: secret,
          addresses: const [secret],
          path: secret,
          stages: const {'dns': 500, secret: 12},
        ),
    ]).single;
    expect(jsonEncode(result), isNot(contains(secret)));
    expect(jsonEncode(result.toJson(redacted: false)), contains(secret));
    expect(result.toJson()['code'], 'dnsSlow');
  });
  test('混合输入忽略模拟数据，避免模拟异常进入真实判断', () {
    final real = [
      for (var i = 0; i < 4; i++) point(i),
      ...request({'tcp': 12, 'tls': 30}),
    ];
    final synthetic = simulate(Scenario.intermittent);
    final finding = diagnose([...real, ...synthetic]).single;
    expect(finding.code, 'normal');
    expect(finding.evidence.every((r) => !r.simulated), isTrue);
  });
}
