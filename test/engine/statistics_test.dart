import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/statistics/statistics.dart';

import 'fixtures.dart';

void main() {
  test('解析超时没有发送回显，丢包率不计该样本', () {
    final row = point(0, outcome: Outcome.timeout, failedStage: 'dns');
    expect(Stats.of([row]).lossRate, isNull);
    expect(
      Stats.of([
        row,
        point(1),
        point(2, outcome: Outcome.timeout, failedStage: 'icmp'),
      ]).lossRate,
      .5,
    );
  });
  test('环境段按全局时间隔离，默认路径 unknown 不代表同一网络', () {
    final other = service('second.test', Protocol.tcp);
    final a = [for (var i = 0; i < 3; i++) point(i, environment: 'a', ms: 500)];
    final b = [
      for (var i = 3; i < 6; i++) point(i, target: other, environment: 'b'),
    ];
    final back = point(6, environment: 'a', ms: 17);
    expect(samePath(back, point(7, environment: 'b')), isFalse);
    expect(seriesKey(back), isNot(seriesKey(point(7, environment: 'b'))));
    expect(qualityScore([...a, ...b]), isNull);
    final rows = [back, ...b, ...a, point(9, simulated: true)];
    expect(recentSeries(rows).single.single, back);
    expect(Stats.of(rows).mean, 17);
    expect(Stats.of(rows).count, 1);
  });
  test('按时间排序并只统计最近目标与协议', () {
    final s = Stats.of([
      point(3, ms: 2),
      point(0, ms: 1),
      point(1, ms: 1),
      point(2, ms: 20),
      point(
        1,
        target: service('b.test', Protocol.https),
        outcome: Outcome.timeout,
      ),
      point(2, target: endpoint.withChanges({'protocol': 'tcp'}), ms: 900),
    ]);
    expect(s.count, 4);
    expect(s.current, 2);
    expect(s.min, 1);
    expect(s.max, 20);
    expect(s.median, 1.5);
    expect(s.mean, 6);
    expect(s.jitter, closeTo(37 / 3, 1e-10));
    expect(s.successRate, 1);
    expect(s.availability, 1);
    expect(s.lossRate, 0);
  });
  test('失败不填零，Jitter 不跨越失败样本和休眠空窗', () {
    final s = Stats.of([
      point(0, ms: 10),
      point(1, ms: 20),
      point(2, outcome: Outcome.timeout),
      point(3, ms: 90),
      point(40, ms: 1000),
      point(41, ms: 980),
      point(42, outcome: Outcome.timeout),
      point(43, outcome: Outcome.unreachable),
    ]);
    expect(s.current, isNull);
    expect(s.count, 8);
    expect(s.successes, 5);
    expect(s.successRate, .625);
    expect(s.jitter, 15);
    expect(s.lossRate, 2 / 7);
    expect(s.min, 10);
    expect(s.consecutiveFailures, 2);
    expect(s.failureDuration.inSeconds, 5);
    expect(
      Stats.of([
        point(0, outcome: Outcome.timeout),
        point(200, outcome: Outcome.timeout),
      ]).consecutiveFailures,
      1,
    );
  });
  test('百分位最近秩与样本量边界', () {
    final records = [for (var i = 1; i <= 100; i++) point(i, ms: i.toDouble())];
    final full = Stats.of(records);
    expect(full.median, 50.5);
    expect(full.p95, 95);
    expect(full.p99, 99);
    expect(Stats.of(records.take(19)).p95, isNull);
    expect(Stats.of(records.take(20)).p95, 19);
    expect(Stats.of(records.take(99)).p99, isNull);
    expect(Stats.of(records.take(3)).median, 2);
    expect(
      Stats.of([...records.take(19), point(20, outcome: Outcome.timeout)]).p95,
      isNull,
    );
    expect(Stats.of(records, window: 2).mean, 99.5);
    expect(() => Stats.of(records, window: 0), throwsRangeError);
  });
  test('空结果、未知操作错误、暂停和不可用能力均不伪装成测量值', () {
    final s = Stats.of([
      point(0, outcome: Outcome.unsupported),
      point(1, outcome: Outcome.error),
      point(2, outcome: Outcome.cancelled),
    ]);
    expect(s.count, 0);
    expect(s.mean, isNull);
    expect(s.current, isNull);
    expect(s.successRate, isNull);
    expect(s.jitter, isNull);
    expect(s.lossRate, isNull);
    expect(Stats.of([]).consecutiveFailures, 0);
    expect(Stats.of([point(0, ms: 0)]).current, 0);
    expect(Stats.of([point(0, ms: null)]).mean, isNull);
  });
  test('目标编辑、地址族、路径与模拟标记均隔离', () {
    final s = Stats.of([
      point(0, ms: 100, target: endpoint.withChanges({'host': 'old.test'})),
      point(1, ms: 200, path: 'proxy'),
      point(2, ms: 300, simulated: true),
      point(3, ms: 400, family: Family.ipv6),
      point(4, ms: 500, target: endpoint.withChanges({'port': 9000})),
      point(5, ms: 7),
    ]);
    expect(s.count, 1);
    expect(s.mean, 7);
    expect(s.jitter, isNull);
  });
  test('401、403、503 区分应用成功与收到响应，TCP/HTTP 失败不记作 ICMP 丢包', () {
    final target = service('app.test', Protocol.https);
    final s = Stats.of([
      point(0, target: target, status: 401, outcome: Outcome.denied),
      point(1, target: target, status: 403, outcome: Outcome.denied),
      point(2, target: target, status: 503, outcome: Outcome.httpError),
      point(3, target: target, outcome: Outcome.timeout),
    ]);
    expect(s.availability, .75);
    expect(s.successRate, 0);
    expect(s.mean, isNull);
    expect(s.lossRate, isNull);
    expect(
      Stats.of([
        point(
          0,
          target: service('app.test', Protocol.tcp),
          outcome: Outcome.timeout,
        ),
      ]).lossRate,
      isNull,
    );
  });
  test('可达性评分按主机等权，忽略过期、样本不足和旧路径', () {
    final a = [for (var i = 0; i < 11; i++) point(i)];
    final b = [
      for (var i = 8; i < 11; i++)
        point(
          i,
          target: service('b.test', Protocol.tcp),
          outcome: Outcome.timeout,
        ),
    ];
    final c = [
      for (var i = 8; i < 11; i++)
        point(i, target: service('b.test', Protocol.tls)),
    ];
    expect(qualityScore(a), isNull);
    expect(qualityScore([...a, ...b.take(2)]), isNull);
    expect(qualityScore([...a, ...b]), 50);
    expect(qualityScore([...a, ...b, ...c]), 75);
    expect(qualityScore([...a, ...b, point(100)]), isNull);
    expect(qualityScore([...a, ...b, point(11, path: 'new')]), isNull);
    expect(qualityScore([...a, ...b, point(100, simulated: true)]), 50);
  });
}
