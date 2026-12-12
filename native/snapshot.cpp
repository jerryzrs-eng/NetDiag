#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <winhttp.h>

#include <algorithm>
#include <cstdint>
#include <limits>
#include <memory>
#include <vector>

#include "internal.h"

namespace netdiag {
namespace {
std::string Utf8(const wchar_t* value) {
  if (!value) return {};
  const int length = WideCharToMultiByte(CP_UTF8, 0, value, -1, nullptr, 0,
                                         nullptr, nullptr);
  if (length <= 1) return {};
  std::string result(length, '\0');
  WideCharToMultiByte(CP_UTF8, 0, value, -1, result.data(), length, nullptr,
                      nullptr);
  result.pop_back();
  return result;
}

std::string Quote(const std::string& value) {
  constexpr char hex[] = "0123456789abcdef";
  std::string out = "\"";
  for (unsigned char c : value) {
    if (c < 0x20) {
      out += "\\u00";
      out += hex[c >> 4];
      out += hex[c & 15];
    } else {
      if (c == '\\' || c == '"') out += '\\';
      out += static_cast<char>(c);
    }
  }
  return out + '"';
}

std::string Nullable(const std::string& value) {
  return value.empty() ? "null" : Quote(value);
}

// Never retain endpoint URLs, proxy bypass lists or credentials.
std::string SystemProxy() {
  WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config{};
  if (!WinHttpGetIEProxyConfigForCurrentUser(&config)) return "unknown";
  const bool manual = config.lpszProxy && *config.lpszProxy;
  const bool pac = config.lpszAutoConfigUrl && *config.lpszAutoConfigUrl;
  if (config.lpszProxy) GlobalFree(config.lpszProxy);
  if (config.lpszProxyBypass) GlobalFree(config.lpszProxyBypass);
  if (config.lpszAutoConfigUrl) GlobalFree(config.lpszAutoConfigUrl);
  std::string out;
  if (manual) out = "manual+";
  if (pac) out += "pac+";
  if (config.fAutoDetect) out += "auto+";
  if (out.empty()) return "none";
  out.pop_back();
  return out;
}

std::string Address(const SOCKADDR* addr, ULONG scope) {
  if (!addr) return {};
  char buffer[INET6_ADDRSTRLEN]{};
  if (addr->sa_family == AF_INET) {
    const auto& ip = reinterpret_cast<const sockaddr_in*>(addr)->sin_addr;
    if (ip.s_addr != INADDR_ANY &&
        InetNtopA(AF_INET, &ip, buffer, sizeof(buffer))) {
      return buffer;
    }
  } else if (addr->sa_family == AF_INET6) {
    const auto& v6 = *reinterpret_cast<const sockaddr_in6*>(addr);
    const auto& ip = v6.sin6_addr;
    if (!IN6_IS_ADDR_UNSPECIFIED(&ip) &&
        InetNtopA(AF_INET6, &ip, buffer, sizeof(buffer))) {
      if (IN6_IS_ADDR_LINKLOCAL(&ip)) {
        const ULONG zone = v6.sin6_scope_id ? v6.sin6_scope_id : scope;
        if (zone) return std::string(buffer) + "%" + std::to_string(zone);
      }
      return buffer;
    }
  }
  return {};
}

template <class Node>
std::string Addresses(const Node* node, ULONG scope) {
  std::string list = "[";
  for (; node; node = node->Next) {
    const auto address = Address(node->Address.lpSockaddr, scope);
    if (address.empty()) continue;
    if (list.size() > 1) list += ',';
    list += Quote(address);
  }
  return list + ']';
}

struct DefaultRoute {
  int family = AF_UNSPEC;
  uint64_t cost = std::numeric_limits<uint64_t>::max();
  ULONG index = 0;
  std::string gateway;
  std::string dns = "[]";

  bool Prefer(int candidate_family, uint64_t candidate_cost) const {
    if (family == AF_UNSPEC) return true;
    // IPv4 is the primary monitoring family. Comparing IPv4/IPv6 costs as
    // if they belonged to a single route table would be misleading.
    if (family != candidate_family) return candidate_family == AF_INET;
    return candidate_cost < cost;
  }
};

DefaultRoute ChooseDefault(const IP_ADAPTER_ADDRESSES& nic,
                           const MIB_IPFORWARD_TABLE2* routes) {
  DefaultRoute best;
  if (!routes || nic.OperStatus != IfOperStatusUp) return best;
  for (ULONG i = 0; i < routes->NumEntries; ++i) {
    const auto& row = routes->Table[i];
    const auto family = row.DestinationPrefix.Prefix.si_family;
    if (row.InterfaceLuid.Value != nic.Luid.Value ||
        row.DestinationPrefix.PrefixLength != 0 || !row.ValidLifetime ||
        (family != AF_INET && family != AF_INET6)) {
      continue;
    }
    const uint64_t interface_cost =
        family == AF_INET ? nic.Ipv4Metric : nic.Ipv6Metric;
    const auto cost = interface_cost + row.Metric;
    if (!best.Prefer(family, cost)) continue;
    best.family = family;
    best.cost = cost;
    best.index = nic.IfIndex ? nic.IfIndex : nic.Ipv6IfIndex;
    // An on-link default (for example a tunnel) has no pingable next hop.
    // Preserve it as null instead of reporting a higher-cost gateway.
    best.gateway = Address(reinterpret_cast<const SOCKADDR*>(&row.NextHop),
                           nic.Ipv6IfIndex);
  }
  return best;
}

std::string Counters(const IP_ADAPTER_ADDRESSES& nic) {
  MIB_IF_ROW2 row{};
  row.InterfaceLuid = nic.Luid;
  if (GetIfEntry2(&row) != NO_ERROR) return "\"rx\":null,\"tx\":null";
  return "\"rx\":" + std::to_string(row.InOctets) +
         ",\"tx\":" + std::to_string(row.OutOctets);
}
}  // namespace

std::string Snapshot() {
  // Adapter and address lists can change between the size query and the read.
  ULONG size = 15 * 1024;
  ULONG code = ERROR_BUFFER_OVERFLOW;
  std::vector<unsigned char> buffer;
  IP_ADAPTER_ADDRESSES* first = nullptr;
  for (int n = 0; n < 3 && code == ERROR_BUFFER_OVERFLOW; ++n) {
    buffer.resize(size);
    first = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
    code = GetAdaptersAddresses(AF_UNSPEC, GAA_FLAG_SKIP_ANYCAST |
                                               GAA_FLAG_SKIP_MULTICAST,
                                nullptr, first, &size);
  }
  if (code != NO_ERROR) first = nullptr;

  MIB_IPFORWARD_TABLE2* raw = nullptr;
  const auto route_code = GetIpForwardTable2(AF_UNSPEC, &raw);
  std::unique_ptr<MIB_IPFORWARD_TABLE2, decltype(&FreeMibTable)> routes(
      route_code == NO_ERROR ? raw : nullptr, FreeMibTable);
  DefaultRoute selected;
  std::string out = "{\"interfaces\":[";
  bool comma = false;
  for (auto* nic = first; nic; nic = nic->Next) {
    if (nic->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
    if (comma) out += ',';
    comma = true;
    auto route = ChooseDefault(*nic, routes.get());
    route.dns = Addresses(nic->FirstDnsServerAddress, nic->Ipv6IfIndex);
    if (route.family != AF_UNSPEC && selected.Prefer(route.family, route.cost)) {
      selected = route;
    }
    out += "{\"name\":" + Quote(Utf8(nic->FriendlyName));
    out += ",\"index\":" +
           std::to_string(nic->IfIndex ? nic->IfIndex : nic->Ipv6IfIndex);
    out += nic->OperStatus == IfOperStatusUp ? ",\"up\":true" : ",\"up\":false";
    out += ",\"addresses\":" + Addresses(nic->FirstUnicastAddress, nic->Ipv6IfIndex);
    out += ",\"dns\":" + route.dns;
    out += ",\"gateway\":" + Nullable(route.gateway) + "," + Counters(*nic) + '}';
  }
  out += "],\"gateway\":" + Nullable(selected.gateway);
  out += ",\"dns\":" + selected.dns;
  out += ",\"defaultIndex\":" +
         (selected.index ? std::to_string(selected.index) : "null");
  out += ",\"gatewayFamily\":";
  out += selected.family == AF_INET    ? "\"ipv4\""
         : selected.family == AF_INET6 ? "\"ipv6\""
                                       : "null";
  out += ",\"adapterCode\":" + std::to_string(code);
  out += ",\"routeCode\":" + std::to_string(route_code);
  out += ",\"proxy\":" + Quote(SystemProxy()) + '}';
  return out;
}
}  // namespace netdiag
