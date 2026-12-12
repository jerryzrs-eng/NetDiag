import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/scheduler/scheduler.dart';

Target target(String id, {int timeoutMs = 3000, bool enabled = true}) => Target(
  id: id,
  name: id,
  host: 'fixture.test',
  protocol: Protocol.https,
  family: Family.ipv6,
  timeoutMs: timeoutMs,
  enabled: enabled,
);

Sample result(Target t, [Outcome outcome = Outcome.ok]) => Sample(
  target: t,
  at: DateTime.utc(2026),
  outcome: outcome,
  family: t.family,
  ms: outcome == Outcome.ok ? 25 : null,
);

class _Probe implements Probe {
  _Probe(this.call);

  final Future<Sample> Function(Target target, CancelToken token) call;
  final started = <String>[];
  final tokens = <CancelToken>[];
  int active = 0;
  int peak = 0;

  @override
  Future<Sample> run(Target target, CancelToken token) async {
    started.add(target.id);
    tokens.add(token);
    active++;
    if (active > peak) peak = active;
    try {
      return await call(target, token);
    } finally {
      active--;
    }
  }
}

void main() {
  late List<Sample> received;
  setUp(() => received = []);

  test(
    'bounded concurrency, FIFO queue, capacity and per-id deduplication',
    () async {
      final gates = {
        for (final id in ['a', 'b', 'c', 'd']) id: Completer<void>(),
      };
      final probe = _Probe((t, _) async {
        await gates[t.id]!.future;
        return result(t);
      });
      final scheduler = ProbeScheduler(
        probe,
        received.add,
        parallelism: 2,
        capacity: 4,
      );
      addTearDown(scheduler.close);
      expect(scheduler.submit(target('a')), isTrue);
      expect(scheduler.submit(target('b')), isTrue);
      expect(scheduler.submit(target('a')), isFalse);
      expect(scheduler.submit(target('c')), isTrue);
      expect(scheduler.submit(target('c')), isFalse);
      expect(scheduler.submit(target('d')), isTrue);
      expect(scheduler.submit(target('overflow')), isFalse);
      expect((scheduler.running, scheduler.pending), (2, 2));
      expect(probe.started, ['a', 'b']);
      final waiting = Future.wait([scheduler.idle, scheduler.idle]);
      gates['b']!.complete();
      await pumpEventQueue();
      expect(probe.started, ['a', 'b', 'c']);
      expect((scheduler.running, scheduler.pending), (2, 1));
      for (final gate in gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      await waiting;
      expect(probe.started, ['a', 'b', 'c', 'd']);
      expect(probe.peak, 2);
      expect(received.map((s) => s.target.id), unorderedEquals(gates.keys));
      expect((scheduler.running, scheduler.pending), (0, 0));
    },
  );

  test('ticks skip disabled and recently measured targets without accumulating work', () async {
    final probe = _Probe((t, _) async => result(t));
    final scheduler = ProbeScheduler(probe, received.add);
    addTearDown(scheduler.close);
    final targets = [target('auto'), target('off', enabled: false)];
    for (var i = 0; i < 500; i++) {
      scheduler.tick(targets);
    }
    await scheduler.idle;
    scheduler.tick(targets);
    await scheduler.idle;
    expect(probe.started, ['auto']);
    // Manual diagnosis may bypass the next periodic deadline.
    expect(scheduler.submit(targets.first), isTrue);
    await scheduler.idle;
    scheduler.cancel('auto');
    scheduler.tick(targets);
    await scheduler.idle;
    expect(probe.started, ['auto', 'auto', 'auto']);
  });

  test(
    'target cancellation drops queued work and discards a late success',
    () async {
      final gate = Completer<void>();
      final probe = _Probe((t, token) async {
        if (t.id == 'active') await gate.future;
        return result(t);
      });
      final scheduler = ProbeScheduler(probe, received.add, parallelism: 1);
      addTearDown(scheduler.close);
      scheduler.tick([target('active'), target('queued'), target('keep')]);
      scheduler.cancel('queued');
      scheduler.cancel('active');
      expect(probe.tokens.single.cancelled, isTrue);
      gate.complete();
      await scheduler.idle;
      expect(probe.started, ['active', 'keep']);
      expect(received.single.target.id, 'keep');
    },
  );

  test(
    'cancel all is resumable, and close is terminal and idempotent',
    () async {
      final probe = _Probe((t, token) async {
        await token.whenCancelled;
        token.check();
        return result(t);
      });
      final scheduler = ProbeScheduler(
        probe,
        received.add,
        parallelism: 2,
        retries: 2,
      );
      final targets = [target('a'), target('b'), target('queued')];
      scheduler.tick(targets);
      scheduler.cancel();
      await scheduler.idle;
      scheduler.tick(targets);
      await scheduler.close();
      await scheduler.close();
      expect(scheduler.submit(target('late')), isFalse);
      scheduler.tick(targets);
      expect(probe.started, ['a', 'b', 'a', 'b']);
      expect(probe.tokens.every((token) => token.cancelled), isTrue);
      expect((scheduler.running, scheduler.pending, probe.active), (0, 0, 0));
      expect(received, isEmpty);
    },
  );

  test(
    'independent timeout aborts the attempt and ignores late results',
    () async {
      final lateResult = Completer<Sample>();
      final stalled = target('stalled', timeoutMs: 35);
      final probe = _Probe(
        (t, _) async =>
            t.id == stalled.id ? await lateResult.future : result(t),
      );
      final scheduler = ProbeScheduler(probe, received.add, parallelism: 1);
      addTearDown(scheduler.close);
      scheduler.tick([stalled, target('next')]);
      await scheduler.idle;
      expect(probe.tokens.first.cancelled, isTrue);
      expect(probe.tokens.last.cancelled, isFalse);
      expect(received.map((s) => s.outcome), [Outcome.timeout, Outcome.ok]);
      expect(received.first.target.id, stalled.id);
      expect(received.first.family, Family.ipv6);
      expect(received.first.at.isUtc, isTrue);
      expect(received.first.ms, isNull);
      lateResult.complete(result(stalled));
      await pumpEventQueue();
      expect(received.length, 2);
    },
  );

  test('transient failures preserve every attempt, use fresh tokens and stop on success', () async {
    var attempt = 0;
    final probe = _Probe((t, _) async {
      attempt++;
      if (attempt == 1) throw TimeoutException('fixture');
      return result(t, attempt == 2 ? Outcome.unreachable : Outcome.ok);
    });
    final scheduler = ProbeScheduler(probe, received.add, retries: 2);
    addTearDown(scheduler.close);
    scheduler.submit(target('a'));
    await scheduler.idle;
    expect(received.map((s) => s.outcome), [
      Outcome.timeout,
      Outcome.unreachable,
      Outcome.ok,
    ]);
    expect(probe.tokens.toSet().length, 3);
    expect(probe.tokens.first.cancelled, isTrue);
    expect(probe.tokens.last.cancelled, isFalse);
    expect(probe.peak, 1);
  });

  test('persistent timeouts stop after the configured retry budget', () async {
    final probe = _Probe((t, _) async => result(t, Outcome.timeout));
    final scheduler = ProbeScheduler(probe, received.add, retries: 1);
    addTearDown(scheduler.close);
    scheduler.submit(target('a'));
    await scheduler.idle;
    expect(received.map((s) => s.outcome), [Outcome.timeout, Outcome.timeout]);
    expect(probe.started, ['a', 'a']);
  });

  test(
    'errors, rejections and cancellation do not retry or block later work',
    () async {
      final probe = _Probe(
        (t, _) async => switch (t.id) {
          'exception' => throw StateError('fixture'),
          'cancelled' => result(t, Outcome.cancelled),
          'access' => result(t, Outcome.denied),
          'refused' => result(t, Outcome.refused),
          _ => result(t),
        },
      );
      final scheduler = ProbeScheduler(
        probe,
        received.add,
        parallelism: 1,
        retries: 2,
      );
      addTearDown(scheduler.close);
      final ids = ['exception', 'cancelled', 'access', 'refused', 'final'];
      scheduler.tick(ids.map(target));
      await scheduler.idle;
      expect(probe.started, ids);
      expect(received.map((s) => s.outcome), [
        Outcome.error,
        Outcome.denied,
        Outcome.refused,
        Outcome.ok,
      ]);
      expect(received.first.ms, isNull);
    },
  );

  test('cancellation by a result listener stops further retries', () async {
    final probe = _Probe((t, _) async => result(t, Outcome.unreachable));
    late ProbeScheduler scheduler;
    scheduler = ProbeScheduler(probe, (sample) {
      received.add(sample);
      scheduler.cancel(sample.target.id);
    }, retries: 2);
    addTearDown(scheduler.close);
    scheduler.submit(target('a'));
    await scheduler.idle;
    expect(received.single.outcome, Outcome.unreachable);
    expect(probe.started, ['a']);
  });
}
