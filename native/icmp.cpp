#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <icmpapi.h>

#include <charconv>
#include <cstring>

#include "internal.h"

namespace netdiag {
namespace {
std::string Failure(DWORD code) {
  const char* status = "error";
  if (code == IP_REQ_TIMED_OUT || code == ERROR_TIMEOUT ||
      code == WAIT_TIMEOUT || code == WSAETIMEDOUT) {
    status = "timeout";
  } else if (code == IP_DEST_NET_UNREACHABLE ||
             code == IP_DEST_HOST_UNREACHABLE ||
             code == IP_DEST_PROT_UNREACHABLE ||
             code == IP_DEST_PORT_UNREACHABLE || code == IP_BAD_ROUTE ||
             code == ERROR_NETWORK_UNREACHABLE ||
             code == ERROR_HOST_UNREACHABLE || code == WSAENETUNREACH ||
             code == WSAEHOSTUNREACH) {
    status = "unreachable";
  } else if (code == ERROR_ACCESS_DENIED || code == ERROR_NOT_SUPPORTED ||
             code == WSAEAFNOSUPPORT || code == WSAEACCES) {
    status = "unsupported";
  }
  return std::string("{\"status\":\"") + status + "\",\"code\":" +
         std::to_string(code) + "}";
}

bool ParseV6(std::string literal, sockaddr_in6& address) {
  address.sin6_family = AF_INET6;
  const auto pos = literal.find('%');
  if (pos != std::string::npos) {
    const auto* end = literal.data() + literal.size();
    unsigned long scope = 0;
    const auto parsed = std::from_chars(literal.data() + pos + 1, end, scope);
    if (parsed.ec != std::errc{} || parsed.ptr != end) {
      return false;
    }
    address.sin6_scope_id = scope;
    literal.resize(pos);
  }
  return InetPtonA(AF_INET6, literal.c_str(), &address.sin6_addr) == 1 &&
         !IN6_IS_ADDR_MULTICAST(&address.sin6_addr) &&
         !IN6_IS_ADDR_UNSPECIFIED(&address.sin6_addr);
}
}  // namespace

std::string Ping(const char* numeric_ip, int timeout_ms) {
  if (!numeric_ip || timeout_ms < 1 || timeout_ms > 60000 ||
      strnlen(numeric_ip, 64) == 64) {
    return Failure(ERROR_INVALID_PARAMETER);
  }
  IN_ADDR v4{};
  sockaddr_in6 v6{};
  const bool ipv4 = InetPtonA(AF_INET, numeric_ip, &v4) == 1;
  if (ipv4 ? (v4.s_addr == INADDR_ANY || v4.s_addr == INADDR_BROADCAST ||
              IN_MULTICAST(ntohl(v4.s_addr)))
           : !ParseV6(numeric_ip, v6)) {
    return Failure(ERROR_INVALID_PARAMETER);
  }

  HANDLE handle = ipv4 ? IcmpCreateFile() : Icmp6CreateFile();
  if (handle == INVALID_HANDLE_VALUE) {
    return Failure(GetLastError());
  }
  // Reserve space for both reply header variants, the small echo body,
  // ICMP error details and the Win32 IO_STATUS_BLOCK.
  alignas(16) unsigned char reply[512]{};
  char body[] = "NetDiag";
  DWORD count;
  if (ipv4) {
    count = IcmpSendEcho(handle, v4.s_addr, body, sizeof(body), nullptr,
                         reply, sizeof(reply), timeout_ms);
  } else {
    sockaddr_in6 source{};
    source.sin6_family = AF_INET6;  // Let the system choose the source.
    count = Icmp6SendEcho2(handle, nullptr, nullptr, nullptr, &source, &v6,
                           body, sizeof(body), nullptr, reply, sizeof(reply),
                           timeout_ms);
  }
  const auto error = count ? ERROR_SUCCESS : GetLastError();
  IcmpCloseHandle(handle);
  if (!count) {
    return Failure(error);
  }

  DWORD status;
  DWORD rtt;
  DWORD received = 0;
  if (ipv4) {
    ICMP_ECHO_REPLY echo;
    std::memcpy(&echo, reply, sizeof(echo));
    status = echo.Status;
    rtt = echo.RoundTripTime;
    received = echo.DataSize;
  } else {
    ICMPV6_ECHO_REPLY echo;
    std::memcpy(&echo, reply, sizeof(echo));
    status = echo.Status;
    rtt = echo.RoundTripTime;
  }
  // Win32 RTT is integral milliseconds. A successful sub-ms RTT can be 0.
  if (status != IP_SUCCESS) {
    return Failure(status);
  }
  const std::string payload = ipv4 ? ",\"payloadBytes\":" +
      std::to_string(sizeof(body) + received) : "";
  return "{\"status\":\"ok\",\"ms\":" + std::to_string(rtt) + payload + "}";
}
}  // namespace netdiag
