#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <zlib.h>

#if !defined(_MT) || !defined(_DLL) || defined(_DEBUG) || !defined(NDEBUG)
#error The SDK consumer requires Release /MD.
#endif

int wmain(int argc, wchar_t **argv)
{
    /* Inspect the module selected by the loader for the linked executable. */
    wchar_t path[32768];
    HMODULE module = GetModuleHandleW(L"libz.dll");
    DWORD length = module ? GetModuleFileNameW(module, path, ARRAYSIZE(path)) : 0;
    if (argc != 2 || !length || length >= ARRAYSIZE(path) || _wcsicmp(path, argv[1]) != 0) {
        fputs("The loaded DLL path does not match the relocated SDK.\n", stderr);
        return 1;
    }

    const char *version = zlibVersion();
    if (!version || strcmp(version, ZLIB_VERSION) != 0) {
        fputs("The loaded zlib version differs from the SDK header.\n", stderr);
        return 1;
    }

    static const Bytef input[] = "GISInternals relocated SDK";
    Bytef compressed[128];
    Bytef output[sizeof(input)];
    uLongf compressed_size = sizeof(compressed);
    uLongf output_size = sizeof(output);
    if (compress2(compressed, &compressed_size, input, (uLong)sizeof(input), Z_DEFAULT_COMPRESSION) != Z_OK ||
        uncompress(output, &output_size, compressed, compressed_size) != Z_OK ||
        output_size != sizeof(input) || memcmp(input, output, sizeof(input)) != 0) {
        fputs("The zlib SDK round trip failed.\n", stderr);
        return 1;
    }

    puts(version);
    return 0;
}
