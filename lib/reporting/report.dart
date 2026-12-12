import 'dart:convert';
import 'dart:io';

import '../core/models.dart';
import '../diagnostics/diagnostics.dart';
import '../storage/history.dart';

/// Whitelist safe fields instead of trying to find secrets in arbitrary text.
Map<String, dynamic> buildReport(
  List<Sample> rows,
  List<Finding> conclusions, {
  bool redacted = true,
  Event? event,
  Thresholds thresholds = const Thresholds(),
}) {
  final ids = <String, int>{};
  final sessions = <String, int>{};
  for (final s in rows) {
    ids.putIfAbsent(s.target.id, () => ids.length + 1);
  }
  List<Map<String, dynamic>> serialize(Iterable<Finding> fs) =>
      fs.map((v) => v.toJson(redacted: redacted, aliases: ids)).toList();
  return {
    'version': '0.1.0',
    'generatedUtc': DateTime.now().toUtc().toIso8601String(),
    'redacted': redacted,
    'samples': rows.length,
    if (event != null)
      'event': {
        'kind': event.kind,
        'at': event.at.toUtc().toIso8601String(),
        'before': rows.where((s) => s.at.isBefore(event.at)).length,
        'after': rows.where((s) => !s.at.isBefore(event.at)).length,
      },
    'findings': serialize(conclusions),
    if (event != null) ...{
      'beforeFindings': serialize(
        diagnose(
          rows.where((s) => s.at.isBefore(event.at)),
          thresholds: thresholds,
        ),
      ),
      'afterFindings': serialize(
        diagnose(
          rows.where((s) => !s.at.isBefore(event.at)),
          thresholds: thresholds,
        ),
      ),
    },
    'measurements': [
      for (final s in rows)
        if (!redacted)
          s.toJson()
        else
          {
            'target': ids.putIfAbsent(s.target.id, () => ids.length + 1),
            'at': s.at.toUtc().toIso8601String(),
            'protocol': s.target.protocol.name,
            'region': s.target.region.name,
            'family': s.family.name,
            'outcome': s.outcome.name,
            if (const {
              'dns',
              'tcp',
              'tls',
              'send',
              'ttfb',
              'download',
              'icmp',
              'http',
            }.contains(s.failedStage))
              'failedStage': s.failedStage,
            'environment': sessions.putIfAbsent(
              s.environment,
              () => sessions.length + 1,
            ),
            'ms': s.ms,
            'payloadBytes': s.payloadBytes,
            'statusCode': s.statusCode,
            'simulated': s.simulated,
            'stages': {
              for (final k in [
                'dns',
                'tcp',
                'tls',
                'send',
                'ttfb',
                'download',
                'total',
              ])
                if (s.stages.containsKey(k)) k: s.stages[k],
            },
          },
    ],
  };
}

Future<File> exportReport(Directory folder, Map<String, dynamic> report) async {
  await folder.create(recursive: true);
  final file = File(
    '${folder.path}/NetDiag-${DateTime.now().millisecondsSinceEpoch}.json',
  );
  return file.writeAsString(
    const JsonEncoder.withIndent('  ').convert(report),
    flush: true,
  );
}
