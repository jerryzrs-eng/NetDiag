#pragma once

// C ABI. Strings are NUL-terminated UTF-8 JSON owned by the DLL.
// Call nd_free once per non-null return. No persistent worker threads.
extern "C" {
__declspec(dllexport) void* nd_snapshot() noexcept;
__declspec(dllexport) void* nd_ping(const char* numeric_ip, int timeout_ms) noexcept;
__declspec(dllexport) void nd_free(void* data) noexcept;
}
