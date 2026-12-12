import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../core/models.dart';

// Only plain data crosses isolates. Win32 calls may block up to the ICMP deadline.
Map<String, dynamic> _invoke(String? address, int timeout) {
  const override = String.fromEnvironment('NETDIAG_NATIVE_DIR');
  final directory = override.isEmpty
      ? File(Platform.resolvedExecutable).parent.path
      : override;
  final dll = DynamicLibrary.open('$directory\\netdiag_native.dll');
  try {
    final free = dll
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('nd_free');
    Pointer<Utf8> result;
    if (address == null) {
      result = dll
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'nd_snapshot',
          )();
    } else {
      final input = address.toNativeUtf8();
      try {
        result = dll
            .lookupFunction<
              Pointer<Utf8> Function(Pointer<Utf8>, Int32),
              Pointer<Utf8> Function(Pointer<Utf8>, int)
            >('nd_ping')(input, timeout);
      } finally {
        malloc.free(input);
      }
    }
    if (result == nullptr) throw StateError('Native call failed');
    try {
      return jsonDecode(result.toDartString()) as Map<String, dynamic>;
    } finally {
      free(result);
    }
  } finally {
    dll.close();
  }
}

class WindowsNetwork implements NetworkPlatform {
  const WindowsNetwork();
  @override
  Future<Map<String, dynamic>> snapshot() async {
    if (!Platform.isWindows) return {};
    try {
      return await Isolate.run(() => _invoke(null, 0))
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      return {};
    }
  }

  @override
  Future<Sample> ping(Target target, CancelToken token) async {
    final at = DateTime.now().toUtc();
    var family = target.family;
    Sample end(Outcome outcome, [double? ms, String? ip, int? payload]) =>
        Sample(
          target: target,
          at: at,
          outcome: outcome,
          ms: ms,
          payloadBytes: payload,
          failedStage: outcome == Outcome.ok
              ? null
              : (outcome == Outcome.dnsError ? 'dns' : 'icmp'),
          family: family,
          addresses: ip == null ? [] : [ip],
        );
    if (!Platform.isWindows || target.host == '@gateway') {
      return end(Outcome.unsupported);
    }
    final timer = Stopwatch()..start();
    try {
      token.check();
      final ip =
          InternetAddress.tryParse(target.host) ??
          (await InternetAddress.lookup(
            target.host,
            type: switch (family) {
              Family.auto => InternetAddressType.any,
              Family.ipv4 => InternetAddressType.IPv4,
              Family.ipv6 => InternetAddressType.IPv6,
            },
          ).timeout(Duration(milliseconds: target.timeoutMs))).first;
      final actual = ip.type == InternetAddressType.IPv4
          ? Family.ipv4
          : Family.ipv6;
      if (family != Family.auto && actual != family) {
        return end(Outcome.unsupported);
      }
      family = actual;
      final left = target.timeoutMs - timer.elapsedMilliseconds;
      if (left <= 0) return end(Outcome.timeout);
      token.check();
      final raw = await Isolate.run(() => _invoke(ip.address, left));
      token.check();
      return end(
        Outcome.values.byName(raw['status']),
        (raw['ms'] as num?)?.toDouble(),
        ip.address,
        raw['payloadBytes'],
      );
    } on TimeoutException {
      // Name lookup timed out before an ICMP echo was sent.
      return end(Outcome.dnsError);
    } on SocketException {
      return end(Outcome.dnsError);
    } on CancelledException {
      rethrow;
    } on ArgumentError {
      return end(Outcome.unsupported);
    } catch (_) {
      return end(Outcome.error);
    }
  }
}

class LiveProbe implements Probe {
  const LiveProbe(this.platform, this.transport);
  final NetworkPlatform platform;
  final Probe transport;
  @override
  Future<Sample> run(Target target, CancelToken token) =>
      target.protocol == Protocol.icmp
      ? platform.ping(target, token)
      : transport.run(target, token);
}
