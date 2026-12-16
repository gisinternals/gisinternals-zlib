#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <zlib.h>

#if !defined(_MT) || defined(_DLL) || defined(_DEBUG) || !defined(NDEBUG)
#error The zlib DLL probe must be built in Release with the static CRT (/MT).
#endif

#if defined(_M_IX86)
#define PROBE_TARGET "win-x86"
#elif defined(_M_X64) && !defined(_M_ARM64EC)
#define PROBE_TARGET "win-x64"
#else
#error The zlib DLL probe requires an x86 or x64 build.
#endif

typedef const char *(ZEXPORT *VersionFunction)(void);
typedef int (ZEXPORT *CompressFunction)(Bytef *, uLongf *, const Bytef *, uLong, int);
typedef int (ZEXPORT *UncompressFunction)(Bytef *, uLongf *, const Bytef *, uLong);

static int report(int exit_code, DWORD win32_error, const char *loaded_version, const char *detail)
{
    const char *status = "TestFailed";
    if (exit_code == 0) {
        status = "Passed";
    } else if (exit_code == 1) {
        status = "LoadFailed";
    }

    printf("{\"schemaVersion\":1,\"target\":\"%s\",\"status\":\"%s\",\"win32Error\":",
           PROBE_TARGET, status);
    if (win32_error == ERROR_SUCCESS) {
        fputs("null", stdout);
    } else {
        printf("%lu", (unsigned long)win32_error);
    }
    if (loaded_version) {
        printf(",\"version\":\"%s\"", loaded_version);
    } else {
        fputs(",\"version\":null", stdout);
    }
    printf(",\"roundTrip\":%s,\"detail\":\"%s\"}\n",
           exit_code == 0 ? "true" : "false", detail);
    return exit_code;
}

static int is_absolute_path(const wchar_t *path)
{
    return (path[0] == L'\\' && path[1] == L'\\')
        || (((path[0] >= L'A' && path[0] <= L'Z') || (path[0] >= L'a' && path[0] <= L'z'))
            && path[1] == L':' && (path[2] == L'\\' || path[2] == L'/'));
}

static int check_round_trip(HMODULE module)
{
    const VersionFunction version = (VersionFunction)GetProcAddress(module, "zlibVersion");
    const CompressFunction compress_data = (CompressFunction)GetProcAddress(module, "compress2");
    const UncompressFunction uncompress_data = (UncompressFunction)GetProcAddress(module, "uncompress");
    if (!version || !compress_data || !uncompress_data) {
        return report(2, ERROR_PROC_NOT_FOUND, NULL, "A required zlib export is missing.");
    }

    const char *loaded_version = version();
    if (!loaded_version || strcmp(loaded_version, ZLIB_VERSION) != 0 ||
        strspn(loaded_version, "0123456789.") != strlen(loaded_version)) {
        return report(2, ERROR_SUCCESS, NULL, "The loaded zlib version does not match the staged headers.");
    }

    static const Bytef sample[] = "GISInternals zlib DLL round trip";
    Bytef compressed[128];
    Bytef restored[sizeof(sample)];
    uLongf compressed_size = sizeof(compressed);
    uLongf restored_size = sizeof(restored);

    if (compress_data(compressed, &compressed_size, sample, (uLong)sizeof(sample),
                      Z_DEFAULT_COMPRESSION) != Z_OK) {
        return report(2, ERROR_SUCCESS, NULL, "zlib compression failed.");
    }
    if (uncompress_data(restored, &restored_size, compressed, compressed_size) != Z_OK
        || restored_size != sizeof(sample) || memcmp(sample, restored, sizeof(sample)) != 0) {
        return report(2, ERROR_SUCCESS, NULL, "zlib decompression did not reproduce the original bytes.");
    }

    return report(0, ERROR_SUCCESS, loaded_version, "The staged zlib DLL passed the version and round-trip checks.");
}

int wmain(int argc, wchar_t **argv)
{
    if (argc != 2 || !is_absolute_path(argv[1])) {
        return report(2, ERROR_INVALID_PARAMETER, NULL, "Supply the absolute path to the staged zlib DLL.");
    }

    const DWORD attributes = GetFileAttributesW(argv[1]);
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        return report(2, GetLastError(), NULL, "The staged zlib DLL is inaccessible.");
    }
    if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
        return report(2, ERROR_INVALID_PARAMETER, NULL, "The staged zlib DLL path is a directory.");
    }

    SetErrorMode(GetErrorMode() | SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
    HMODULE module = LoadLibraryExW(argv[1], NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!module) {
        return report(1, GetLastError(), NULL, "Windows could not load the staged zlib DLL.");
    }

    const int result = check_round_trip(module);
    FreeLibrary(module);
    return result;
}
