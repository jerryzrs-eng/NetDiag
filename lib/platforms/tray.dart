import 'dart:io';

import 'package:flutter/services.dart';

import '../monitoring/monitor.dart';

class Tray {
  Tray(this.monitor, {this.testFolder});
  final Monitor monitor;
  final String? testFolder;
  bool available = false;
  static const channel = MethodChannel('netdiag/tray');
  void _log(String action) {
    if (testFolder != null) {
      File('$testFolder/tray.log')
          .writeAsStringSync('$action\n', mode: FileMode.append, flush: true);
    }
  }

  Future<void> start() async {
    if (!Platform.isWindows) return;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'toggle':
          await toggle();
        case 'mark':
          monitor.mark();
          _log('mark');
        case 'hidden':
          monitor.hidden = call.arguments as bool;
          monitor.refresh();
          _log(monitor.hidden ? 'hidden' : 'shown');
        case 'quit':
          await quit();
      }
    });
    try {
      available = await channel.invokeMethod<bool>('init') ?? false;
      await channel.invokeMethod('paused', monitor.paused);
      await channel.invokeMethod('closeToTray', monitor.closeToTray);
      _log('ready');
    } on MissingPluginException {
      available = false;
    }
  }

  Future<void> toggle() async {
    await monitor.setPaused(!monitor.paused);
    if (available) await channel.invokeMethod('paused', monitor.paused);
    _log(monitor.paused ? 'paused' : 'resumed');
  }

  Future<void> closeToTray(bool v) async {
    monitor.configure(tray: v);
    if (available) await channel.invokeMethod('closeToTray', v);
  }

  Future<void> quit() async {
    await monitor.shutdown();
    _log('quit');
    try {
      await channel.invokeMethod('exit');
    } on MissingPluginException {
      await SystemNavigator.pop();
    }
  }
}
