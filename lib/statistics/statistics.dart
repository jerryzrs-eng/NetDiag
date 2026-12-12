import 'package:netdiag/core/models.dart';

/// Includes configuration as well as the stable ID. Editing a target must not
/// mix the new endpoint with its predecessor.
typedef SeriesKey = ({
  String id,
  String host,
  int port,
  String resource,
  Protocol protocol,
  Family requested,
  Family family,
  DnsMode resolver,
  String? server,
  String environment,
  String path,
  bool simulated,
});

SeriesKey seriesKey(Sample s) => (
  id: s.target.id,
  host: s.target.host.toLowerCase(),
  port: s.target.effectivePort,
  resource: s.target.path,
  protocol: s.target.protocol,
  requested: s.target.family,
  family: s.family,
  resolver: s.target.dnsMode,
  server: s.target.dnsServer,
  environment: s.environment,
  path: s.path,
  simulated: s.simulated,
);

bool measured(Sample s) => switch (s.outcome) {
  Outcome.cancelled || Outcome.unsupported || Outcome.error => false,
  _ => true,
};

/// A hostname lookup may fail before a single packet reaches the endpoint.
bool failedLookup(Sample s) =>
    !s.ok &&
    (s.failedStage == 'dns' ||
        s.outcome == Outcome.dnsError ||
        s.outcome == Outcome.nxdomain ||
        s.outcome == Outcome.servfail);

/// An HTTP response can establish reachability even when access was denied.
bool reachable(Sample s) =>
    s.ok ||
    ((s.target.protocol == Protocol.http ||
            s.target.protocol == Protocol.https) &&
        (s.statusCode != null || s.outcome == Outcome.denied));

double? latency(Sample s) {
  final ms = s.ms;
  return s.ok && ms != null && ms.isFinite && ms >= 0 ? ms : null;
}

bool separated(Sample a, Sample b) =>
    b.at.difference(a.at) > Duration(seconds: 3 * b.target.intervalSec + 5);

/// Ordering is stable when several measurements share a timestamp.
List<Sample> _ordered(Iterable<Sample> input) {
  final rows = input.toList();
  for (var i = 1; i < rows.length; i++) {
    if (rows[i].at.isBefore(rows[i - 1].at)) {
      return (rows.indexed.toList()..sort((a, b) {
            final order = a.$2.at.compareTo(b.$2.at);
            return order == 0 ? a.$1.compareTo(b.$1) : order;
          }))
          .map((r) => r.$2)
          .toList();
    }
  }
  return rows;
}

/// First isolate real data. A return to A after an intervening B starts a new
/// segment even if the environment identifier is reused and paths are unknown.
List<Sample> _activeSegment(Iterable<Sample> input) {
  final rows = _ordered(input);
  if (rows.any((s) => !s.simulated)) rows.removeWhere((s) => s.simulated);
  if (rows.isEmpty || rows.last.simulated) return rows;
  final current = rows.last.environment;
  final boundary = rows.lastIndexWhere((s) => s.environment != current);
  return boundary < 0 ? rows : rows.sublist(boundary + 1);
}

/// Most recent contiguous block per stream for cross-target comparisons.
/// The clock is the latest sample so historical replay is deterministic.
/// Mixed real/synthetic input always discards synthetic data.
List<List<Sample>> recentSeries(Iterable<Sample> input, {int window = 120}) {
  if (window < 1) throw RangeError.value(window, 'window');
  final ordered = _activeSegment(input);
  if (ordered.isEmpty) return const [];
  final end = ordered.last.at;
  final groups = <SeriesKey, List<Sample>>{};
  final current = <String, SeriesKey>{};
  for (final s in ordered) {
    final key = seriesKey(s);
    final previous = current[s.target.id];
    if (previous != null && previous != key) groups.remove(previous);
    current[s.target.id] = key;
    final seq = groups.putIfAbsent(key, () => []);
    if (seq.isNotEmpty && separated(seq.last, s)) seq.clear();
    seq.add(s);
  }
  return [
    for (final seq in groups.values)
      if (!end.isAfter(
        seq.last.at.add(Duration(seconds: seq.last.target.intervalSec * 3 + 5)),
      ))
        seq.length > window ? seq.sublist(seq.length - window) : seq,
  ];
}

class Stats {
  const Stats._({
    required this.count,
    required this.successes,
    required this.current,
    required this.mean,
    required this.min,
    required this.max,
    required this.median,
    required this.p95,
    required this.p99,
    required this.jitter,
    required this.lossRate,
    required this.successRate,
    required this.availability,
    required this.consecutiveFailures,
    required this.failureDuration,
  });

  final int count, successes, consecutiveFailures;
  final double? current, mean, min, max, median, p95, p99, jitter;
  final double? lossRate, successRate, availability;
  final Duration failureDuration;

  factory Stats.of(Iterable<Sample> samples, {int window = 120}) {
    if (window < 1) throw RangeError.value(window, 'window');
    final rows = _activeSegment(samples);
    final last = rows.lastOrNull;
    final key = last == null ? null : seriesKey(last);
    final seq = rows.reversed
        .where((s) => seriesKey(s) == key)
        .take(window)
        .toList()
        .reversed;
    var n = 0, successes = 0, available = 0, timeouts = 0, failures = 0;
    var sum = 0.0, delta = 0.0, pairs = 0;
    Sample? prior;
    DateTime? start;
    final values = <double>[];
    for (final s in seq) {
      if (prior != null && separated(prior, s)) {
        prior = null;
        failures = 0;
        start = null;
      }
      if (!measured(s)) {
        prior = null;
        failures = 0;
        start = null;
        continue;
      }
      n++;
      if (reachable(s)) available++;
      if (s.outcome == Outcome.timeout && !failedLookup(s)) timeouts++;
      if (s.ok) {
        successes++;
        start = null;
        failures = 0;
      } else {
        failures++;
        start ??= s.at;
      }
      final ms = latency(s);
      if (ms != null) {
        sum += ms;
        values.add(ms);
        final prev = prior == null ? null : latency(prior);
        if (prev != null) {
          pairs++;
          delta += (ms - prev).abs();
        }
      }
      prior = s;
    }
    values.sort();
    final m = values.length;
    double? rank(int p, int minimum) =>
        m < minimum ? null : values[(m * p + 99) ~/ 100 - 1];
    return Stats._(
      count: n,
      successes: successes,
      current: last == null ? null : latency(last),
      mean: m == 0 ? null : sum / m,
      min: values.firstOrNull,
      max: values.lastOrNull,
      median: m == 0 ? null : (values[(m - 1) ~/ 2] + values[m ~/ 2]) / 2,
      p95: rank(95, 20),
      p99: rank(99, 100),
      jitter: pairs == 0 ? null : delta / pairs,
      lossRate:
          last?.target.protocol == Protocol.icmp && successes + timeouts > 0
          ? timeouts / (successes + timeouts)
          : null,
      successRate: n == 0 ? null : successes / n,
      availability: n == 0 ? null : available / n,
      consecutiveFailures: failures,
      failureDuration: start == null || last == null
          ? Duration.zero
          : last.at.difference(start),
    );
  }
}

bool samePath(Sample a, Sample b) =>
    a.target.host.toLowerCase() == b.target.host.toLowerCase() &&
    a.environment == b.environment &&
    a.simulated == b.simulated &&
    a.path == b.path &&
    a.family == b.family;

/// Availability score. Distinct hosts have equal influence, regardless of
/// individual sampling frequency or the number of enabled probes.
int? qualityScore(Iterable<Sample> input) {
  final streams = recentSeries(input);
  final byHost = <String, List<double>>{};
  for (final rows in streams) {
    final s = rows.last;
    final stats = Stats.of(rows);
    if (stats.count < 3) continue;
    if (s.target.protocol == Protocol.icmp &&
        stats.successes == 0 &&
        streams.any(
          (other) =>
              samePath(s, other.last) &&
              other.last.target.protocol != Protocol.icmp &&
              other.last.target.protocol != Protocol.dns &&
              reachable(other.last),
        )) {
      continue;
    }
    (byHost[s.target.host.toLowerCase()] ??= []).add(stats.availability!);
  }
  if (byHost.length < 2) return null;
  double average(Iterable<double> xs) => xs.reduce((a, b) => a + b) / xs.length;
  return (100 * average(byHost.values.map(average))).round();
}
