import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netdiag/core/models.dart';
import 'package:netdiag/probes/transport.dart';

final loopback = InternetAddress.loopbackIPv4;

Target endpoint(
  Protocol protocol,
  int port, {
  String host = '127.0.0.1',
  int timeout = 3000,
}) => Target(
  id: 'test',
  name: '本地测试',
  host: host,
  protocol: protocol,
  port: port,
  family: Family.ipv4,
  timeoutMs: timeout,
);

Future<int> serve(
  void Function(Socket) handle, {
  SecurityContext? context,
}) async {
  final Stream<Socket> server;
  final int port;
  if (context == null) {
    final listener = await ServerSocket.bind(loopback, 0);
    server = listener;
    port = listener.port;
    addTearDown(listener.close);
  } else {
    final listener = await SecureServerSocket.bind(loopback, 0, context);
    server = listener;
    port = listener.port;
    addTearDown(listener.close);
  }
  final peers = <Socket>[];
  server.listen(
    (peer) {
      peers.add(peer);
      handle(peer);
    },
    onError: (Object _) {
      // Expected when the client rejects an untrusted certificate.
    },
  );
  addTearDown(() {
    for (final peer in peers) {
      peer.destroy();
    }
  });
  return port;
}

void reply(Socket peer, String message) {
  peer.listen((_) => peer.write(message), onError: (Object _) {});
}

Future<({SecurityContext server, SecurityContext client})>
certificates() async {
  final dir = await Directory.systemTemp.createTemp('netdiag-tls-');
  try {
    const gitOpenSsl = r'C:\Program Files\Git\usr\bin\openssl.exe';
    final executable = Platform.isWindows && File(gitOpenSsl).existsSync()
        ? gitOpenSsl
        : 'openssl';
    final cert = File('${dir.path}/local.pem');
    final key = File('${dir.path}/local.key');
    // No keys or test roots are checked in or installed in the OS.
    final process = await Process.run(executable, [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=localhost',
      '-addext',
      'subjectAltName=DNS:localhost',
      '-keyout',
      key.path,
      '-out',
      cert.path,
    ]);
    if (process.exitCode != 0) {
      throw StateError('OpenSSL fixture failed: ${process.stderr}');
    }
    return (
      server: SecurityContext()
        ..useCertificateChain(cert.path)
        ..usePrivateKey(key.path),
      client: SecurityContext()..setTrustedCertificates(cert.path),
    );
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  const probe = TransportProbe();

  test(
    'TCP uses a fresh connection and reports only measured stages',
    () async {
      final port = await serve((peer) => peer.destroy());
      final result = await probe.run(
        endpoint(Protocol.tcp, port),
        CancelToken(),
      );
      expect(result.ok, isTrue);
      expect(result.stages.keys, ['tcp']);
      expect(result.ms, result.stages['tcp']);
      expect(result.at.isUtc, isTrue);
      expect(result.family, Family.ipv4);
      expect(result.path, 'unknown');
    },
  );

  test('closed loopback port is refused, not a zero-ms sample', () async {
    final server = await ServerSocket.bind(loopback, 0);
    final port = server.port;
    await server.close();
    final result = await probe.run(endpoint(Protocol.tcp, port), CancelToken());
    expect(result.outcome, Outcome.refused);
    expect(result.failedStage, 'tcp');
    expect(result.ms, isNull);
    expect(result.stages.containsKey('tcp'), isFalse);
  });

  test(
    'HEAD waits for split response headers and ignores interim status',
    () async {
      final request = Completer<String>();
      final port = await serve((peer) {
        var data = '';
        peer.listen((chunk) async {
          data += ascii.decode(chunk);
          if (!data.contains('\r\n\r\n') || request.isCompleted) return;
          request.complete(data);
          await Future<void>.delayed(const Duration(milliseconds: 35));
          peer.write('HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 204');
          await peer.flush();
          await Future<void>.delayed(const Duration(milliseconds: 35));
          peer.write(' No Content\r\nSet-Cookie: hidden\r\n\r\n');
        });
      });
      final target = endpoint(Protocol.http, port, host: 'localhost');
      final result = await probe.run(target, CancelToken());
      expect(result.outcome, Outcome.ok, reason: result.detail);
      expect(result.statusCode, 204);
      expect(
        await request.future,
        startsWith('HEAD / HTTP/1.1\r\nHost: localhost:$port'),
      );
      expect(result.stages.keys, [
        'dns',
        'tcp',
        'send',
        'ttfb',
        'download',
        'total',
      ]);
      expect(result.payloadBytes, greaterThan(80));
      expect(result.stages['ttfb'], greaterThan(15));
      expect(result.stages['download'], greaterThan(15));
      expect(result.ms, result.stages['total']);
      expect(jsonEncode(result.toJson()), isNot(contains('hidden')));
    },
  );

  for (final (status, expected) in [
    (301, Outcome.ok),
    (401, Outcome.denied),
    (403, Outcome.denied),
    (405, Outcome.httpError),
    (407, Outcome.denied),
    (503, Outcome.httpError),
  ]) {
    test(
      'HEAD $status records connectivity without following redirects',
      () async {
        var requests = 0;
        final port = await serve((peer) {
          requests++;
          reply(peer, 'HTTP/1.1 $status Status\r\nLocation: /follow\r\n\r\n');
        });
        final result = await probe.run(
          endpoint(Protocol.http, port),
          CancelToken(),
        );
        expect(requests, 1);
        expect(result.outcome, expected);
        expect(result.failedStage, expected == Outcome.ok ? isNull : 'http');
        expect(result.statusCode, status);
        expect(result.ms, expected == Outcome.ok ? isNotNull : isNull);
        expect(result.stages, contains('total'));
      },
    );
  }

  test('oversized or invalid HTTP response cannot report success', () async {
    for (final response in [
      'wrong\r\n\r\n',
      'HTTP/1.1 200 OK\r\nX: ${'a' * 17000}\r\n\r\n',
    ]) {
      final port = await serve((peer) => reply(peer, response));
      final result = await probe.run(
        endpoint(Protocol.http, port),
        CancelToken(),
      );
      expect(result.outcome, Outcome.error);
      expect(result.statusCode, isNull);
      expect(result.failedStage, 'download');
      expect(result.ms, isNull);
      expect(result.stages, contains('ttfb'));
      expect(result.stages, isNot(contains('download')));
    }
  });

  test(
    'HEAD rejects line breaks and unexpected query strings before connect',
    () async {
      for (final path in [
        '/\r\nX: injected',
        '/?secret',
        '//other',
        '/#data',
      ]) {
        final target = endpoint(Protocol.http, 80).withChanges({'path': path});
        final result = await probe.run(target, CancelToken());
        expect(result.outcome, Outcome.error);
        expect(result.stages, isEmpty);
      }
    },
  );

  test('pre-cancelled probe does no work', () async {
    final token = CancelToken()..cancel();
    final result = await probe.run(endpoint(Protocol.tcp, 80), token);
    expect(result.outcome, Outcome.cancelled);
    expect(result.stages, isEmpty);
  });

  test('HTTP timeout keeps completed phases and releases the peer', () async {
    final closed = Completer<void>();
    final port = await serve((peer) {
      peer.listen((_) {}, onDone: closed.complete, onError: (Object _) {});
    });
    final target = endpoint(Protocol.http, port, timeout: 200);
    final result = await probe.run(target, CancelToken());
    expect(result.outcome, Outcome.timeout);
    expect(result.failedStage, 'ttfb');
    expect(result.ms, isNull);
    expect(result.stages.keys, ['tcp', 'send']);
    await closed.future.timeout(const Duration(seconds: 2));
  });

  test('cancellation tears down an in-progress TLS handshake', () async {
    final token = CancelToken();
    final closed = Completer<void>();
    final port = await serve((peer) {
      peer.listen(
        (_) => token.cancel(),
        onDone: closed.complete,
        onError: (Object _) {},
      );
    });
    final result = await probe.run(endpoint(Protocol.tls, port), token);
    expect(result.outcome, Outcome.cancelled);
    expect(result.failedStage, isNull);
    expect(result.stages.keys, ['tcp']);
    await closed.future.timeout(const Duration(seconds: 2));
  });

  test(
    'TLS requires trust and a matching name; HTTPS records actual stages',
    () async {
      final contexts = await certificates();
      final port = await serve(
        (peer) => reply(peer, 'HTTP/1.1 200 OK\r\n\r\n'),
        context: contexts.server,
      );
      final trusted = TransportProbe(context: contexts.client);
      final target = endpoint(Protocol.https, port, host: 'localhost');
      final untrusted = await probe.run(target, CancelToken());
      expect(untrusted.outcome, Outcome.tlsError);
      expect(untrusted.failedStage, 'tls');
      expect(untrusted.stages.keys, ['dns', 'tcp']);
      final mismatch = await trusted.run(
        endpoint(Protocol.https, port),
        CancelToken(),
      );
      expect(mismatch.outcome, Outcome.tlsError);
      final tls = await trusted.run(
        endpoint(Protocol.tls, port, host: 'localhost'),
        CancelToken(),
      );
      expect(tls.ok, isTrue, reason: tls.detail);
      expect(tls.ms, tls.stages['tls']);
      final https = await trusted.run(target, CancelToken());
      expect(https.ok, isTrue, reason: https.detail);
      expect(https.statusCode, 200);
      expect(https.failedStage, isNull);
      expect(https.stages.keys, [
        'dns',
        'tcp',
        'tls',
        'send',
        'ttfb',
        'download',
        'total',
      ]);
      final measured = https.stages.entries
          .where((e) => e.key != 'total')
          .fold<double>(0, (sum, e) => sum + e.value);
      expect(https.ms! + 0.001, greaterThanOrEqualTo(measured));
    },
  );
}
