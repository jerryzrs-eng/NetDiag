import 'package:netdiag/core/models.dart';

const endpoint = Target(
  id: 'node',
  name: '目标节点',
  host: 'node.test',
  protocol: Protocol.icmp,
  region: Region.domestic,
  intervalSec: 5,
);

Sample point(
  int index, {
  Target target = endpoint,
  double? ms = 10,
  Outcome outcome = Outcome.ok,
  int? status,
  Map<String, double> stages = const {},
  Family family = Family.ipv4,
  String path = 'unknown',
  String environment = '',
  String? failedStage,
  bool simulated = false,
  String? detail,
  List<String> addresses = const [],
}) => Sample(
  target: target,
  at: DateTime.utc(2025).add(Duration(seconds: index * 5)),
  outcome: outcome,
  ms: outcome == Outcome.ok ? ms : null,
  stages: stages,
  path: path,
  environment: environment,
  failedStage: failedStage,
  simulated: simulated,
  family: family,
  statusCode: status,
  detail: detail,
  addresses: addresses,
);

Target service(
  String host,
  Protocol protocol, {
  Region region = Region.custom,
}) => Target(
  id: '$host-${protocol.name}',
  name: '节点 $host',
  host: host,
  protocol: protocol,
  region: region,
  intervalSec: 5,
);
