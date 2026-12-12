import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/probes/dns_wire.dart';
import 'package:netdiag/probes/transport.dart';

final loopback = InternetAddress.loopbackIPv4;

Target dns(
  DnsMode mode,
  int port, {
  Family family = Family.auto,
  int timeout = 2500,
}) => Target(
  id: 'test',
  name: '本地解析',
  host: mode == DnsMode.system ? 'localhost' : 'fixture.test',
  protocol: Protocol.dns,
  dnsMode: mode,
  dnsServer: mode == DnsMode.system ? null : loopback.address,
  family: family,
  port: port,
  timeoutMs: timeout,
);

Uint8List answer(
  Uint8List request, {
  int flags = 0x8180,
  List<int> ip = const [198, 18, 0, 5],
  List<int> owner = const [0xc0, 12],
}) => Uint8List.fromList([
  request[0],
  request[1],
  flags >> 8,
  flags & 255,
  0,
  1,
  0,
  ip.isEmpty ? 0 : 1,
  0,
  0,
  0,
  0,
  ...request.skip(12),
  if (ip.isNotEmpty) ...[
    ...owner,
    0, ip.length == 4 ? 1 : 28, 0, 1, // type and class
    0, 0, 0, 60, 0, ip.length, ...ip,
  ],
]);

Future<int> udpServer(
  void Function(RawDatagramSocket socket, Datagram packet) receive,
) async {
  final server = await RawDatagramSocket.bind(loopback, 0);
  server.writeEventsEnabled = false;
  server.listen((event) {
    if (event != RawSocketEvent.read) return;
    final packet = server.receive();
    if (packet != null) receive(server, packet);
  });
  addTearDown(server.close);
  return server.port;
}

void main() {
  const probe = TransportProbe();

  test('system resolver for localhost, IPv4 only', () async {
    final target = dns(DnsMode.system, 53, family: Family.ipv4);
    final result = await probe.run(target, CancelToken());
    expect(result.outcome, Outcome.ok);
    expect(result.family, Family.ipv4);
    expect(result.addresses, contains(loopback.address));
    expect(result.ms, result.stages['dns']);
    expect(result.detail, contains('缓存未知'));
  });

  test(
    'UDP ignores the wrong transaction and accepts a Fake-IP A answer',
    () async {
      final port = await udpServer((server, packet) {
        final wrong = answer(packet.data);
        wrong[0] ^= 1;
        server.send(wrong, packet.address, packet.port);
        server.send(answer(packet.data), packet.address, packet.port);
      });
      final result = await probe.run(dns(DnsMode.udp, port), CancelToken());
      expect(result.outcome, Outcome.ok);
      expect(result.family, Family.ipv4);
      expect(result.addresses, ['198.18.0.5']);
      expect(result.ms, result.stages['dns']);
    },
  );

  test('UDP ignores replies from another source port and times out', () async {
    final other = await RawDatagramSocket.bind(loopback, 0);
    addTearDown(other.close);
    final port = await udpServer((_, packet) {
      other.send(answer(packet.data), packet.address, packet.port);
    });
    final target = dns(DnsMode.udp, port, timeout: 200);
    final result = await probe.run(target, CancelToken());
    expect(result.outcome, Outcome.timeout);
    expect(result.ms, isNull);
    expect(result.stages, isEmpty);
  });

  test(
    'TCP reads a split length prefix and an AAAA answer over IPv4',
    () async {
      final server = await ServerSocket.bind(loopback, 0);
      addTearDown(server.close);
      server.listen((peer) {
        final buffer = <int>[];
        peer.listen((chunk) async {
          buffer.addAll(chunk);
          if (buffer.length < 2 ||
              buffer.length < 2 + (buffer[0] << 8) + buffer[1]) {
            return;
          }
          final request = Uint8List.fromList(buffer.sublist(2));
          expect(request[request.length - 3], 28);
          final response = answer(
            request,
            ip: InternetAddress('2001:db8::1').rawAddress,
          );
          peer.add([response.length >> 8]);
          await peer.flush();
          await Future<void>.delayed(const Duration(milliseconds: 10));
          peer.add([response.length & 255, ...response]);
          await peer.close();
        });
      });
      final target = dns(DnsMode.tcp, server.port, family: Family.ipv6);
      final result = await probe.run(target, CancelToken());
      expect(result.outcome, Outcome.ok, reason: result.detail);
      expect(result.family, Family.ipv6);
      expect(result.addresses, ['2001:db8::1']);
      expect(result.stages.keys, ['dns']);
      expect(result.ms, result.stages['dns']);
    },
  );

  for (final (flags, outcome, label) in [
    (0x8182, Outcome.servfail, 'SERVFAIL'),
    (0x8183, Outcome.nxdomain, 'NXDOMAIN'),
    (0x8185, Outcome.refused, 'REFUSED'),
    (0x8380, Outcome.error, '截断'),
    (0x8180, Outcome.error, 'NODATA'),
  ]) {
    test(
      'DNS $label preserves reply latency without claiming success',
      () async {
        final port = await udpServer((server, packet) {
          final reply = answer(packet.data, flags: flags, ip: const []);
          server.send(reply, packet.address, packet.port);
        });
        final result = await probe.run(dns(DnsMode.udp, port), CancelToken());
        expect(result.outcome, outcome);
        expect(result.ms, isNull);
        expect(result.stages.keys, ['dns']);
        expect(result.detail, contains(label));
      },
    );
  }

  test('DNS parser refuses malformed lengths, loops and unrelated answers', () {
    final query = DnsQuery('fixture.test', Family.ipv4);
    final request = query.encode();
    final response = answer(request);
    for (var end = 0; end < response.length; end++) {
      expect(
        () => query.decode(Uint8List.sublistView(response, 0, end)),
        throwsFormatException,
      );
    }
    final loop = answer(request, owner: [0xc0, request.length]);
    expect(() => query.decode(loop), throwsFormatException);
    final mismatch = answer(request);
    mismatch[13] = 0x61;
    expect(() => query.decode(mismatch), throwsFormatException);
    final unrelated = answer(request, owner: [1, 97, 0]);
    expect(query.decode(unrelated).addresses, isEmpty);
    for (final bad in ['.test', 'a..test', '${'x' * 64}.test']) {
      expect(() => DnsQuery(bad, Family.ipv4).encode(), throwsFormatException);
    }
  });

  test('DNS parser follows a matched question through a CNAME', () {
    final query = DnsQuery('fixture.test', Family.ipv4);
    final request = query.encode();
    final response = answer(request, owner: [1, 97, 0]);
    response[7] = 2;
    final cname = Uint8List.fromList([
      ...response,
      0xc0,
      12,
      0,
      5,
      0,
      1,
      0,
      0,
      0,
      60,
      0,
      3,
      1,
      97,
      0,
    ]);
    expect(query.decode(cname).addresses, ['198.18.0.5']);
  });
}
