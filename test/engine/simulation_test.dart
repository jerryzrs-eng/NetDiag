import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/diagnostics/diagnostics.dart';
import 'package:netdiag/simulation/simulation.dart';
import 'package:netdiag/statistics/statistics.dart';

void main() {
  const expected = {
    Scenario.normal: 'normal',
    Scenario.highLatency: 'latency',
    Scenario.randomLoss: 'loss',
    Scenario.burstLoss: 'loss',
    Scenario.jitter: 'jitter',
    Scenario.slowDns: 'dnsSlow',
    Scenario.dnsFailure: 'dnsFailure',
    Scenario.tcpFailure: 'tcpFailure',
    Scenario.slowTls: 'tlsSlow',
    Scenario.tlsFailure: 'tlsFailure',
    Scenario.slowTtfb: 'ttfbSlow',
    Scenario.lan: 'lan',
    Scenario.international: 'international',
    Scenario.intermittent: 'outage',
    Scenario.dualStack: 'ipv6',
    Scenario.multiple: 'multiple',
    Scenario.insufficient: 'insufficient',
    Scenario.conflicting: 'conflict',
    Scenario.silentIcmp: 'icmpSilent',
    Scenario.fakeIp: 'normal',
    Scenario.singleService: 'singleService',
    Scenario.switchNetwork: 'normal',
    Scenario.sleep: 'normal',
    Scenario.recovery: 'normal',
  };
  for (final scenario in Scenario.values) {
    test('离线模拟 · ${scenario.label}', () {
      final samples = simulate(scenario);
      expect(samples.every((s) => s.simulated), isTrue);
      expect(samples.where((s) => !s.ok).every((s) => s.ms == null), isTrue);
      expect(jsonEncode(samples), jsonEncode(simulate(scenario)));
      final findings = diagnose(samples);
      expect(findings.map((f) => f.code), contains(expected[scenario]));
      for (final f in findings) {
        expect(f.at, isNotNull);
        expect(f.duration.isNegative, isFalse);
        expect(f.evidence, isNotEmpty);
        expect(f.evidence.every(samples.contains), isTrue);
        expect(f.conflicts.every(samples.contains), isTrue);
        expect(
          [f.check, f.advice, f.alternative].every((t) => t.isNotEmpty),
          isTrue,
        );
        expect(['低', '中', '高'], contains(f.confidence));
      }
    });
  }

  test('正常链路多轮不同种子均无异常', () {
    for (var i = 0; i < 40; i++) {
      final data = simulate(Scenario.normal, seed: i, count: 20);
      expect(diagnose(data).single.severity, Severity.normal);
      expect(qualityScore(data), 100);
    }
  });

  test('冲突与回显静默保留反例，不判断整体断网', () {
    for (final scenario in [Scenario.silentIcmp, Scenario.conflicting]) {
      final findings = diagnose(simulate(scenario));
      expect(findings.single.severity, Severity.unknown);
      expect(
        findings.single.conflicts.any(
          (s) => s.ok && s.target.protocol == Protocol.https,
        ),
        isTrue,
      );
    }
    expect(qualityScore(simulate(Scenario.silentIcmp)), 100);
  });

  test('故障恢复、网络切换与休眠空窗', () {
    final data = simulate(Scenario.recovery, count: 32);
    expect(
      diagnose(
        data.where(
          (s) => s.at.isBefore(data.first.at.add(const Duration(seconds: 80))),
        ),
      ).single.code,
      'outage',
    );
    expect(diagnose(data).single.code, 'normal');
    final switched = simulate(Scenario.switchNetwork);
    expect(switched.map((s) => s.path).toSet(), hasLength(2));
    expect(qualityScore(switched), 100);
    final slept = simulate(Scenario.sleep);
    expect(
      slept.last.at.difference(slept.first.at),
      const Duration(minutes: 22, seconds: 35),
    );
    expect(slept.every((s) => s.ok), isTrue);
    expect(recentSeries(slept).every((s) => s.length == 16), isTrue);
  });

  test('自定义注入、边界及种子', () {
    final start = DateTime.utc(2026, 7);
    final base = simulate(Scenario.randomLoss, start: start, lossRate: 0);
    expect(base.first.at, start);
    expect(base.every((s) => s.ok), isTrue);
    expect(
      simulate(Scenario.randomLoss, lossRate: 1)
          .where((s) => s.target.id == 'local1')
          .every((s) => s.outcome == Outcome.timeout),
      isTrue,
    );
    expect(
      simulate(Scenario.normal, seed: 7).first.ms,
      isNot(simulate(Scenario.normal, seed: 8).first.ms),
    );
    expect(
      diagnose(simulate(Scenario.slowDns, delayMs: 1)).single.code,
      'normal',
    );
    expect(() => simulate(Scenario.normal, count: 0), throwsRangeError);
    expect(() => simulate(Scenario.normal, lossRate: 2), throwsArgumentError);
    expect(
      () => simulate(Scenario.normal, delayMs: double.nan),
      throwsArgumentError,
    );
  });

  test('可注入 Probe，虚拟时钟可控，取消不消费样本', () async {
    final clock = VirtualClock();
    final Probe probe = SimulationProbe(Scenario.normal, clock: clock);
    final targets = labTargets(Scenario.normal);
    await expectLater(
      probe.run(targets.first, CancelToken()..cancel()),
      throwsA(isA<CancelledException>()),
    );
    final one = await probe.run(targets.first, CancelToken());
    final reference = simulate(Scenario.normal).first;
    expect(one.toJson(), reference.toJson());
    clock.advance(const Duration(seconds: 7));
    expect(
      (await probe.run(
        targets.last,
        CancelToken(),
      )).at.difference(one.at).inSeconds,
      7,
    );
    expect(
      () => clock.advance(const Duration(seconds: -1)),
      throwsArgumentError,
    );
  });
}
