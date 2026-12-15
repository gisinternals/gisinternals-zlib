cmake_minimum_required(VERSION 3.21)
project(zlib_dll_probe LANGUAGES C)

if(NOT CMAKE_C_COMPILER_ID STREQUAL "MSVC")
    message(FATAL_ERROR "The zlib DLL probe requires MSVC.")
endif()

if(NOT EXISTS "${ZLIB_INCLUDE_DIR}/zlib.h" OR NOT EXISTS "${ZLIB_INCLUDE_DIR}/zconf.h")
    message(FATAL_ERROR "Set ZLIB_INCLUDE_DIR to the staged zlib include directory.")
endif()

add_executable(zlib-dll-probe zlib-dll-probe.c)
set_property(TARGET zlib-dll-probe PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded")
target_include_directories(zlib-dll-probe PRIVATE "${ZLIB_INCLUDE_DIR}")
target_compile_definitions(zlib-dll-probe PRIVATE WIN32_LEAN_AND_MEAN)
target_compile_options(zlib-dll-probe PRIVATE /W4)
