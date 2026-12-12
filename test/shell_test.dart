import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/monitoring/monitor.dart';
import 'package:netdiag/platforms/tray.dart';
import 'package:netdiag/storage/history.dart';
import 'package:netdiag/ui/app.dart';

class _Stub implements Probe, NetworkPlatform {
  @override
  Future<Sample> run(Target target, CancelToken token) async => Sample(
    target: target,
    at: Monitor.now(),
    outcome: Outcome.ok,
    ms: 14,
    stages: const {'dns': 2, 'tcp': 3, 'tls': 5, 'ttfb': 4, 'total': 14},
  );
  @override
  Future<Map<String, dynamic>> snapshot() async => {'interfaces': []};
  @override
  Future<Sample> ping(Target target, CancelToken token) => run(target, token);
}

void main() {
  for (final size in [
    const Size(1280, 720),
    const Size(700, 600),
    const Size(360, 740),
  ]) {
    testWidgets('Navigate, mark and inspect at $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final stub = _Stub();
      final monitor = Monitor(History.openAt(':memory:'), stub, stub, [
        const Target(
          id: 'home',
          name: '网关',
          host: '192.0.2.1',
          protocol: Protocol.icmp,
        ),
        const Target(
          id: 'site',
          name: '示例网站',
          host: 'example.test',
          protocol: Protocol.https,
        ),
      ], Directory.systemTemp);
      monitor.paused = true;
      if (size.width < 1000) monitor.configure(mode: 'dark');
      await monitor.inspect();
      await tester.pumpWidget(NetDiagApp(monitor, Tray(monitor)));
      await tester.pumpAndSettle();
      expect(find.text('往返延迟'), findsOneWidget);
      await tester.tap(
        size.width < 660 ? find.byTooltip('刚才卡了一下') : find.text('刚才卡了一下'),
      );
      await tester.pumpAndSettle();
      expect(monitor.store.events(), hasLength(1));
      for (final i in [1, 2, 3, 4, 5, 6, 0]) {
        if (size.width < 660) {
          await tester.tap(find.byTooltip('导航'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byIcon(icons[i]).first);
        await tester.pumpAndSettle();
        expect(find.text(sections[i]), findsWidgets);
        if (i == 3) {
          await tester.tap(find.byType(ListTile).first);
          await tester.pumpAndSettle();
          expect(find.text('标记前后各 3 分钟'), findsOneWidget);
        }
      }
      await tester.pumpWidget(const SizedBox());
      await monitor.shutdown();
    });
  }
}
