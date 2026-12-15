# Included at the end of zlib's project() call after compiler identification.
cmake_policy(GET CMP0091 zlib_msvc_runtime_policy)
if(NOT CMAKE_C_COMPILER_ID STREQUAL "MSVC"
   OR NOT zlib_msvc_runtime_policy STREQUAL "NEW"
   OR NOT CMAKE_MSVC_RUNTIME_LIBRARY STREQUAL "MultiThreadedDLL")
    message(FATAL_ERROR "The zlib build requires MSVC and the Release /MD runtime.")
endif()

file(WRITE "${CMAKE_BINARY_DIR}/zlib-toolchain.txt"
    "compiler=${CMAKE_C_COMPILER}\n"
    "compilerVersion=${CMAKE_C_COMPILER_VERSION}\n"
    "linker=${CMAKE_LINKER}\n"
    "platform=${CMAKE_VS_PLATFORM_NAME}\n"
    "platformToolset=${CMAKE_VS_PLATFORM_TOOLSET}\n"
    "windowsSdk=${CMAKE_VS_WINDOWS_TARGET_PLATFORM_VERSION}\n"
    "cmakeVersion=${CMAKE_VERSION}\n"
)
