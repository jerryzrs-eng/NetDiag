import 'dart:math';

import 'package:netdiag/core/models.dart';

enum Scenario {
  normal('正常网络'),
  highLatency('固定高延迟'),
  randomLoss('随机丢包'),
  burstLoss('突发性丢包'),
  jitter('严重延迟抖动'),
  slowDns('DNS 响应缓慢'),
  dnsFailure('DNS 解析失败'),
  tcpFailure('TCP 连接失败'),
  slowTls('TLS 握手缓慢'),
  tlsFailure('TLS 握手失败'),
  slowTtfb('首字节响应缓慢'),
  lan('局域网异常'),
  international('国内正常、国际异常'),
  intermittent('间歇性断网'),
  dualStack('IPv4 正常、IPv6 异常'),
  multiple('多个层级同时异常'),
  insufficient('证据不足'),
  conflicting('检测结果互相矛盾'),
  silentIcmp('ICMP 不响应、HTTPS 正常'),
  fakeIp('Fake-IP 正常解析'),
  singleService('单一服务异常'),
  switchNetwork('网络切换'),
  sleep('系统休眠与恢复'),
  recovery('网络故障恢复');

  const Scenario(this.label);
  final String label;
}

/// The laboratory has no socket, system clock or persistence dependencies.
class VirtualClock {
  VirtualClock([DateTime? start])
    : _now = start?.toUtc() ?? DateTime.utc(2025, 1, 1);
  DateTime _now;
  DateTime get now => _now;
  void advance(Duration delta) {
    if (delta.isNegative) throw ArgumentError.value(delta, 'delta');
    _now = _now.add(delta);
  }
}

/// Reserved documentation addresses and .test names only. Never installed as
/// real targets. A recipe changes the measurements, not the diagnosis.
List<Target> labTargets(Scenario scenario) {
  Target make(
    String id,
    String name,
    String host,
    Protocol protocol, {
    Region region = Region.custom,
    Family family = Family.ipv4,
  }) => Target(
    id: id,
    name: name,
    host: host,
    protocol: protocol,
    region: region,
    intervalSec: 5,
    timeoutMs: 8000,
    family: family,
    group: '模拟实验室',
  );
  final gateway = make(
    'gw',
    '模拟网关',
    '192.0.2.1',
    Protocol.icmp,
    region: Region.gateway,
  );
  if (scenario == Scenario.insufficient) return [gateway];
  return [
    gateway,
    for (var i = 1; i <= 2; i++)
      make(
        'local$i',
        '国内节点 $i',
        '192.0.2.${10 + i}',
        Protocol.icmp,
        region: Region.domestic,
      ),
    for (var i = 1; i <= 2; i++)
      make(
        'intl$i',
        '国际节点 $i',
        '203.0.113.${10 + i}',
        Protocol.icmp,
        region: Region.global,
      ),
    make('resolver', '系统解析', 'resolver.test', Protocol.dns),
    make('socket', '应用建连', 'app.test', Protocol.tcp),
    make('app', '应用服务', 'app.test', Protocol.https, region: Region.domestic),
    make(
      'overseas',
      '国际服务',
      'overseas.test',
      Protocol.https,
      region: Region.global,
    ),
    if (scenario == Scenario.silentIcmp)
      make('echo', '应用回显', 'app.test', Protocol.icmp),
    if (scenario == Scenario.dualStack)
      for (final f in [Family.ipv4, Family.ipv6])
        make(
          'dual-${f.name}',
          f == Family.ipv4 ? '双栈 IPv4' : '双栈 IPv6',
          'dual.test',
          Protocol.tcp,
          family: f,
        ),
  ];
}

class SimulationProbe implements Probe {
  SimulationProbe(
    this.scenario, {
    this.seed = 42,
    this.delayMs = 1800,
    this.lossRate = .35,
    this.rounds = 32,
    VirtualClock? clock,
  }) : clock = clock ?? VirtualClock() {
    if (!delayMs.isFinite || delayMs < 0) {
      throw ArgumentError.value(delayMs, 'delayMs');
    }
    if (!lossRate.isFinite || lossRate < 0 || lossRate > 1) {
      throw ArgumentError.value(lossRate, 'lossRate');
    }
    if (rounds < 1) throw RangeError.value(rounds, 'rounds');
  }

  final Scenario scenario;
  final int seed, rounds;
  final double delayMs, lossRate;
  final VirtualClock clock;
  final Map<String, int> _counters = {};

  @override
  Future<Sample> run(Target target, CancelToken token) async {
    token.check();
    final n = _counters[target.id] ?? 0;
    _counters[target.id] = n + 1;
    return sampleAt(target, n);
  }

  Sample sampleAt(Target target, int round) {
    if (round < 0) throw RangeError.value(round, 'round');
    final id = target.id;
    final phase = round % rounds;
    final switched = scenario == Scenario.switchNetwork && phase >= rounds ~/ 2;
    // A local random sequence per endpoint and round is independent of task
    // scheduling. Do not use Object.hash which is salted between processes.
    final endpoint = id.codeUnits.fold<int>(
      seed,
      (a, b) => (a * 31 + b) & 0x7fffffff,
    );
    final random = Random(endpoint + round * 104729);
    final protocol = target.protocol;
    final global = target.region == Region.global;
    final gateway = target.region == Region.gateway;
    final domestic = target.region == Region.domestic;
    final stages = <String, double>{};
    Sample result(
      Outcome outcome, {
      double? ms,
      int? status,
      List<String> addresses = const [],
    }) {
      final timeout = ms != null && ms > target.timeoutMs;
      return Sample(
        target: target,
        at: clock.now,
        outcome: timeout ? Outcome.timeout : outcome,
        ms: timeout ? null : ms,
        stages: timeout ? const {} : Map.unmodifiable(stages),
        family: target.family,
        path: switched ? 'lab-b' : 'lab-a',
        simulated: true,
        statusCode: timeout ? null : status,
        addresses: timeout ? const [] : addresses,
      );
    }

    final offline = switch (scenario) {
      Scenario.insufficient => true,
      Scenario.intermittent => phase % 8 >= 5,
      Scenario.recovery => phase >= rounds ~/ 8 && phase < rounds ~/ 2,
      Scenario.switchNetwork => !switched,
      Scenario.international => global,
      _ => false,
    };
    if (offline) return result(Outcome.timeout);
    if (scenario == Scenario.dualStack && target.family == Family.ipv6) {
      return result(Outcome.unreachable);
    }

    final noise = random.nextDouble() * 4;
    if (protocol == Protocol.icmp) {
      var ms = gateway
          ? 1 + noise / 4
          : global
          ? 145 + noise
          : 18 + noise;
      if (scenario == Scenario.lan && gateway) {
        if (round % 3 == 0) return result(Outcome.timeout);
        ms += delayMs / 10;
      }
      if (scenario == Scenario.highLatency && domestic) ms = delayMs;
      if ((scenario == Scenario.silentIcmp && id == 'echo') ||
          (scenario == Scenario.randomLoss &&
              id == 'local1' &&
              random.nextDouble() < lossRate) ||
          (scenario == Scenario.burstLoss &&
              id == 'local1' &&
              phase >= rounds * 3 ~/ 4)) {
        return result(Outcome.timeout);
      }
      if (scenario == Scenario.jitter && id == 'local1' && round.isEven) {
        ms += delayMs / 10;
      }
      return result(Outcome.ok, ms: ms);
    }

    if (protocol == Protocol.dns) {
      final slow =
          scenario == Scenario.slowDns || scenario == Scenario.multiple;
      if (scenario == Scenario.dnsFailure) return result(Outcome.servfail);
      final dns = 12 + noise + (slow ? delayMs : 0);
      stages['dns'] = dns;
      return result(
        Outcome.ok,
        ms: dns,
        addresses: [scenario == Scenario.fakeIp ? '198.18.0.42' : '192.0.2.80'],
      );
    }

    stages['dns'] = 8 + noise;
    if ((scenario == Scenario.tcpFailure && target.host == 'app.test') ||
        (scenario == Scenario.conflicting && protocol == Protocol.tcp)) {
      return result(Outcome.refused);
    }
    final tcp = global ? 150 + noise : 25 + noise;
    stages['tcp'] = tcp;
    if (protocol == Protocol.tcp) return result(Outcome.ok, ms: tcp);

    if (protocol != Protocol.http) {
      if (scenario == Scenario.tlsFailure && !global) {
        return result(Outcome.tlsError);
      }
      final slow =
          scenario == Scenario.slowTls || scenario == Scenario.multiple;
      final tls = tcp + 5 + (slow && !global ? delayMs : 0);
      stages['tls'] = tls;
      if (protocol == Protocol.tls) return result(Outcome.ok, ms: tls);
    }
    stages['send'] = .5;
    stages['ttfb'] =
        tcp + 12 + (scenario == Scenario.slowTtfb && !global ? delayMs : 0);
    stages['download'] = 1;
    final total = stages.values.fold<double>(0, (a, b) => a + b);
    stages['total'] = total;
    if (scenario == Scenario.singleService && !global) {
      return result(Outcome.httpError, status: 503);
    }
    return result(Outcome.ok, ms: total, status: 200);
  }
}

List<Sample> simulate(
  Scenario scenario, {
  int seed = 42,
  int count = 32,
  double delayMs = 1800,
  double lossRate = .35,
  DateTime? start,
}) {
  if (count < 1 || count > 10000) {
    throw RangeError.range(count, 1, 10000, 'count');
  }
  final probe = SimulationProbe(
    scenario,
    seed: seed,
    rounds: count,
    delayMs: delayMs,
    lossRate: lossRate,
    clock: VirtualClock(start),
  );
  final targets = labTargets(scenario);
  final records = <Sample>[];
  final n = scenario == Scenario.insufficient ? 1 : count;
  for (var i = 0; i < n; i++) {
    if (scenario == Scenario.sleep && i == n ~/ 2) {
      probe.clock.advance(const Duration(minutes: 20));
    }
    for (final target in targets) {
      records.add(probe.sampleAt(target, i));
    }
    probe.clock.advance(const Duration(seconds: 5));
  }
  return records;
}
