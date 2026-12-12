import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../core/models.dart';

/// A single pending slot per target. A missed timer tick never creates backlog.
class ProbeScheduler {
  ProbeScheduler(
    this.probe,
    this.receive, {
    this.parallelism = 4,
    this.capacity = 64,
    this.retries = 0,
  }) {
    if (parallelism < 1 || capacity < 1 || retries < 0 || retries > 2) {
      throw ArgumentError('Invalid scheduler limits');
    }
  }
  final Probe probe;
  final void Function(Sample) receive;
  final int parallelism, capacity, retries;
  final _queue = Queue<Target>();
  final _active = <String, CancelToken>{};
  final _idle = <Completer<void>>[];
  final _clock = Stopwatch()..start();
  final _next = <String, int>{};
  bool _closed = false;
  int get running => _active.length;
  int get pending => _queue.length;
  Future<void> get idle {
    if (running + pending == 0) return Future.value();
    final c = Completer<void>();
    _idle.add(c);
    return c.future;
  }

  void tick(Iterable<Target> targets) {
    for (final t in targets) {
      if (t.enabled && (_next[t.id] ?? 0) <= _clock.elapsedMilliseconds) {
        submit(t);
      }
    }
  }

  bool submit(Target target) {
    if (_closed ||
        pending + running >= capacity ||
        _active.containsKey(target.id) ||
        _queue.any((t) => t.id == target.id)) {
      return false;
    }
    _next[target.id] = _clock.elapsedMilliseconds + target.intervalSec * 1000;
    _queue.addLast(target);
    _pump();
    return true;
  }

  void _pump() {
    while (!_closed && running < parallelism && _queue.isNotEmpty) {
      final t = _queue.removeFirst();
      final token = CancelToken();
      _active[t.id] = token;
      unawaited(
        _execute(t, token).whenComplete(() {
          _active.remove(t.id);
          _pump();
        }),
      );
    }
    if (pending + running == 0) {
      for (final c in _idle) {
        c.complete();
      }
      _idle.clear();
    }
  }

  Future<void> _execute(Target t, CancelToken job) async {
    for (var n = 0; n <= retries && !job.cancelled; n++) {
      final start = DateTime.now().toUtc();
      final attempt = CancelToken();
      final detach = job.onCancel(attempt.cancel);
      Sample failure(Outcome why) => Sample(
        target: t,
        at: start,
        outcome: why,
        family: switch (InternetAddress.tryParse(t.host)?.type) {
          InternetAddressType.IPv4 => Family.ipv4,
          InternetAddressType.IPv6 => Family.ipv6,
          _ => t.family,
        },
      );
      Sample result;
      try {
        result = await probe
            .run(t, attempt)
            .timeout(
              // Real probes own their deadlines and keep the completed stages.
              // Let their timeout reach us before the stuck-probe watchdog.
              Duration(milliseconds: t.timeoutMs + 100),
              onTimeout: () {
                attempt.cancel();
                return failure(Outcome.timeout);
              },
            );
      } on TimeoutException {
        attempt.cancel();
        result = failure(Outcome.timeout);
      } on CancelledException {
        return;
      } catch (_) {
        result = failure(Outcome.error);
      } finally {
        detach();
      }
      if (job.cancelled || result.outcome == Outcome.cancelled) return;
      receive(result);
      if (result.outcome != Outcome.timeout &&
          result.outcome != Outcome.unreachable) {
        break;
      }
    }
  }

  void cancel([String? id]) {
    _queue.removeWhere((t) => id == null || t.id == id);
    if (id == null) {
      _next.clear();
    } else {
      _next.remove(id);
    }
    for (final e in _active.entries) {
      if (id == null || e.key == id) e.value.cancel();
    }
    _pump();
  }

  Future<void> close() {
    _closed = true;
    cancel();
    return idle;
  }
}
