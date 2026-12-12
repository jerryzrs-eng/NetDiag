import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:netdiag/core/models.dart';
import 'package:netdiag/probes/dns_wire.dart';

typedef SystemLookup = Future<List<InternetAddress>> Function(
  String host, {
  required InternetAddressType type,
});

/// Direct sockets via the OS routing table. A transparent proxy or tunnel
/// cannot be ruled out, so Sample.path deliberately remains "unknown".
class TransportProbe implements Probe {
  const TransportProbe({this.context, this.lookup = InternetAddress.lookup});

  /// Tests can supply an isolated trust store for their local TLS server.
  final SecurityContext? context;
  final SystemLookup lookup;

  @override
  Future<Sample> run(Target target, CancelToken token) =>
      _Attempt(target, context, lookup).start(token);
}

// Keep the machine-readable stage separate from localized status text.
enum _Phase {
  configuration('配置', null),
  systemDns('系统 DNS', 'dns'),
  udpDns('UDP DNS', 'dns'),
  tcpDns('TCP DNS', 'dns'),
  tcp('TCP', 'tcp'),
  tls('TLS', 'tls'),
  send('HTTP 发送', 'send'),
  ttfb('HTTP 首字节', 'ttfb'),
  download('HTTP 响应头', 'download'),
  http('HTTP', 'http');

  const _Phase(this.label, this.stage);
  final String label;
  final String? stage;
}

class _Attempt {
  _Attempt(this.target, this.context, this.lookup) : family = target.family;

  final Target target;
  final SecurityContext? context;
  final SystemLookup lookup;
  final _result = Completer<Sample>();
  final _at = DateTime.now().toUtc();
  final _clock = Stopwatch()..start();
  int? _payload;
  final _stages = <String, double>{};
  List<String> addresses = const [];
  Family family;
  _Phase _phase = _Phase.configuration;
  String get phase => _phase.label;
  void Function()? _abort;

  double get now => _clock.elapsedMicroseconds / 1000;

  Future<Sample> start(CancelToken token) async {
    final timer = Timer(Duration(milliseconds: target.timeoutMs), () {
      _finish(Outcome.timeout, '$phase 超时');
    });
    void cancel() => _finish(Outcome.cancelled, '已取消');
    final remove = token.onCancel(cancel);
    if (token.cancelled) cancel();
    if (!_result.isCompleted) unawaited(_measure());
    try {
      return await _result.future;
    } finally {
      timer.cancel();
      remove();
      _abort?.call();
    }
  }

  void _finish(Outcome outcome, String detail, {double? ms, int? code}) {
    if (_result.isCompleted) return;
    _result.complete(
      Sample(
        target: target,
        payloadBytes: _payload,
        at: _at,
        outcome: outcome,
        ms: outcome == Outcome.ok ? ms : null,
        stages: Map.unmodifiable(_stages),
        addresses: List.unmodifiable(addresses),
        family: family,
        statusCode: code,
        failedStage: outcome == Outcome.ok || outcome == Outcome.cancelled
            ? null
            : _phase.stage,
        detail: detail,
      ),
    );
  }

  Future<void> _measure() async {
    try {
      final protocol = target.protocol;
      if (protocol == Protocol.icmp) {
        return _finish(Outcome.unsupported, 'ICMP 需要平台适配器');
      }
      final host = target.host;
      final ip = InternetAddress.tryParse(host);
      final port = target.effectivePort;
      if (host.isEmpty ||
          host.length > 254 ||
          !RegExp(r'^[a-zA-Z0-9_.:-]+$').hasMatch(host) ||
          (ip == null && host.contains(':')) ||
          (target.protocol != Protocol.dns ||
                  target.dnsMode != DnsMode.system) &&
              (port <= 0 || port > 65535)) {
        throw const FormatException();
      }
      if (protocol == Protocol.dns) {
        if (ip != null) return _finish(Outcome.unsupported, 'DNS 查询需要域名');
        if (target.dnsMode != DnsMode.system) return await _wireDns(port);
      }
      final http = protocol == Protocol.http || protocol == Protocol.https;
      final request = http ? _headRequest(ip, port) : null;
      if (ip != null && family != Family.auto && _family(ip) != family) {
        return _finish(Outcome.unsupported, 'IP 地址与所选地址族不符');
      }
      final remote = ip ?? await _resolve();
      if (_result.isCompleted || remote == null) return;
      if (protocol == Protocol.dns) {
        return _finish(Outcome.ok, '系统解析 · 缓存未知', ms: _stages['dns']);
      }
      family = _family(remote);
      addresses = [remote.address];

      _phase = _Phase.tcp;
      var start = now;
      final connection = await _connect(remote, port);
      if (connection == null) return;
      _stages['tcp'] = now - start;
      if (protocol == Protocol.tcp) {
        return _finish(Outcome.ok, 'TCP 已连接', ms: _stages['tcp']);
      }
      RawSocket socket = connection;
      if (protocol == Protocol.tls || protocol == Protocol.https) {
        _phase = _Phase.tls;
        start = now;
        // Retain the raw socket so a stalled handshake can be stopped, too.
        final tls = await RawSecureSocket.secure(
          connection,
          host: host,
          context: context,
          supportedProtocols: http ? const ['http/1.1'] : null,
        );
        _stages['tls'] = now - start;
        if (_result.isCompleted) {
          unawaited(tls.close());
          return;
        }
        _abort = () => unawaited(tls.close());
        if (protocol == Protocol.tls) {
          return _finish(Outcome.ok, 'TLS 握手完成', ms: _stages['tls']);
        }
        socket = tls;
      }
      await _http(socket, request!);
    } on HandshakeException {
      _finish(Outcome.tlsError, 'TLS 握手或证书校验失败');
    } on TlsException {
      _finish(Outcome.tlsError, 'TLS 通信失败');
    } on TimeoutException {
      _finish(Outcome.timeout, '$phase 超时');
    } on CancelledException {
      _finish(Outcome.cancelled, '已取消');
    } on SocketException catch (error) {
      final outcome = _socketFailure(error.osError?.errorCode);
      // Never copy OS error text, host names or arbitrary server data.
      if (outcome == Outcome.timeout) {
        _finish(Outcome.timeout, '$phase 超时');
      } else {
        _finish(
          _phase == _Phase.systemDns ? Outcome.dnsError : outcome,
          '$phase 失败',
        );
      }
    } on FormatException {
      _finish(Outcome.error, '$phase 格式无效');
    } on UnsupportedError {
      _finish(Outcome.unsupported, '$phase 不受支持');
    } catch (_) {
      _finish(Outcome.error, '$phase 异常');
    }
  }

  // Winsock and Win32 completion ports can report the same failure
  // using different numbers. POSIX errno values also vary by platform.
  Outcome _socketFailure(int? code) {
    if (Platform.isWindows) {
      return switch (code) {
        1225 || 10061 => Outcome.refused,
        121 || 1460 || 10060 => Outcome.timeout,
        1222 ||
        1231 ||
        1232 ||
        1233 ||
        1234 ||
        10051 ||
        10065 => Outcome.unreachable,
        _ => Outcome.error,
      };
    }
    if (Platform.isMacOS || Platform.isIOS) {
      return switch (code) {
        61 => Outcome.refused,
        60 => Outcome.timeout,
        51 || 65 => Outcome.unreachable,
        _ => Outcome.error,
      };
    }
    return switch (code) {
      111 => Outcome.refused,
      110 => Outcome.timeout,
      101 || 113 => Outcome.unreachable,
      _ => Outcome.error,
    };
  }

  // dart:io lookup has no cancellation handle. Limit outstanding OS calls
  // even when callers time out or stop monitoring before the OS responds.
  static int _pendingLookups = 0;

  Future<InternetAddress?> _resolve() async {
    _phase = _Phase.systemDns;
    if (_pendingLookups >= 16) {
      _finish(Outcome.error, '系统解析队列已满');
      return null;
    }
    final type = switch (family) {
      Family.auto => InternetAddressType.any,
      Family.ipv4 => InternetAddressType.IPv4,
      Family.ipv6 => InternetAddressType.IPv6,
    };
    _pendingLookups++;
    try {
      final start = now;
      final ips = await lookup(target.host, type: type);
      if (_result.isCompleted) return null;
      _stages['dns'] = now - start;
      if (ips.isEmpty) {
        _finish(Outcome.dnsError, '系统解析未返回地址');
        return null;
      }
      addresses = ips.map((ip) => ip.address).toSet().toList();
      if (ips.every((ip) => ip.type == ips.first.type)) {
        family = _family(ips.first);
      }
      return ips.first;
    } finally {
      _pendingLookups--;
    }
  }

  Family _family(InternetAddress ip) =>
      ip.type == InternetAddressType.IPv6 ? Family.ipv6 : Family.ipv4;

  Future<RawSocket?> _connect(InternetAddress remote, int port) async {
    final task = await RawSocket.startConnect(remote, port);
    _abort = task.cancel;
    if (_result.isCompleted) task.cancel();
    final socket = await task.socket;
    _abort = () => unawaited(socket.close());
    if (_result.isCompleted) {
      unawaited(socket.close());
      return null;
    }
    return socket;
  }

  Future<void> _wireDns(int port) async {
    final udp = target.dnsMode == DnsMode.udp;
    _phase = udp ? _Phase.udpDns : _Phase.tcpDns;
    final resolver = InternetAddress.tryParse(target.dnsServer ?? '');
    if (resolver == null ||
        resolver.isMulticast ||
        resolver == InternetAddress.anyIPv4 ||
        resolver == InternetAddress.anyIPv6) {
      throw const FormatException();
    }
    if (family == Family.auto) family = Family.ipv4;
    final query = DnsQuery(target.host, family);
    final packet = query.encode();
    final start = now;
    final Uint8List response;
    if (udp) {
      final local = resolver.type == InternetAddressType.IPv6
          ? InternetAddress.anyIPv6
          : InternetAddress.anyIPv4;
      final socket = await RawDatagramSocket.bind(
        local,
        0,
        reuseAddress: false,
      );
      if (_result.isCompleted) {
        socket.close();
        return;
      }
      _abort = socket.close;
      socket.writeEventsEnabled = false;
      if (socket.send(packet, resolver, port) != packet.length) {
        throw const SocketException('send');
      }
      _payload = packet.length;
      response = await _datagram(socket, resolver, port, query);
      _payload = packet.length + response.length;
    } else {
      final socket = await _connect(resolver, port);
      if (socket == null) return;
      final bytes = Uint8List.fromList([
        packet.length >> 8,
        packet.length & 255,
        ...packet,
      ]);
      final buffer = <int>[];
      response = await _exchange<Uint8List>(socket, bytes, (chunk) {
        buffer.addAll(chunk);
        if (buffer.length < 2) return null;
        final end = 2 + ((buffer[0] << 8) | buffer[1]);
        return buffer.length < end
            ? null
            : Uint8List.fromList(buffer.sublist(2, end));
      });
    }
    final elapsed = now - start;
    final reply = query.decode(response);
    _stages['dns'] = elapsed;
    addresses = reply.addresses;
    _finish(reply.outcome, '$phase · ${reply.detail} · 缓存未知', ms: elapsed);
  }

  Future<Uint8List> _datagram(
    RawDatagramSocket socket,
    InternetAddress resolver,
    int port,
    DnsQuery query,
  ) async {
    await for (final event in socket) {
      if (event == RawSocketEvent.read) {
        final packet = socket.receive();
        if (packet != null &&
            packet.port == port &&
            packet.address == resolver &&
            query.matchesId(packet.data)) {
          return packet.data;
        }
      }
    }
    throw const SocketException('closed');
  }

  Uint8List _headRequest(InternetAddress? ip, int port) {
    final path = target.path;
    if (!path.startsWith('/') ||
        path.startsWith('//') ||
        path.length > 2048 ||
        RegExp(r'[^!-~]|[?#\\]').hasMatch(path)) {
      throw const FormatException();
    }
    final host = ip?.type == InternetAddressType.IPv6
        ? '[${target.host}]'
        : target.host;
    final defaultPort = target.protocol == Protocol.http ? 80 : 443;
    final authority = port == defaultPort ? host : '$host:$port';
    return ascii.encode(
      'HEAD $path HTTP/1.1\r\nHost: $authority\r\n'
      'User-Agent: NetDiag/0.1\r\nConnection: close\r\n\r\n',
    );
  }

  Future<void> _http(RawSocket socket, Uint8List request) async {
    _phase = _Phase.send;
    final parser = _HeadParser();
    final start = now;
    late double sent;
    late double total;
    double? first;
    final status = await _exchange<int>(
      socket,
      request,
      (chunk) {
        if (first == null) {
          first = now;
          _stages['ttfb'] = first! - sent;
          _phase = _Phase.download;
        }
        final status = parser.add(chunk);
        if (status != null) total = now;
        return status;
      },
      onSent: () {
        sent = now;
        _stages['send'] = sent - start;
        _phase = _Phase.ttfb;
      },
    );
    _stages['download'] = total - first!;
    _stages['total'] = total;
    _phase = _Phase.http;
    final (outcome, note) = switch (status) {
      >= 200 && < 300 => (Outcome.ok, '可达'),
      >= 300 && < 400 => (Outcome.ok, '未跟随重定向'),
      401 || 403 || 407 => (Outcome.denied, '可达，访问受限'),
      405 || 501 => (Outcome.httpError, '可达，可能不支持 HEAD'),
      _ => (Outcome.httpError, '可达，应用响应异常'),
    };
    _finish(outcome, 'HTTP $status · $note', ms: total, code: status);
  }

  /// One bounded request/response per connection. Raw sockets keep the
  /// underlying transport cancellable while TLS is negotiating.
  Future<T> _exchange<T extends Object>(
    RawSocket socket,
    Uint8List bytes,
    T? Function(Uint8List) receive, {
    void Function()? onSent,
  }) async {
    var offset = 0;
    socket.writeEventsEnabled = true;
    await for (final event in socket) {
      if (event == RawSocketEvent.write && offset < bytes.length) {
        offset += socket.write(bytes, offset);
        _payload = offset;
        if (offset == bytes.length) {
          onSent?.call();
        } else {
          socket.writeEventsEnabled = true;
        }
      } else if (event == RawSocketEvent.read) {
        if (offset != bytes.length) throw const FormatException();
        final chunk = socket.read(16384);
        if (chunk == null || chunk.isEmpty) continue;
        _payload = (_payload ?? 0) + chunk.length;
        final result = receive(chunk);
        if (result != null) return result;
      } else if (event == RawSocketEvent.readClosed ||
          event == RawSocketEvent.closed) {
        break;
      }
    }
    throw const SocketException('closed');
  }
}

/// Retain only the current status line. Ignore cookies, redirects and body.
class _HeadParser {
  static final _status = RegExp(r'^HTTP/1\.[01] ([1-5][0-9]{2})(?: |\r)');
  final _line = <int>[];
  int _length = 0;
  int _tail = 0;
  int? _code;

  int? add(Uint8List bytes) {
    for (final byte in bytes) {
      if (++_length > 16384) throw const FormatException();
      _tail = ((_tail << 8) | byte) & 0xffffffff;
      if (_code == null) {
        _line.add(byte);
        if (byte == 10) {
          final match = _status.firstMatch(latin1.decode(_line));
          if (match == null) throw const FormatException();
          _code = int.parse(match.group(1)!);
          _line.clear();
        }
      }
      if (_tail == 0x0d0a0d0a) {
        final code = _code;
        if (code == null || code == 101) throw const FormatException();
        if (code >= 200) return code;
        _code = null; // Interim 1xx; await the final response.
        _tail = 0;
      }
    }
    return null;
  }
}
