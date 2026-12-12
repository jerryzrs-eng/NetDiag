import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:netdiag/core/models.dart';

typedef DnsReply = ({Outcome outcome, List<String> addresses, String detail});

/// One standard IN question. The client never forwards received records to
/// the OS resolver, even when a packet parses successfully.
class DnsQuery {
  DnsQuery(String host, Family family)
    : name = host.toLowerCase().replaceFirst(RegExp(r'\.$'), ''),
      type = family == Family.ipv6 ? 28 : 1;

  static final _random = Random.secure();
  final int id = _random.nextInt(65536);
  final String name;
  final int type;

  Uint8List encode() {
    final packet = BytesBuilder()
      ..add([id >> 8, id & 255, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    if (name.length > 253) throw const FormatException();
    for (final label in name.split('.')) {
      if (!RegExp(r'^[a-z0-9_-]{1,63}$').hasMatch(label)) {
        throw const FormatException();
      }
      packet
        ..addByte(label.length)
        ..add(ascii.encode(label));
    }
    packet.add([0, 0, type, 0, 1]);
    return packet.takeBytes();
  }

  bool matchesId(Uint8List response) =>
      response.length >= 2 && (response[0] << 8 | response[1]) == id;

  DnsReply decode(Uint8List response) {
    final packet = _Reader(response);
    if (packet.u16() != id) throw const FormatException();
    final flags = packet.u16();
    // Must be a response, with QUERY opcode and one matching question.
    if (flags & 0xf800 != 0x8000 || packet.u16() != 1) {
      throw const FormatException();
    }
    final count = packet.u16();
    packet.skip(4);
    if (packet.name() != name || packet.u16() != type || packet.u16() != 1) {
      throw const FormatException();
    }

    DnsReply failure(Outcome outcome, String detail) =>
        (outcome: outcome, addresses: const [], detail: detail);
    if ((flags & 0x200) != 0) {
      return failure(Outcome.error, 'DNS 响应截断，请切换到 TCP');
    }
    switch (flags & 15) {
      case 0:
        break;
      case 2:
        return failure(Outcome.servfail, 'DNS SERVFAIL');
      case 3:
        return failure(Outcome.nxdomain, 'DNS NXDOMAIN');
      case 5:
        return failure(Outcome.refused, 'DNS REFUSED');
      default:
        return failure(Outcome.error, 'DNS RCODE ${flags & 15}');
    }
    // Follow only IN answers related to the original name, in any order.
    final aliases = <String, String>{};
    final values = <String, Set<String>>{};
    for (var i = 0; i < count; i++) {
      final owner = packet.name();
      final kind = packet.u16();
      final klass = packet.u16();
      packet.skip(4); // TTL is not evidence of a cache hit.
      final length = packet.u16();
      if (klass == 1 && kind == 5) {
        final end = packet.offset + length;
        aliases[owner] = packet.name();
        if (packet.offset != end) throw const FormatException();
      } else if (klass == 1 && kind == type) {
        if (length != (type == 1 ? 4 : 16)) throw const FormatException();
        final ip = InternetAddress.fromRawAddress(packet.take(length)).address;
        (values[owner] ??= <String>{}).add(ip);
      } else {
        packet.skip(length);
      }
    }
    var canonical = name;
    final visited = <String>{};
    while (aliases.containsKey(canonical)) {
      if (!visited.add(canonical)) throw const FormatException();
      canonical = aliases[canonical]!;
    }
    final ips = values[canonical];
    if (ips == null) return failure(Outcome.error, 'DNS NODATA');
    return (
      outcome: Outcome.ok,
      addresses: ips.toList(growable: false),
      detail: type == 1 ? 'A' : 'AAAA',
    );
  }
}

class _Reader {
  _Reader(this.bytes);

  final Uint8List bytes;
  int offset = 0;

  void skip(int count) {
    offset += count;
    if (offset > bytes.length) throw const FormatException();
  }

  Uint8List take(int count) {
    skip(count);
    return Uint8List.sublistView(bytes, offset - count, offset);
  }

  int u16() {
    skip(2);
    return bytes[offset - 2] << 8 | bytes[offset - 1];
  }

  String name() {
    final labels = <String>[];
    int? resume;
    var size = 1;
    var hops = 0;
    while (true) {
      final start = offset;
      final len = take(1).first;
      if (len == 0) break;
      if ((len & 0xc0) == 0xc0) {
        final ptr = (len & 63) << 8 | take(1).first;
        if (ptr < 12 || ptr >= start || ++hops > 32) {
          throw const FormatException();
        }
        resume ??= offset;
        offset = ptr;
      } else {
        size += len + 1;
        if (len > 63 || size > 255) throw const FormatException();
        final label = ascii.decode(take(len));
        if (label.contains('.')) throw const FormatException();
        labels.add(label.toLowerCase());
      }
    }
    if (resume != null) offset = resume;
    return labels.join('.');
  }
}
