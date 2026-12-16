cmake_minimum_required(VERSION 3.21)
project(zlib_sdk_consumer LANGUAGES C)

file(REAL_PATH "${SDK_ROOT}" prefix)
find_package(ZLIB CONFIG REQUIRED COMPONENTS shared
             PATHS "${prefix}/lib/cmake/zlib" NO_DEFAULT_PATH)

# An imported target can still point back to the original build or another SDK.
function(check_sdk_path actual relative)
    file(REAL_PATH "${actual}" resolved)
    if(NOT EXISTS "${resolved}" OR NOT resolved STREQUAL "${prefix}/${relative}")
        message(FATAL_ERROR "Expected ${relative} in the relocated SDK. Found ${actual}")
    endif()
endfunction()

get_target_property(dll ZLIB::ZLIB IMPORTED_LOCATION_RELEASE)
get_target_property(implib ZLIB::ZLIB IMPORTED_IMPLIB_RELEASE)
get_target_property(headers ZLIB::ZLIB INTERFACE_INCLUDE_DIRECTORIES)
check_sdk_path("${ZLIB_CONFIG}" "lib/cmake/zlib/ZLIBConfig.cmake")
check_sdk_path("${dll}" "bin/libz.dll")
check_sdk_path("${implib}" "lib/libz.lib")
check_sdk_path("${headers}" "include")
check_sdk_path("${headers}/zlib.h" "include/zlib.h")
check_sdk_path("${headers}/zconf.h" "include/zconf.h")

add_executable(zlib-sdk-consumer consumer.c)
set_property(TARGET zlib-sdk-consumer PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreadedDLL")
target_compile_definitions(zlib-sdk-consumer PRIVATE WIN32_LEAN_AND_MEAN ZLIB_DLL)
target_link_libraries(zlib-sdk-consumer PRIVATE ZLIB::ZLIB)
