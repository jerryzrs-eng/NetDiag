import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/storage/history.dart';
import 'package:netdiag/core/models.dart';

void main() {
  const t = Target(
    id: 'a',
    name: 'local',
    host: '127.0.0.1',
    protocol: Protocol.icmp,
  );
  final now = DateTime.now().toUtc();
  test('SQLite persists data, isolates simulations, prunes and clears', () {
    final dir = Directory.systemTemp.createTempSync('netdiag');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/h.db';
    final store = History.openAt(path);
    final stale = now.subtract(const Duration(days: 9));
    final sample = Sample(target: t, at: now, outcome: Outcome.ok, ms: 2);
    store.write(sample);
    store.write(Sample(target: t, at: stale, outcome: Outcome.timeout));
    expect(
      () => store.write(
        Sample(target: t, at: now, outcome: Outcome.ok, simulated: true),
      ),
      throwsArgumentError,
    );
    store.environment({'test': true});
    store.mark('manual', 'test', stale, [
      {'example': 1},
    ]);
    store.set('key', 'survives');
    store.close();
    final reopened = History.openAt(path);
    addTearDown(reopened.close);
    expect(reopened.read(stale).last.toJson(), sample.toJson());
    expect(reopened.read(stale).first.ms, isNull);
    expect(reopened.findings(reopened.events().single.id).single['example'], 1);
    reopened.prune(now.subtract(const Duration(days: 1)));
    expect(reopened.events(), isEmpty);
    expect(reopened.read(stale), hasLength(1));
    expect(reopened.db.select('SELECT * FROM hourly').single['total'], 2);
    reopened.clear();
    expect(reopened.read(stale), isEmpty);
    expect(reopened.setting('key'), 'survives');
  });
  test('migrate v1 keeps settings and old measurements', () {
    final h = History.openAt(':memory:');
    h.set('foo', true);
    h.write(Sample(target: t, at: now, outcome: Outcome.ok, ms: 0));
    h.db.execute(
      'DROP TABLE hourly;DROP TABLE environment;DROP TABLE findings;PRAGMA user_version=1',
    );
    final next = History(h.db);
    expect(next.db.userVersion, 2);
    expect(next.setting('foo'), true);
    expect(next.read(now).single.ms, 0);
    next.close();
  });
}
