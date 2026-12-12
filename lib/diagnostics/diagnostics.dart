import 'package:netdiag/core/models.dart';
import 'package:netdiag/statistics/statistics.dart';

enum Severity { unknown, normal, warning, critical }

class Thresholds {
  const Thresholds({
    this.latencyMs = 250,
    this.gatewayMs = 30,
    this.lossRate = .15,
    this.dnsMs = 300,
    this.tcpMs = 500,
    this.tlsMs = 750,
    this.ttfbMs = 1200,
    this.jitterMs = 60,
  }) : assert(latencyMs > 0 && gatewayMs > 0 && lossRate >= 0 && lossRate <= 1),
       assert(
         dnsMs > 0 && tcpMs > 0 && tlsMs > 0 && ttfbMs > 0 && jitterMs > 0,
       );
  final double latencyMs,
      gatewayMs,
      lossRate,
      dnsMs,
      tcpMs,
      tlsMs,
      ttfbMs,
      jitterMs;
}

class Finding {
  Finding._(
    this.code,
    this.title,
    this.severity,
    this.confidence,
    this.alternative,
    this.check,
    this.advice,
    List<Sample> evidence,
    List<Sample> conflicts,
    this.at,
    this.duration,
  ) : evidence = List.unmodifiable(evidence),
      conflicts = List.unmodifiable(conflicts);

  final String code, title, confidence, alternative, check, advice;
  final Severity severity;
  final DateTime? at;
  final Duration duration;
  final List<Sample> evidence, conflicts;

  Map<String, dynamic> toJson({
    bool redacted = true,
    Map<String, int>? aliases,
  }) {
    final ids = aliases ?? <String, int>{};
    Map<String, dynamic> serialize(Sample s) {
      if (!redacted) return s.toJson();
      return {
        'target': ids.putIfAbsent(s.target.id, () => ids.length + 1),
        'at': s.at.toUtc().toIso8601String(),
        'protocol': s.target.protocol.name,
        'region': s.target.region.name,
        'family': s.family.name,
        'outcome': s.outcome.name,
        if (const {
          'dns',
          'tcp',
          'tls',
          'send',
          'ttfb',
          'download',
          'icmp',
          'http',
        }.contains(s.failedStage))
          'failedStage': s.failedStage,
        'ms': s.ms,
        'stages': {
          for (final key in [
            'dns',
            'tcp',
            'tls',
            'send',
            'ttfb',
            'download',
            'total',
          ])
            if (s.stages.containsKey(key)) key: s.stages[key],
        },
        'statusCode': s.statusCode,
        'simulated': s.simulated,
      };
    }

    return {
      'code': code,
      'title': title,
      'severity': severity.name,
      'confidence': confidence,
      'at': at?.toUtc().toIso8601String(),
      'durationMs': duration.inMilliseconds,
      'alternative': alternative,
      'check': check,
      'advice': advice,
      'evidence': evidence.map(serialize).toList(),
      'conflicts': conflicts.map(serialize).toList(),
    };
  }
}

typedef _Predicate = bool Function(Sample);

double? _stage(Sample s, String key) {
  final v =
      s.stages[key] ?? (s.target.protocol.name == key ? latency(s) : null);
  return v != null && v.isFinite && v >= 0 ? v : null;
}

bool _fast(Sample s, String key, double ceiling) =>
    (_stage(s, key) ?? double.infinity) <= ceiling;

class _Series {
  _Series(this.rows);
  final List<Sample> rows;
  Sample get last => rows.last;
  Target get target => last.target;
  String get host => target.host.toLowerCase();
  Protocol get protocol => target.protocol;
  bool get icmp => protocol == Protocol.icmp;
  bool get gateway => icmp && target.region == Region.gateway;
  bool get external =>
      target.region == Region.domestic || target.region == Region.global;
  late final Stats stats = Stats.of(rows);
  late final List<Sample> recent = rows.length > 16
      ? rows.sublist(rows.length - 16)
      : rows;
  late final Stats shortStats = Stats.of(recent);
  bool get silent => icmp && shortStats.successes == 0 && failed;
  bool get healthy =>
      recent.length >= 2 && recent.reversed.take(2).every(reachable);
  bool get failed => sustained((s) => !failedLookup(s) && !reachable(s));
  bool get linkFailed =>
      failed &&
      recent.reversed
          .take(2)
          .every(
            (s) =>
                s.outcome == Outcome.timeout ||
                s.outcome == Outcome.unreachable,
          );
  bool sustained(_Predicate test) =>
      recent.length >= 2 &&
      recent.reversed.take(2).every((s) => measured(s) && test(s));
  List<Sample> run(_Predicate test) => rows.reversed
      .takeWhile((s) => measured(s) && test(s))
      .toList()
      .reversed
      .toList();
}

int _hosts(Iterable<_Series> inputs) =>
    inputs.map((s) => s.host).toSet().length;
Iterable<Sample> _last(Iterable<_Series> inputs) => inputs.map((s) => s.last);

/// Synchronous, offline and deterministic for both live and historical views.
/// [idleSamples] is optional matched baseline data supplied by a controlled
/// caller; no traffic is generated and load is never inferred from RTT alone.
List<Finding> diagnose(
  Iterable<Sample> samples, {
  Thresholds thresholds = const Thresholds(),
  Iterable<Sample> idleSamples = const [],
}) => _Analysis(samples, thresholds).evaluate(idleSamples);

/// One evaluation is scoped to one immutable observation window. Rules use
/// shared stream summaries instead of rescanning unbounded input history.
class _Analysis {
  _Analysis(Iterable<Sample> samples, this.t) : grouped = recentSeries(samples);
  final List<List<Sample>> grouped;
  final Thresholds t;
  late final streams = grouped
      .where((r) => measured(r.last))
      .map(_Series.new)
      .toList();
  final result = <Finding>[];
  late final healthy = streams.where((s) => s.healthy).toList();
  late final icmp = streams
      .where((s) => s.icmp && !failedLookup(s.last))
      .toList();
  late final healthyIp = icmp.where(
    (s) => s.healthy && !s.gateway && s.external,
  );
  late final services = streams
      .where((s) => !s.icmp && s.protocol != Protocol.dns)
      .toList();

  void add(
    String code,
    String title,
    Iterable<Sample> signals,
    String alternative,
    String check,
    String advice, {
    Severity severity = Severity.warning,
    String confidence = '中',
    Iterable<Sample> support = const [],
    Iterable<Sample> conflicts = const [],
    ({DateTime start, DateTime end})? overlap,
  }) {
    if (result.any((f) => f.code == code)) return;
    final times = signals.toList()..sort((a, b) => a.at.compareTo(b.at));
    final evidence = <Sample>{
      ...times.take(2),
      ...times.reversed.take(4),
      ...support.take(4),
    };
    final against = conflicts
        .where((s) => !evidence.contains(s))
        .take(4)
        .toList();
    result.add(
      Finding._(
        code,
        title,
        severity,
        against.isNotEmpty ? '低' : confidence,
        alternative,
        check,
        advice,
        evidence.toList(),
        against,
        overlap?.start ?? times.firstOrNull?.at,
        overlap != null
            ? overlap.end.difference(overlap.start)
            : times.isEmpty
            ? Duration.zero
            : times.last.at.difference(times.first.at),
      ),
    );
  }

  void unknown(Iterable<Sample> signals) {
    add(
      'insufficient',
      '当前证据不足，暂时无法准确定位故障。',
      signals,
      '可能仍在等待采样，也可能缺少可用的对照目标。',
      '对不同目标补充 DNS、TCP 和 HTTPS 检测。',
      '等待至少两轮采样，确认已启用不同类型的目标。',
      severity: Severity.unknown,
      confidence: '低',
    );
  }

  List<Finding> evaluate(Iterable<Sample> idleSamples) {
    if (streams.isEmpty) {
      unknown(grouped.map((r) => r.last));
      return result;
    }

    // Connection refusal, DNS replies and HTTP errors must not establish outage.
    if (_hosts(streams) >= 2 &&
        streams.every((s) => s.linkFailed) &&
        services.isNotEmpty &&
        icmp.isNotEmpty) {
      add(
        'outage',
        '多个目标持续不可达，可能断网',
        streams.expand((s) => s.run((r) => !failedLookup(r) && !reachable(r))),
        '探测环境或出口策略异常也可能阻断多种协议。',
        '用网关回显与独立地址的 TCP 建连交叉验证。',
        '检查网线或无线连接，再核对路由器的上网状态。',
        severity: Severity.critical,
      );
      return result;
    }

    assessDnsFailures();
    compareProtocols();
    assessLinks();
    assessEndpoints();
    if (idleSamples.isNotEmpty) compareLoad(idleSamples);
    summarizeLayers();
    if (result.isEmpty) describeCoverage();

    // A compact dashboard may only show the first two items.
    return [
      for (final level in Severity.values.reversed)
        ...result.where((f) => f.severity == level),
    ];
  }

  final silent = <_Series>{};
  final conflicting = <_Series>{};
  Iterable<_Series> get echoes => icmp.where((s) => !silent.contains(s));

  void assessDnsFailures() {
    for (final s in streams) {
      bool dnsFailed(Sample r) =>
          failedLookup(r) || (s.protocol == Protocol.dns && !r.ok);
      if (!s.sustained(dnsFailed)) continue;
      final alternatives = healthy.where(
        (o) =>
            o.host == s.host &&
            (o.protocol == Protocol.dns || _stage(o.last, 'dns') != null),
      );
      add(
        'dnsFailure',
        'DNS 查询连续失败',
        s.run(dnsFailed),
        '域名输入、缓存、解析器状态或到解析器的路径都可能影响查询。',
        '同一解析器复测其他已知域名，再对比同一域名的不同解析方式。',
        '核对域名和当前 DNS 配置，保留可用的响应码。解析失败时尚无法判断目标服务状态。',
        support: _last(healthyIp),
        conflicts: _last(alternatives),
      );
    }
  }

  void compareProtocols() {
    for (final s in streams) {
      if (failedLookup(s.last)) continue;
      final matching = services.where(
        (o) => samePath(s.last, o.last) && o.healthy,
      );
      if (s.silent && matching.isNotEmpty) {
        silent.add(s);
        add(
          'icmpSilent',
          '回显无响应，但其他协议可达',
          s.run((r) => !failedLookup(r) && !r.ok),
          '可能有限速、回显过滤或协议走不同路径。',
          '对同一目标重复 HTTPS 检测。',
          '优先参考实际应用请求，避免把回显无响应当作服务中断。',
          severity: Severity.unknown,
          conflicts: _last(matching),
        );
      }
      if (s.protocol == Protocol.tcp && s.failed) {
        final ok = matching.where(
          (o) =>
              o.target.effectivePort == s.target.effectivePort &&
              o.protocol != Protocol.tcp,
        );
        if (ok.isNotEmpty) {
          conflicting.add(s);
          add(
            'conflict',
            '同一目标的建连与应用结果矛盾',
            s.run((r) => !failedLookup(r) && !r.ok),
            '可能是采样时差、地址轮换或协议分流。',
            '核对相同端口、地址族和时间段的结果。',
            '重复分层检测，暂时保留两组原始记录。',
            severity: Severity.unknown,
            conflicts: _last(ok),
          );
        }
      }
    }
  }

  void assessLinks() {
    bool lossy(_Series s) =>
        s.recent
                .where(
                  (r) =>
                      r.ok ||
                      (r.outcome == Outcome.timeout && !failedLookup(r)),
                )
                .length >=
            5 &&
        (s.shortStats.lossRate ?? 0) > 0 &&
        s.shortStats.lossRate! >= t.lossRate;
    double limit(_Series s) => s.gateway
        ? t.gatewayMs
        : s.target.region == Region.global
        ? t.latencyMs * 2
        : t.latencyMs;
    bool slow(_Series s) =>
        s.shortStats.successes >= 3 && (s.shortStats.median ?? 0) > limit(s);

    final gateways = echoes.where((s) => s.gateway);
    final goodGateway = gateways.where(
      (s) =>
          s.healthy &&
          !slow(s) &&
          !lossy(s) &&
          (latency(s.last) ?? double.infinity) <= t.gatewayMs,
    );
    for (final s in gateways.where((s) => lossy(s) && slow(s))) {
      add(
        'lan',
        '网关延迟高且回显丢失，局域网可能异常',
        s.recent.where(
          (r) =>
              !failedLookup(r) &&
              (r.outcome == Outcome.timeout || (latency(r) ?? 0) > t.gatewayMs),
        ),
        '网关自身也可能降低回显应答优先级。',
        '在相同时段比较有线、无线和另一台局域网设备。',
        '检查无线信号、网线和路由器负载。',
        severity: Severity.critical,
        conflicts: _last(
          healthyIp.where(
            (o) => (latency(o.last) ?? 0) < (s.shortStats.median ?? 0),
          ),
        ),
      );
    }
    final badPublic = echoes.where(
      (s) => s.external && (s.linkFailed || lossy(s) || slow(s)),
    );
    Iterable<Sample> degraded(_Series s) => s.recent.where(
      (r) =>
          !failedLookup(r) &&
          (r.outcome == Outcome.timeout ||
              r.outcome == Outcome.unreachable ||
              (latency(r) ?? 0) > limit(s)),
    );
    Iterable<Sample> examples(Iterable<_Series> selection) =>
        selection.map((s) => degraded(s).last);
    final badIntl = badPublic.where((s) => s.target.region == Region.global);
    final goodDomestic = healthyIp.where(
      (s) => s.target.region == Region.domestic && !lossy(s) && !slow(s),
    );
    if (_hosts(badIntl) >= 2 && goodDomestic.isNotEmpty) {
      add(
        'international',
        '国内回显正常，多个国际目标表现异常',
        badIntl.expand(degraded),
        '可能受到国际路径、分流策略或目标回显策略影响。',
        '对比多个国际网站的 DNS、TCP 和 HTTPS。',
        '核对所用网络和代理策略，先排除单个服务异常。',
        support: [..._last(goodDomestic).take(1), ...examples(badIntl)],
        conflicts: _last(
          services.where((s) => s.target.region == Region.global && s.healthy),
        ),
      );
    } else if (goodGateway.isNotEmpty && _hosts(badPublic) >= 2) {
      add(
        'uplink',
        '网关正常，多个公网目标质量下降',
        badPublic.expand(degraded),
        '出口拥塞、代理路径、公网链路或回显限速均有可能。',
        '补充跨目标 TCP 和 HTTPS，并与网关同期数据比较。',
        '检查路由器出口负载，必要时提供多时段记录给运营商。',
        support: [..._last(goodGateway).take(1), ...examples(badPublic)],
        conflicts: _last(services.where((s) => s.external && s.healthy)),
      );
    }

    for (final s in echoes.where((s) => !s.gateway || !lossy(s) || !slow(s))) {
      if (s.silent) {
        add(
          'noEcho',
          '目标未回复 ICMP 回显',
          s.run((r) => !failedLookup(r) && !r.ok),
          '可能是目标限制回显或实际路径异常。',
          '对同一目标补充 TCP 或 HTTPS。',
          '查看应用是否也受影响，避免仅凭回显判断断网。',
          severity: Severity.unknown,
          confidence: '低',
        );
        continue;
      }
      if (lossy(s)) {
        add(
          'loss',
          '回显超时比例偏高',
          s.recent.where(
            (r) => r.outcome == Outcome.timeout && !failedLookup(r),
          ),
          '可能存在链路丢包、目标限速或回显过滤。',
          '对比网关与其他公网目标的超时分布。',
          '检查超时是否与卡顿时间一致。',
          support: s.recent.where((r) => r.ok),
        );
      }
      if (slow(s)) {
        add(
          'latency',
          '回显延迟持续偏高',
          s.recent.where((r) => (latency(r) ?? 0) > limit(s)),
          '地理距离、路由变化或排队都可能增加延迟。',
          '对比同地区与不同地区目标。',
          '查看相同网络下的历史延迟，确认是否偏离日常水平。',
        );
      }
      if (s.shortStats.successes >= 5 &&
          (s.shortStats.jitter ?? 0) > t.jitterMs) {
        add(
          'jitter',
          '相邻回显延迟波动较大',
          s.recent.where((r) => r.ok),
          '无线干扰、排队或回显调度可能造成波动。',
          '对比网关和公网的相邻延迟差。',
          '核对是否与大流量传输或无线信号变化同时发生。',
        );
      }
      final normalMean = (s.stats.mean ?? double.infinity) <= limit(s);
      if (normalMean &&
          ((s.stats.p95 ?? 0) > limit(s) || (s.stats.p99 ?? 0) > limit(s))) {
        add(
          'tail',
          '均值正常，高分位延迟偏高',
          s.rows.where((r) => (latency(r) ?? 0) > limit(s)),
          '可能有短时拥塞或测量噪声。',
          '放大高延迟时段，核对其他目标是否出现尖峰。',
          '比较卡顿标记与尖峰时间。',
          support: [s.last],
        );
      }
    }
  }

  void assessEndpoints() {
    final v6Problems = <_Series>{};
    for (final s in streams.where(
      (s) => s.last.family == Family.ipv6 && s.linkFailed,
    )) {
      final v4 = healthy.where(
        (o) =>
            o.last.family == Family.ipv4 &&
            o.host == s.host &&
            s.protocol == o.protocol &&
            s.target.effectivePort == o.target.effectivePort &&
            s.last.path == o.last.path,
      );
      if (v4.isEmpty) continue;
      v6Problems.add(s);
      add(
        'ipv6',
        '相同目标的 IPv6 连通性异常',
        s.run((r) => !failedLookup(r) && !reachable(r)),
        'IPv6 路由、地址配置或目标的 IPv6 服务都可能有影响。',
        '补充另一双栈目标的等协议检测。',
        '确认本机获得 IPv6 地址，并查看路由器的 IPv6 状态。',
        support: _last(v4),
      );
    }

    final failedApps = services.where(
      (s) => s.failed || s.sustained((r) => r.outcome == Outcome.httpError),
    );
    for (final s in streams.where(
      (s) => !s.icmp && !conflicting.contains(s) && !v6Problems.contains(s),
    )) {
      final dns = s.protocol == Protocol.dns;
      if (failedLookup(s.last) || (dns && !s.last.ok)) continue;
      bool dnsSlow(Sample r) => (_stage(r, 'dns') ?? 0) > t.dnsMs;
      bool tcpSlow(Sample r) =>
          (_stage(r, 'tcp') ?? 0) > t.tcpMs && _fast(r, 'dns', t.dnsMs);
      bool tlsSlow(Sample r) =>
          (_stage(r, 'tls') ?? 0) > t.tlsMs && _fast(r, 'tcp', t.tcpMs);
      bool ttfbSlow(Sample r) =>
          (_stage(r, 'ttfb') ?? 0) > t.ttfbMs &&
          _fast(r, 'tcp', t.tcpMs) &&
          (r.target.protocol == Protocol.http || _fast(r, 'tls', t.tlsMs));
      bool refused(Sample r) =>
          r.outcome == Outcome.refused && !failedLookup(r);
      bool tlsError(Sample r) => r.outcome == Outcome.tlsError;
      bool denied(Sample r) =>
          r.outcome == Outcome.denied ||
          r.statusCode == 401 ||
          r.statusCode == 403;
      if (s.sustained(dnsSlow)) {
        add(
          'dnsSlow',
          'DNS 查询阶段耗时偏高',
          s.run(dnsSlow),
          '缓存状态、解析器负载或到解析器的路径都可能产生影响。',
          '使用同一域名对比系统解析和指定解析器。',
          '重复查询并核对公网地址连通性。',
          support: _last(healthyIp),
          confidence: healthyIp.isEmpty ? '低' : '中',
        );
      }
      if (s.sustained(tcpSlow)) {
        add(
          'tcpSlow',
          '解析正常，TCP 建连偏慢',
          s.run(tcpSlow),
          '可能有路径拥塞、代理转发延迟或服务端压力。',
          '比较相同路径的其他 TCP 端点。',
          '检查当前代理与连接负载，核对是否仅影响一个服务。',
        );
      }
      if (s.sustained(tlsSlow)) {
        add(
          'tlsSlow',
          '建连正常，TLS 握手偏慢',
          s.run(tlsSlow),
          '多轮握手、上游服务或中间代理都可能增加耗时。',
          '对比多个 HTTPS 服务的握手阶段。',
          '核对代理类型和系统时间，保持证书验证开启。',
        );
      }
      if (s.sustained(ttfbSlow)) {
        add(
          'ttfbSlow',
          '建连正常，首字节等待偏长',
          s.run(ttfbSlow),
          '服务端排队、上游调用或传输路径都可能增加等待。',
          '比较其他服务的首字节等待与建连阶段。',
          '查看服务状态，稍后用相同请求复测。',
        );
      }
      if (s.sustained(denied)) {
        add(
          'denied',
          'HTTP 已响应，应用访问受限',
          s.run(denied),
          '目标可能要求登录、限制匿名请求或拒绝当前方法。',
          '核对 HTTP 状态码及目标访问要求。',
          '在正常应用中确认访问权限，避免把拒绝访问视为断网。',
        );
      } else if (s.sustained(refused) && !dns) {
        add(
          'tcpFailure',
          'TCP 建连被拒绝',
          s.run(refused),
          '端口未提供服务或中间设备拒绝连接。',
          '核对配置的服务端口，复测同一目标。',
          '检查目标服务状态，确认域名和端口输入正确。',
        );
      } else if (s.sustained(tlsError)) {
        add(
          'tlsFailure',
          'TLS 握手连续失败',
          s.run(tlsError),
          '证书、时钟、协议兼容性或中间设备均可能影响握手。',
          '比较不同服务的 TLS 握手结果。',
          '检查设备时间和站点证书，保持证书验证开启。',
        );
      } else if (!dns &&
          (s.linkFailed ||
              s.sustained((r) => r.outcome == Outcome.httpError))) {
        final others = services.where(
          (o) => o.host != s.host && o.healthy && o.last.ok,
        );
        final isolated = _hosts(failedApps) == 1 && others.isNotEmpty;
        add(
          isolated ? 'singleService' : 'service',
          isolated ? '单一服务或其访问路径异常' : '应用探测连续异常',
          s.run((r) => !failedLookup(r) && !r.ok),
          '可能是服务状态、请求方法限制或特定访问路径异常。',
          '对比其他站点并核对该服务的 HTTP 状态码。',
          '检查目标地址，用通常使用的客户端复测。',
          support: _last(others),
        );
      }
    }
  }

  void compareLoad(Iterable<Sample> idleSamples) {
    final idle = {
      for (final r in recentSeries(idleSamples)) seriesKey(r.last): r,
    };
    for (final s in echoes) {
      final ref = idle[seriesKey(s.last)];
      if (ref == null) continue;
      final baseline = Stats.of(ref);
      final before = baseline.median, after = s.shortStats.median;
      if (before != null &&
          after != null &&
          baseline.successes >= 5 &&
          s.shortStats.successes >= 5 &&
          after > before * 2 &&
          after - before > t.jitterMs) {
        add(
          'queue',
          '负载期间回显延迟升高',
          s.recent.where((r) => r.ok),
          '可能存在排队拥塞，路由变化也会影响对比。',
          '重复对照空闲和有负载时的同目标延迟。',
          '减少同时传输的任务，观察延迟是否回落。',
          support: ref.where((r) => r.ok),
        );
      }
    }
  }

  void summarizeLayers() {
    const layerOf = {
      'lan': 'lan',
      'uplink': 'wan',
      'international': 'wan',
      'dnsSlow': 'dns',
      'dnsFailure': 'dns',
      'tcpSlow': 'tcp',
      'tcpFailure': 'tcp',
      'tlsSlow': 'tls',
      'tlsFailure': 'tls',
      'ttfbSlow': 'app',
      'singleService': 'app',
    };
    // Scan start times newest first. Only overlap the actually observed spans,
    // even when two probes have very different sampling intervals.
    final candidates =
        result
            .where((f) => layerOf.containsKey(f.code) && f.at != null)
            .toList()
          ..sort((a, b) => b.at!.compareTo(a.at!));
    DateTime end(Finding f) => f.at!.add(f.duration);
    for (final first in candidates) {
      final start = first.at!;
      final layers = <String, Finding>{};
      for (final f in candidates) {
        if (!f.at!.isAfter(start) && !end(f).isBefore(start)) {
          layers.putIfAbsent(layerOf[f.code]!, () => f);
        }
      }
      if (layers.length < 2) continue;
      final rows = layers.values;
      final until = rows.map(end).reduce((a, b) => a.isBefore(b) ? a : b);
      add(
        'multiple',
        '多个层级同时异常，可能存在多重故障',
        rows.map((f) => f.evidence.first),
        '不同症状可能共享同一个上游原因。',
        '按网关、公网、DNS、建连和应用阶段分开复测。',
        '先核对最靠近本机的异常，再逐层排查。',
        confidence: '低',
        severity: rows.any((f) => f.severity == Severity.critical)
            ? Severity.critical
            : Severity.warning,
        conflicts: rows.expand((f) => f.conflicts),
        overlap: (start: start, end: until),
      );
      result.insert(0, result.removeLast());
      return;
    }
  }

  void describeCoverage() {
    if (_hosts(healthy) < 2 ||
        streams.any((s) => !s.last.ok) ||
        grouped.any((r) => r.last.outcome == Outcome.error)) {
      unknown(grouped.map((r) => r.last));
    } else {
      add(
        'normal',
        '当前样本未见明显异常',
        _last(healthy),
        '短时波动仍可能落在采样间隔内。',
        '卡顿时执行一次深度诊断。',
        '保持轻量监控，发生卡顿时手动标记。',
        severity: Severity.normal,
      );
    }
  }
}
