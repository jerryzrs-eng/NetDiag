import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../diagnostics/diagnostics.dart';
import '../scheduler/scheduler.dart';
import '../storage/history.dart';
import '../reporting/report.dart';

class Monitor extends ChangeNotifier {
  Monitor(
    this.store,
    this.platform,
    Probe probe,
    List<Target> defaults,
    this.folder,
  ) {
    scheduler = ProbeScheduler(probe, _record);
    final saved = store.setting('targets') as List?;
    targets =
        saved?.map((v) => Target.fromJson(v)).toList() ?? List.of(defaults);
    theme = store.setting('theme') ?? 'system';
    retention = store.setting('retention') ?? 7;
    dnsLimit = store.setting('dnsLimit') ?? 300;
    closeToTray = store.setting('tray') ?? true;
    paused = store.setting('paused') ?? false;
    if (!const ['system', 'light', 'dark'].contains(theme) ||
        !const [1, 3, 7, 14, 30].contains(retention) ||
        !const [100, 200, 300, 500, 600, 1000].contains(dnsLimit) ||
        targets.length > 64 ||
        targets.any(
          (t) => t.intervalSec < 2 || t.timeoutMs <= 0 || t.timeoutMs > 30000,
        )) {
      throw const FormatException('Invalid configuration');
    }
    _prune();
    events = store.events();
  }

  static Monitor open(
    Directory folder,
    NetworkPlatform platform,
    Probe probe,
    List<Target> defaults,
  ) {
    History? history;
    try {
      folder.createSync(recursive: true);
      history = History.openAt('${folder.path}/netdiag.db');
      return Monitor(history, platform, probe, defaults, folder);
    } catch (_) {
      history?.close();
      return Monitor(
          History.openAt(':memory:'),
          platform,
          probe,
          defaults,
          folder,
        )
        ..paused = true
        ..warning = '历史或设置读取失败，已暂停。恢复将使用默认目标，本次数据只保留至退出。';
    }
  }

  String _environment = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final History store;
  final Directory folder;
  final NetworkPlatform platform;
  late final ProbeScheduler scheduler;
  late List<Target> targets;
  late List<Event> events;
  late int retention, dnsLimit;
  late String theme;
  late bool closeToTray, paused;
  Map<String, dynamic> network = {};
  final samples = <Sample>[];
  Timer? _tick, _poll, _cleanup, _render;
  bool _closed = false, _polling = false, hidden = false, busy = false;
  String? warning;
  double? rx, tx;
  final _clock = Stopwatch()..start();
  int? _lastRead;
  static DateTime now() => DateTime.now().toUtc();
  Thresholds get thresholds => Thresholds(dnsMs: dnsLimit.toDouble());
  List<Finding> get findings => diagnose(samples, thresholds: thresholds);
  Map? get adapter =>
      (network['interfaces'] as List?)
              ?.where((i) => i['index'] == network['defaultIndex'])
              .firstOrNull
          as Map?;

  void refresh() {
    if (!hidden && !_closed) notifyListeners();
  }

  void _redraw() {
    _render ??= Timer(const Duration(milliseconds: 300), () {
      _render = null;
      refresh();
    });
  }

  void _save(void Function() action) {
    try {
      action();
    } catch (_) {
      warning = '本地数据写入失败，请检查磁盘空间和权限';
    }
  }

  void _prune() =>
      _save(() => store.prune(now().subtract(Duration(days: retention))));

  Future<void> start() async {
    await readNetwork();
    if (_closed) return;
    _schedule();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _schedule());
    _poll = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!paused) unawaited(readNetwork());
    });
    _cleanup = Timer.periodic(const Duration(hours: 1), (_) {
      _prune();
      events = store.events();
      refresh();
    });
  }

  Future<void> readNetwork() async {
    if (_closed || _polling) return;
    _polling = true;
    try {
      final next = await platform.snapshot();
      if (_closed) return;
      final previous = adapter;
      final old = network;
      final changed =
          old['gateway'] != next['gateway'] ||
          old['defaultIndex'] != next['defaultIndex'];
      network = next;
      final current = adapter;
      final stamp = _clock.elapsedMilliseconds;
      double? rate(String key) {
        final a = previous?[key], b = current?[key];
        if (changed ||
            a is! int ||
            b is! int ||
            b < a ||
            _lastRead == null ||
            stamp <= _lastRead!) {
          return null;
        }
        return (b - a) * 1000 / (stamp - _lastRead!);
      }

      rx = rate('rx');
      tx = rate('tx');
      _lastRead = stamp;
      if (changed && old.isNotEmpty) {
        _environment = now().microsecondsSinceEpoch.toRadixString(36);
        _event('network', '默认网络发生变化');
        scheduler.cancel();
        samples.clear();
      }
      if (changed || old.isEmpty) {
        _save(() => store.environment({...network, 'segment': _environment}));
      }
      refresh();
    } catch (_) {
      network = {};
      scheduler.cancel();
      samples.clear();
      refresh();
    } finally {
      _polling = false;
    }
  }

  Target resolve(Target t) => t.host == '@gateway' && network['gateway'] != null
      ? t.withChanges({'host': network['gateway']})
      : t;

  Iterable<Target> get enabled =>
      targets.where((t) => t.enabled && t.host.isNotEmpty).map(resolve);
  void _schedule() {
    if (!paused && !_closed && !_polling && !busy) scheduler.tick(enabled);
  }

  void _record(Sample sample) {
    if (_closed || sample.simulated) return;
    sample = sample.inEnvironment(_environment);
    _save(() => store.write(sample));
    samples.add(sample);
    samples.sort((a, b) => a.at.compareTo(b.at));
    final boundary = now().subtract(const Duration(minutes: 60));
    samples.removeWhere((s) => s.at.isBefore(boundary));
    if (samples.length > 3600) samples.removeRange(0, samples.length - 3600);
    _redraw();
  }

  Future<void> inspect([Target? single]) async {
    if (busy || _closed) return;
    busy = true;
    refresh();
    try {
      if (single == null) {
        for (final t in enabled) {
          scheduler.submit(t);
        }
      } else {
        scheduler.submit(resolve(single));
      }
      await scheduler.idle;
    } finally {
      busy = false;
      refresh();
    }
  }

  Future<void> setPaused(bool value) async {
    paused = value;
    _save(() => store.set('paused', paused));
    if (paused) {
      scheduler.cancel();
    } else {
      await readNetwork();
      _schedule();
    }
    refresh();
  }

  void update(Target t) {
    final index = targets.indexWhere((v) => v.id == t.id);
    final next = List.of(targets);
    if (index < 0) {
      next.add(t);
    } else {
      next[index] = t;
    }
    _replace(next, t.id);
  }

  void remove(Target t) =>
      _replace(targets.where((v) => v.id != t.id).toList(), t.id);
  void _replace(List<Target> next, String id) {
    scheduler.cancel(id);
    samples.removeWhere((s) => s.target.id == id);
    targets = next;
    _save(() => store.set('targets', targets.map((t) => t.toJson()).toList()));
    _schedule();
    refresh();
  }

  void configure({String? mode, int? days, int? dns, bool? tray}) {
    theme = mode ?? theme;
    retention = days ?? retention;
    dnsLimit = dns ?? dnsLimit;
    closeToTray = tray ?? closeToTray;
    _save(() {
      store.set('theme', theme);
      store.set('retention', retention);
      store.set('dnsLimit', dnsLimit);
      store.set('tray', closeToTray);
    });
    if (days != null) {
      _prune();
      events = store.events();
    }
    refresh();
  }

  static const contextWindow = Duration(minutes: 3);
  void _event(String kind, String title) {
    final at = now();
    _save(() {
      final before = store.read(at.subtract(contextWindow), end: at);
      final evidence = diagnose(
        before,
        thresholds: thresholds,
      ).map((f) => f.toJson()).toList();
      store.mark(kind, title, at, evidence);
      events = store.events();
    });
    refresh();
  }

  void mark() {
    _event('manual', '刚才卡了一下');
    if (!paused) unawaited(inspect());
  }

  List<Sample> around(Event event) => store.read(
    event.at.subtract(contextWindow),
    end: event.at.add(contextWindow),
  );
  Future<File> export({Event? event, bool redacted = true}) {
    final rows = event != null
        ? around(event)
        : store.read(now().subtract(const Duration(minutes: 15)));
    return exportReport(
      Directory('${folder.path}/reports'),
      buildReport(
        rows,
        diagnose(rows, thresholds: thresholds),
        redacted: redacted,
        event: event,
        thresholds: thresholds,
      ),
    );
  }

  void clear() {
    scheduler.cancel();
    store.clear();
    samples.clear();
    events.clear();
    refresh();
  }

  Future<void> shutdown() async {
    if (_closed) return;
    _closed = true;
    _tick?.cancel();
    _poll?.cancel();
    _cleanup?.cancel();
    _render?.cancel();
    await scheduler.close();
    store.close();
    dispose();
  }
}
