import 'dart:convert';
import 'dart:io';

import 'package:netdiag/core/models.dart';
import 'package:netdiag/diagnostics/diagnostics.dart';
import 'package:netdiag/platforms/windows.dart';
import 'package:netdiag/probes/transport.dart';
import 'package:netdiag/reporting/report.dart';
import 'package:netdiag/scheduler/scheduler.dart';
import 'package:netdiag/simulation/simulation.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first != '--live') {
    for (final scenario in Scenario.values) {
      final findings = diagnose(simulate(scenario));
      stdout.writeln(
        '${scenario.name}  ${findings.map((f) => f.code).join(", ")}',
      );
    }
    return;
  }
  const platform = WindowsNetwork();
  final net = await platform.snapshot();
  final targets = (jsonDecode(
    File('assets/targets.json').readAsStringSync(),
  ) as List).map((v) => Target.fromJson(v)).where((t) => t.enabled);
  final rows = <Sample>[];
  final scheduler = ProbeScheduler(
    const LiveProbe(platform, TransportProbe()),
    rows.add,
    parallelism: 2,
  );
  for (final t in targets) {
    scheduler.submit(
      t.host == '@gateway' && net['gateway'] != null
          ? t.withChanges({'host': net['gateway']})
          : t,
    );
  }
  await scheduler.idle;
  await scheduler.close();
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'interfaces': (net['interfaces'] as List?)?.length,
      'gatewayDetected': net['gateway'] != null,
      'dnsCount': (net['dns'] as List?)?.length,
      'proxyType': net['proxy'],
      ...buildReport(rows, diagnose(rows)),
    }),
  );
}
