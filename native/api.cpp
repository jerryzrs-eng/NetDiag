#include "netdiag.h"

#include <cstdlib>
#include <cstring>

#include "internal.h"

namespace {
void* CopyResult(const std::string& json) noexcept {
  auto* result = std::malloc(json.size() + 1);
  if (result) {
    std::memcpy(result, json.c_str(), json.size() + 1);
  }
  return result;
}
}  // namespace

void* nd_snapshot() noexcept {
  try {
    return CopyResult(netdiag::Snapshot());
  } catch (...) {
    return nullptr;
  }
}

void* nd_ping(const char* numeric_ip, int timeout_ms) noexcept {
  try {
    return CopyResult(netdiag::Ping(numeric_ip, timeout_ms));
  } catch (...) {
    return nullptr;
  }
}

void nd_free(void* data) noexcept {
  std::free(data);
}
