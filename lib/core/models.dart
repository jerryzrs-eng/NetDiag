import 'dart:async';

enum Protocol { icmp, dns, tcp, tls, http, https }

enum Family { auto, ipv4, ipv6 }

enum Outcome {
  ok,
  timeout,
  unreachable,
  refused,
  nxdomain,
  servfail,
  dnsError,
  tlsError,
  httpError,
  denied,
  cancelled,
  unsupported,
  error,
}

enum Region { gateway, lan, domestic, global, custom }

enum DnsMode { system, udp, tcp }

class Target {
  const Target({
    required this.id,
    required this.name,
    required this.host,
    required this.protocol,
    this.region = Region.custom,
    this.group = '自定义',
    this.family = Family.auto,
    this.port,
    this.path = '/',
    this.intervalSec = 30,
    this.timeoutMs = 4000,
    this.enabled = true,
    this.dnsMode = DnsMode.system,
    this.dnsServer,
  });
  final String id, name, host, group, path;
  final String? dnsServer;
  final bool enabled;
  final int? port;
  final int timeoutMs, intervalSec;
  final Protocol protocol;
  final Region region;
  final Family family;
  final DnsMode dnsMode;

  int get effectivePort =>
      port ??
      switch (protocol) {
        Protocol.http => 80,
        Protocol.dns => 53,
        Protocol.icmp => 0,
        _ => 443,
      };

  Target withChanges(Map<String, dynamic> changes) =>
      Target.fromJson({...toJson(), ...changes});

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'protocol': protocol.name,
    'region': region.name,
    'group': group,
    'family': family.name,
    'port': port,
    'path': path,
    'intervalSec': intervalSec,
    'timeoutMs': timeoutMs,
    'enabled': enabled,
    'dnsMode': dnsMode.name,
    'dnsServer': dnsServer,
  };
  factory Target.fromJson(Map<String, dynamic> json) => Target(
    id: json['id'],
    name: json['name'],
    host: json['host'],
    protocol: Protocol.values.byName(json['protocol']),
    region: Region.values.byName(json['region'] ?? 'custom'),
    group: json['group'] ?? '自定义',
    family: Family.values.byName(json['family'] ?? 'auto'),
    port: json['port'],
    path: json['path'] ?? '/',
    intervalSec: json['intervalSec'] ?? 30,
    timeoutMs: json['timeoutMs'] ?? 4000,
    enabled: json['enabled'] ?? true,
    dnsMode: DnsMode.values.byName(json['dnsMode'] ?? 'system'),
    dnsServer: json['dnsServer'],
  );
}

class Sample {
  const Sample({
    required this.target,
    required this.at,
    required this.outcome,
    this.ms,
    this.stages = const {},
    this.statusCode,
    this.addresses = const [],
    this.family = Family.auto,
    this.path = 'unknown',
    this.detail,
    this.failedStage,
    this.payloadBytes,
    this.environment = '',
    this.simulated = false,
  }) : assert(ms == null || (outcome == Outcome.ok && ms >= 0));
  final Target target;
  final DateTime at;
  final Outcome outcome;
  final double? ms;
  final Map<String, double> stages;
  final int? statusCode;
  final List<String> addresses;
  final Family family;
  final String path;
  final String? detail, failedStage;

  /// Observed payload only. Excludes system DNS, handshakes and framing below the probe.
  final int? payloadBytes;
  final String environment;
  Sample inEnvironment(String id) => Sample(
    target: target,
    at: at,
    outcome: outcome,
    ms: ms,
    stages: stages,
    statusCode: statusCode,
    addresses: addresses,
    family: family,
    path: path,
    detail: detail,
    failedStage: failedStage,
    payloadBytes: payloadBytes,
    environment: id,
    simulated: simulated,
  );
  final bool simulated;
  bool get ok => outcome == Outcome.ok;
  Map<String, dynamic> toJson() => {
    'target': target.toJson(),
    'at': at.toUtc().toIso8601String(),
    'outcome': outcome.name,
    'ms': ms,
    'stages': stages,
    'statusCode': statusCode,
    'addresses': addresses,
    'family': family.name,
    'path': path,
    'detail': detail,
    'failedStage': failedStage,
    'payloadBytes': payloadBytes,
    'environment': environment,
    'simulated': simulated,
  };
  factory Sample.fromJson(Map<String, dynamic> json) => Sample(
    target: Target.fromJson(json['target']),
    at: DateTime.parse(json['at']).toUtc(),
    outcome: Outcome.values.byName(json['outcome']),
    ms: (json['ms'] as num?)?.toDouble(),
    stages: (json['stages'] as Map<String, dynamic>).map(
      (k, v) => MapEntry(k, (v as num).toDouble()),
    ),
    statusCode: json['statusCode'],
    addresses: List<String>.from(json['addresses']),
    family: Family.values.byName(json['family']),
    path: json['path'],
    detail: json['detail'],
    failedStage: json['failedStage'],
    payloadBytes: json['payloadBytes'],
    environment: json['environment'] ?? '',
    simulated: json['simulated'] ?? false,
  );
}

class CancelledException implements Exception {
  const CancelledException();
}

class CancelToken {
  final _signal = Completer<void>();
  final _listeners = <void Function()>{};
  bool get cancelled => _signal.isCompleted;
  Future<void> get whenCancelled => _signal.future;
  void check() {
    if (cancelled) throw const CancelledException();
  }

  void Function() onCancel(void Function() callback) {
    if (cancelled) {
      callback();
    } else {
      _listeners.add(callback);
    }
    return () => _listeners.remove(callback);
  }

  void cancel() {
    if (cancelled) return;
    _signal.complete();
    for (final f in _listeners.toList()) {
      try {
        f();
      } catch (_) {
        /* One closed socket must not prevent cleanup of the rest. */
      }
    }
    _listeners.clear();
  }
}

abstract interface class Probe {
  Future<Sample> run(Target target, CancelToken token);
}

abstract interface class NetworkPlatform {
  Future<Map<String, dynamic>> snapshot();
  Future<Sample> ping(Target target, CancelToken token);
}

enum AdvancedTest { traceRoute, bufferbloat, throughput, proxyComparison }

abstract interface class AdvancedProbe {
  Set<AdvancedTest> get capabilities;
  Stream<Sample> measure(AdvancedTest test, Target target, CancelToken token);
}
