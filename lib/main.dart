import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/models.dart';
import 'monitoring/monitor.dart';
import 'platforms/tray.dart';
import 'platforms/windows.dart';
import 'probes/transport.dart';
import 'storage/history.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final test = env['NETDIAG_TEST_DIR'];
  final root = Directory(
    test ??
        env['NETDIAG_DATA_DIR'] ??
        '${env["LOCALAPPDATA"] ?? Directory.systemTemp.path}/NetDiag',
  );
  final defaults = test != null
      ? [
          const Target(
            id: 'loop',
            name: '本机回环',
            host: '127.0.0.1',
            protocol: Protocol.icmp,
            intervalSec: 5,
          ),
        ]
      : (jsonDecode(await rootBundle.loadString('assets/targets.json')) as List)
            .map((v) => Target.fromJson(v))
            .toList();
  const platform = WindowsNetwork();
  const probe = LiveProbe(platform, TransportProbe());
  late Monitor monitor;
  try {
    root.createSync(recursive: true);
    monitor = Monitor(
      History.openAt('${root.path}/netdiag.db'),
      platform,
      probe,
      defaults,
      root,
    );
  } catch (_) {
    monitor = Monitor(
      History.openAt(':memory:'),
      platform,
      probe,
      defaults,
      root,
    )..warning = '无法打开历史库。请检查权限或数据库版本，本次数据仅保留至退出。';
  }
  final tray = Tray(monitor, testFolder: test);
  await tray.start();
  runApp(NetDiagApp(monitor, tray));
  unawaited(monitor.start());
}
