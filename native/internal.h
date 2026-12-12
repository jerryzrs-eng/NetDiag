#pragma once

#include <string>

namespace netdiag {
std::string Snapshot();
std::string Ping(const char* numeric_ip, int timeout_ms);
}  // namespace netdiag
