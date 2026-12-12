cmake_minimum_required(VERSION 3.14)
project(netdiag_native LANGUAGES CXX)

add_library(netdiag_native SHARED api.cpp icmp.cpp snapshot.cpp)
target_compile_features(netdiag_native PRIVATE cxx_std_17)
target_compile_definitions(netdiag_native PRIVATE
  _WIN32_WINNT=0x0A00 WIN32_LEAN_AND_MEAN NOMINMAX UNICODE _UNICODE)
if(MSVC)
  target_compile_options(netdiag_native PRIVATE /W4 /utf-8 /EHsc)
endif()
target_link_libraries(netdiag_native PRIVATE iphlpapi ws2_32 winhttp)
