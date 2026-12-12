import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/models.dart';

typedef Event = ({int id, DateTime at, String kind, String title});

class History {
  History(this.db) {
    _migrate();
  }
  final Database db;
  static History openAt(String path) {
    if (Platform.isWindows) {
      open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open('winsqlite3.dll'),
      );
    }
    final db = path == ':memory:' ? sqlite3.openInMemory() : sqlite3.open(path);
    try {
      return History(db);
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  void _migrate() {
    if (db.userVersion > 2) throw StateError('数据库版本较新，请使用新版 NetDiag');
    db.execute(
      'PRAGMA busy_timeout=2000; PRAGMA journal_mode=WAL; PRAGMA secure_delete=ON;',
    );
    _transaction(() {
      if (db.userVersion < 1) {
        db.execute("""
        CREATE TABLE samples(t INTEGER NOT NULL, body TEXT NOT NULL);
        CREATE INDEX sample_time ON samples(t);
        CREATE TABLE events(id INTEGER PRIMARY KEY, t INTEGER NOT NULL, kind TEXT NOT NULL, title TEXT NOT NULL);
        CREATE INDEX event_time ON events(t);
        CREATE TABLE settings(k TEXT PRIMARY KEY,v TEXT NOT NULL);
        PRAGMA user_version=1;
        """);
      }
      if (db.userVersion < 2) {
        db.execute("""
        CREATE TABLE hourly(bucket INTEGER, series TEXT, n INTEGER, ok INTEGER, total REAL, timed INTEGER, PRIMARY KEY(bucket,series));
        CREATE TABLE environment(t INTEGER PRIMARY KEY, body TEXT NOT NULL);
        CREATE TABLE findings(event INTEGER PRIMARY KEY, body TEXT NOT NULL);
        PRAGMA user_version=2;
        """);
      }
    });
  }

  void _transaction(void Function() work) {
    db.execute('BEGIN IMMEDIATE');
    try {
      work();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  void write(Sample sample) {
    if (sample.simulated) throw ArgumentError('模拟样本禁止写入真实历史');
    if (!sample.ok && sample.ms != null) throw ArgumentError('失败耗时必须为空');
    final t = sample.at.millisecondsSinceEpoch;
    final series = jsonEncode([
      sample.target.id,
      sample.target.host,
      sample.target.protocol.name,
      sample.family.name,
      sample.path,
      sample.environment,
      sample.target.effectivePort,
      sample.target.path,
      sample.target.dnsMode.name,
      sample.target.dnsServer,
      sample.target.family.name,
    ]);
    _transaction(() {
      db.execute('INSERT INTO samples VALUES(?,?)', [
        t,
        jsonEncode(sample.toJson()),
      ]);
      db.execute(
        """INSERT INTO hourly VALUES(?,?,1,?,?,?)
      ON CONFLICT(bucket,series) DO UPDATE SET n=n+1,ok=ok+excluded.ok,total=total+excluded.total,timed=timed+excluded.timed""",
        [
          t ~/ 3600000,
          series,
          sample.ok ? 1 : 0,
          sample.ms ?? 0,
          sample.ms == null ? 0 : 1,
        ],
      );
    });
  }

  void environment(Map<String, dynamic> snapshot) {
    db.execute('INSERT OR REPLACE INTO environment VALUES(?,?)', [
      DateTime.now().millisecondsSinceEpoch,
      jsonEncode(snapshot),
    ]);
  }

  List<Sample> read(DateTime start, {DateTime? end, int limit = 3000}) {
    final rows = db.select(
      'SELECT body FROM samples WHERE t BETWEEN ? AND ? ORDER BY t DESC,rowid DESC LIMIT ?',
      [
        start.millisecondsSinceEpoch,
        (end ?? DateTime.now()).millisecondsSinceEpoch,
        limit,
      ],
    );
    return rows.reversed
        .map((r) => Sample.fromJson(jsonDecode(r['body'])))
        .toList();
  }

  Event mark(
    String kind,
    String title,
    DateTime at,
    List<Map<String, dynamic>> evidence,
  ) {
    late int id;
    _transaction(() {
      db.execute('INSERT INTO events(t,kind,title) VALUES(?,?,?)', [
        at.millisecondsSinceEpoch,
        kind,
        title,
      ]);
      id = db.lastInsertRowId;
      db.execute('INSERT INTO findings VALUES(?,?)', [
        id,
        jsonEncode(evidence),
      ]);
    });
    return (id: id, at: at, kind: kind, title: title);
  }

  List<Event> events({int limit = 100}) => db
      .select('SELECT * FROM events ORDER BY t DESC, id DESC LIMIT ?', [limit])
      .map<Event>(
        (r) => (
          id: r['id'] as int,
          at: DateTime.fromMillisecondsSinceEpoch(r['t'], isUtc: true),
          kind: r['kind'] as String,
          title: r['title'] as String,
        ),
      )
      .toList();

  List<dynamic> findings(int id) {
    final rows = db.select('SELECT body FROM findings WHERE event=?', [id]);
    return rows.isEmpty ? [] : jsonDecode(rows.first['body']);
  }

  dynamic setting(String key) {
    final rows = db.select('SELECT v FROM settings WHERE k=?', [key]);
    return rows.isEmpty ? null : jsonDecode(rows.first['v']);
  }

  void set(String key, Object value) => db.execute(
    'INSERT OR REPLACE INTO settings VALUES(?,?)',
    [key, jsonEncode(value)],
  );

  void prune(DateTime before) {
    final boundary = before.millisecondsSinceEpoch;
    _transaction(() {
      for (final table in ['samples', 'events', 'environment']) {
        db.execute('DELETE FROM $table WHERE t<?', [boundary]);
      }
      db.execute(
        'DELETE FROM findings WHERE event NOT IN (SELECT id FROM events)',
      );
      db.execute('DELETE FROM hourly WHERE bucket<?', [boundary ~/ 3600000]);
    });
  }

  void clear() {
    _transaction(() {
      for (final table in [
        'samples',
        'events',
        'environment',
        'findings',
        'hourly',
      ]) {
        db.execute('DELETE FROM $table');
      }
    });
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    db.execute('VACUUM');
  }

  void close() => db.dispose();
}
