#define REWINDVI_BRIDGE_NO_DLLMAIN
#include "../src/bridge/rewindvi_ini_bridge.c"

#include <stdio.h>
#include <stdlib.h>

static int g_pass = 0;
static int g_fail = 0;

#define CHECK(cond, msg) do { \
    if (cond) { \
        g_pass++; \
    } else { \
        g_fail++; \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
    } \
} while (0)

static bool expect_ini_decode(const char *json, const char *expected, const char *label) {
    char out[RVI_MAX_INI_BYTES + 1u];
    size_t out_len = 0;
    rvi_status st = rvi_json_extract_ini(json, out, sizeof(out), &out_len);
    bool ok = (st == RVI_OK) &&
              (out_len == strlen(expected)) &&
              (memcmp(out, expected, out_len) == 0);
    if (!ok) {
        fprintf(stderr, "  decode detail (%s): st=%d len=%zu got=[%s] expected=[%s]\n",
                label, (int)st, out_len, out, expected);
    }
    CHECK(ok, label);
    return ok;
}

static void expect_ini_err(const char *json, rvi_status expected_st, const char *label) {
    char out[RVI_MAX_INI_BYTES + 1u];
    size_t out_len = 0;
    rvi_status st = rvi_json_extract_ini(json, out, sizeof(out), &out_len);
    if (st != expected_st) {
        fprintf(stderr, "  err detail (%s): got=%d expected=%d\n", label, (int)st, (int)expected_st);
    }
    CHECK(st == expected_st, label);
}

static rvi_status test_escape_string(
    const char *src,
    size_t src_len,
    char *dst,
    size_t dst_cap,
    size_t *out_len
) {
    size_t pos = 0;
    dst[0] = '\0';
    rvi_status st = rvi_json_escape_append(src, src_len, dst, dst_cap, &pos);
    if (st != RVI_OK) {
        dst[0] = '\0';
        *out_len = 0;
        return st;
    }
    *out_len = pos;
    return RVI_OK;
}

static void test_json_escape_and_roundtrip(void) {
    char esc[RVI_MAX_EVENT_BYTES + 1u];
    char json[RVI_MAX_EVENT_BYTES + 1u];
    char dec[RVI_MAX_INI_BYTES + 1u];
    size_t esc_len = 0, json_len = 0, dec_len = 0;

    /* Quotes, backslashes, CRLF, tab, control chars, UTF-8 Cyrillic + emoji */
    const char *sample =
        "; \xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82\r\n"
        "[General]\r\n"
        "path=\"C:\\mods\\scripts\\RewindVI.ini\"\t\x01\x1F\n"
        "emoji=\xF0\x9F\x9A\x97\n";
    size_t sample_len = strlen(sample);

    CHECK(test_escape_string(sample, sample_len, esc, sizeof(esc), &esc_len) == RVI_OK,
          "escape mixed ASCII/ctrl/UTF-8");
    CHECK(strstr(esc, "\\\"") != NULL, "escaped quote present");
    CHECK(strstr(esc, "\\\\") != NULL, "escaped backslash present");
    CHECK(strstr(esc, "\\r\\n") != NULL, "escaped CRLF present");
    CHECK(strstr(esc, "\\t") != NULL, "escaped tab present");
    CHECK(strstr(esc, "\\u0001") != NULL, "escaped 0x01 control char");
    CHECK(strstr(esc, "\\u001f") != NULL, "escaped 0x1F control char");
    CHECK(strstr(esc, "\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82") != NULL,
          "UTF-8 Cyrillic preserved");

    CHECK(rvi_format_loaded_ok(sample, sample_len, json, sizeof(json), &json_len) == RVI_OK,
          "format loaded ok JSON");
    CHECK(rvi_json_extract_ini(json, dec, sizeof(dec), &dec_len) == RVI_OK,
          "roundtrip decode loaded JSON");
    CHECK(dec_len == sample_len && memcmp(dec, sample, sample_len) == 0,
          "roundtrip payload byte-for-byte identical");

    /* Embedded NUL rejection on escape */
    const char with_nul[] = { 'a', '\0', 'b' };
    CHECK(test_escape_string(with_nul, sizeof(with_nul), esc, sizeof(esc), &esc_len) == RVI_ERR_NUL,
          "escape rejects embedded NUL");

    /* Invalid UTF-8 rejection on escape */
    const char bad_utf8[] = { 'a', (char)0xFF, 'b' };
    CHECK(test_escape_string(bad_utf8, sizeof(bad_utf8), esc, sizeof(esc), &esc_len) == RVI_ERR_UTF8,
          "escape rejects invalid UTF-8");

    /* Empty string & error JSON helpers */
    CHECK(rvi_format_loaded_ok("", 0u, json, sizeof(json), &json_len) == RVI_OK,
          "format empty loaded ok");
    CHECK(strcmp(json, "{\"ok\":true,\"exists\":true,\"ini\":\"\"}") == 0,
          "empty loaded JSON exact");
    CHECK(rvi_format_err_json("{\"ok\":false,\"err\":\"",
                              rvi_status_err_code(RVI_ERR_NUL),
                              json, sizeof(json)),
          "format err json helper");
    CHECK(strcmp(json, "{\"ok\":false,\"err\":\"embedded_nul\"}") == 0,
          "err json exact");
    CHECK(rvi_format_err_json_win32("{\"ok\":false,\"err\":\"",
                                    "rename_failed", 5u, json, sizeof(json)),
          "format win32 err json helper");
    CHECK(strcmp(json, "{\"ok\":false,\"err\":\"rename_failed:5\",\"win32\":5}") == 0,
          "win32 err json exact");
    CHECK(rvi_format_err_json_win32("{\"ok\":false,\"exists\":true,\"err\":\"",
                                    "read_failed", 32u, json, sizeof(json)),
          "format win32 read err json helper");
    CHECK(strcmp(json, "{\"ok\":false,\"exists\":true,\"err\":\"read_failed:32\",\"win32\":32}") == 0,
          "win32 read err json exact");
    CHECK(!rvi_format_err_json("{\"ok\":false,\"err\":\"", "too_large", json, 8u),
          "format err json rejects tiny cap");
}

static void test_json_decode_cases(void) {
    /* Valid escapes and extra fields skipped safely */
    expect_ini_decode("{\"ini\":\"hello\"}", "hello", "simple ini");
    expect_ini_decode("  { \"meta\": {\"arr\": [1, -2.5e+3, true, false, null, \"x\\\"y\"]}, \"ini\" : \"a\\/b\\bc\\fd\\ne\\rf\\tg\\\\h\\\"i\" }  ",
                      "a/b\bc\fd\ne\rf\tg\\h\"i",
                      "all JSON escapes + skipped nested meta");
    expect_ini_decode("{\"ini\":\"\\u0041\\u0042\"}", "AB", "\\u0041\\u0042 ASCII");
    expect_ini_decode("{\"ini\":\"\\u041F\\u0440\\u0438\\u0432\\u0435\\u0442\"}",
                      "\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82",
                      "escaped UTF-8 Cyrillic");
    expect_ini_decode("{\"ini\":\"\\uD83D\\uDE97\"}",
                      "\xF0\x9F\x9A\x97",
                      "surrogate pair U+1F697 UTF-8");
    expect_ini_decode("{\"very_long_unknown_field_name_12345\": 0, \"\\u0069ni\": \"ok\"}",
                      "ok",
                      "long unknown key + escaped ini key");
    expect_ini_decode("{\"ini\":\"\"}", "", "empty ini string");

    /* Rejections */
    {
        char out[64];
        size_t out_len = 0;
        CHECK(rvi_json_extract_ini(NULL, out, sizeof(out), &out_len) == RVI_ERR_BAD_ARG,
              "reject NULL json input");
    }
    expect_ini_err("{\"ini\":\"a\\u0000b\"}", RVI_ERR_NUL, "reject \\u0000");
    expect_ini_err("{\"ini\":\"\\uD83D\"}", RVI_ERR_JSON, "reject lone high surrogate");
    expect_ini_err("{\"ini\":\"\\uDE97\"}", RVI_ERR_JSON, "reject lone low surrogate");
    expect_ini_err("{\"ini\":\"\\uD83D\\u0041\"}", RVI_ERR_JSON, "reject bad low surrogate");
    expect_ini_err("{\"ini\":\"\\u123G\"}", RVI_ERR_JSON, "reject bad hex escape");
    expect_ini_err("{\"ini\":\"\\x41\"}", RVI_ERR_JSON, "reject invalid \\x escape");
    expect_ini_err("{\"ini\":\"raw\nnewline\"}", RVI_ERR_JSON, "reject unescaped LF in string");
    expect_ini_err("{}", RVI_ERR_MISSING_INI, "reject missing ini");
    expect_ini_err("{\"other\":\"x\"}", RVI_ERR_MISSING_INI, "reject absent ini with other key");
    expect_ini_err("{\"ini\":123}", RVI_ERR_BAD_TYPE, "reject non-string ini number");
    expect_ini_err("{\"ini\":null}", RVI_ERR_BAD_TYPE, "reject non-string ini null");
    expect_ini_err("{\"ini\":\"a\",\"ini\":\"b\"}", RVI_ERR_JSON, "reject duplicate ini key");
    expect_ini_err("{\"ini\":\"a\",}", RVI_ERR_JSON, "reject trailing comma");
    expect_ini_err("{\"ini\":\"a\"} junk", RVI_ERR_JSON, "reject trailing garbage");
    expect_ini_err("{\"ini\":\"unterminated", RVI_ERR_JSON, "reject unterminated string");
    expect_ini_err("[1,2,3]", RVI_ERR_JSON, "reject non-object root");
    expect_ini_err("{\"x\":01,\"ini\":\"a\"}", RVI_ERR_JSON, "reject invalid JSON number 01");
    expect_ini_err("{\"x\":tru,\"ini\":\"a\"}", RVI_ERR_JSON, "reject truncated bool");
    expect_ini_err("{\"x\":[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]],\"ini\":\"a\"}",
                   RVI_ERR_JSON, "reject excessive nesting depth");

    /* Ensure dst is cleared on error even when "ini" appeared earlier */
    {
        char out[64];
        size_t out_len = 99;
        rvi_status st = rvi_json_extract_ini("{\"ini\":\"secret\",\"ini\":\"dup\"}", out, sizeof(out), &out_len);
        CHECK(st == RVI_ERR_JSON && out[0] == '\0' && out_len == 0,
              "dst cleared on duplicate ini error");
        st = rvi_json_extract_ini("{\"ini\":\"secret\",\"bad\":tru}", out, sizeof(out), &out_len);
        CHECK(st == RVI_ERR_JSON && out[0] == '\0' && out_len == 0,
              "dst cleared on trailing bad value error");
    }
}

static void test_oversize_limits(void) {
    char *big_ini = (char *)malloc(RVI_MAX_INI_BYTES + 16u);
    char *big_json = (char *)malloc(RVI_MAX_JSON_INPUT + 32u);
    char dec[RVI_MAX_INI_BYTES + 1u];
    char evt[RVI_MAX_EVENT_BYTES + 1u];
    size_t out_len = 0;

    CHECK(big_ini != NULL && big_json != NULL, "alloc oversize buffers");
    if (!big_ini || !big_json) {
        free(big_ini);
        free(big_json);
        return;
    }

    /* Exact 24 KiB plain INI fits in both event JSON and decode */
    memset(big_ini, 'A', RVI_MAX_INI_BYTES);
    big_ini[RVI_MAX_INI_BYTES] = '\0';
    CHECK(rvi_format_loaded_ok(big_ini, RVI_MAX_INI_BYTES, evt, sizeof(evt), &out_len) == RVI_OK,
          "24 KiB plain INI fits in loaded JSON");
    CHECK(rvi_json_extract_ini(evt, dec, sizeof(dec), &out_len) == RVI_OK &&
          out_len == RVI_MAX_INI_BYTES,
          "24 KiB plain INI decodes cleanly");

    /* 24 KiB + 1 byte INI rejected by decode cap */
    memcpy(big_json, "{\"ini\":\"", 8u);
    memset(big_json + 8u, 'B', RVI_MAX_INI_BYTES + 1u);
    memcpy(big_json + 8u + RVI_MAX_INI_BYTES + 1u, "\"}", 3u);
    CHECK(rvi_json_extract_ini(big_json, dec, sizeof(dec), &out_len) == RVI_ERR_TOO_LARGE,
          "24 KiB + 1 INI rejected on decode");

    /* Heavily escaped 24 KiB INI (exceeds 32,000 B event cap) rejected on load format */
    memset(big_ini, '\n', RVI_MAX_INI_BYTES);
    CHECK(rvi_format_loaded_ok(big_ini, RVI_MAX_INI_BYTES, evt, sizeof(evt), &out_len) == RVI_ERR_TOO_LARGE,
          "heavily escaped 24 KiB INI rejected at 32000 B cap");

    /* Oversize JSON input (> 32,768 B) rejected */
    memset(big_json, ' ', RVI_MAX_JSON_INPUT + 2u);
    big_json[RVI_MAX_JSON_INPUT + 2u] = '\0';
    CHECK(rvi_json_extract_ini(big_json, dec, sizeof(dec), &out_len) == RVI_ERR_TOO_LARGE,
          "oversize JSON input rejected");

    free(big_ini);
    free(big_json);
}

static void test_path_builder_and_atomic_io(void) {
    wchar_t scripts_dir[RVI_PATH_CAP];
    wchar_t ini_path[RVI_PATH_CAP];
    wchar_t tmp_path[RVI_PATH_CAP];
    wchar_t vh_path[RVI_PATH_CAP];

    CHECK(rvi_build_paths_from_module(
              L"C:\\Game\\mods\\RewindVI_INI.asi",
              scripts_dir, RVI_PATH_CAP,
              ini_path, RVI_PATH_CAP,
              tmp_path, RVI_PATH_CAP,
              vh_path, RVI_PATH_CAP),
          "build paths from module");
    CHECK(wcscmp(scripts_dir, L"C:\\Game\\mods\\scripts") == 0, "scripts_dir exact");
    CHECK(wcscmp(ini_path, L"C:\\Game\\mods\\scripts\\RewindVI.ini") == 0, "ini_path exact");
    CHECK(wcscmp(tmp_path, L"C:\\Game\\mods\\scripts\\RewindVI.ini.tmp") == 0, "tmp_path exact");
    CHECK(wcscmp(vh_path, L"C:\\Game\\mods\\ViceHook.dll") == 0, "vh_path exact");
    CHECK(!rvi_build_paths_from_module(
              L"no_slash.asi",
              scripts_dir, RVI_PATH_CAP,
              ini_path, RVI_PATH_CAP,
              tmp_path, RVI_PATH_CAP,
              vh_path, RVI_PATH_CAP),
          "reject module path without slash");

    /* Isolated temp dir under %TEMP% */
    wchar_t temp_root[RVI_PATH_CAP];
    DWORD tlen = GetTempPathW((DWORD)RVI_PATH_CAP, temp_root);
    CHECK(tlen > 0 && tlen < RVI_PATH_CAP, "GetTempPathW");
    if (tlen == 0 || tlen >= RVI_PATH_CAP) {
        return;
    }

    wchar_t base_dir[RVI_PATH_CAP];
    wchar_t mod_fake[RVI_PATH_CAP];
    swprintf(base_dir, RVI_PATH_CAP, L"%srewindvi_ini_test_%lu", temp_root, (unsigned long)GetCurrentProcessId());
    RemoveDirectoryW(base_dir);
    CHECK(CreateDirectoryW(base_dir, NULL) != 0, "create temp test dir");
    swprintf(mod_fake, RVI_PATH_CAP, L"%s\\RewindVI_INI.asi", base_dir);

    CHECK(rvi_build_paths_from_module(
              mod_fake,
              scripts_dir, RVI_PATH_CAP,
              ini_path, RVI_PATH_CAP,
              tmp_path, RVI_PATH_CAP,
              vh_path, RVI_PATH_CAP),
          "build temp test paths");

    char buf[RVI_MAX_INI_BYTES + 1u];
    size_t out_len = 0;
    bool exists = false;
    const char *err = NULL;

    /* 1. Missing file */
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read missing returns ok");
    CHECK(!exists && out_len == 0, "missing sets exists=false");

    /* 2. Atomic write creates scripts\ dir and writes cleanly, no .tmp left behind */
    const char *v1 = "[General]\nversion=1\ncomment=\xD0\xA2\xD0\xB5\xD1\x81\xD1\x82\n";
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, v1, strlen(v1), &err), "atomic write v1");
    CHECK(GetFileAttributesW(tmp_path) == INVALID_FILE_ATTRIBUTES, "no .tmp left after atomic write");

    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read v1 ok");
    CHECK(exists && out_len == strlen(v1) && memcmp(buf, v1, out_len) == 0, "read v1 matches");

    /* 3. Overwrite atomically */
    const char *v2 = "[General]\nversion=2\n";
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, v2, strlen(v2), &err), "atomic overwrite v2");
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read v2 ok");
    CHECK(exists && out_len == strlen(v2) && memcmp(buf, v2, out_len) == 0, "read v2 matches");

    /* 4. UTF-8 BOM stripping on read */
    const unsigned char bom_ini[] = { 0xEF, 0xBB, 0xBF, '[', 'A', ']', '\n', 'k', '=', '1' };
    HANDLE h = CreateFileW(ini_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h != INVALID_HANDLE_VALUE, "write BOM fixture");
    if (h != INVALID_HANDLE_VALUE) {
        DWORD put = 0;
        WriteFile(h, bom_ini, (DWORD)sizeof(bom_ini), &put, NULL);
        CloseHandle(h);
    }
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read BOM fixture ok");
    CHECK(exists && out_len == 7u && memcmp(buf, "[A]\nk=1", 7u) == 0, "UTF-8 BOM stripped cleanly");

    /* 4b. Empty file write/read & NUL/invalid-UTF-8 rejection */
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, "", 0u, &err), "atomic write empty file");
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read empty file ok");
    CHECK(exists && out_len == 0u, "empty file exists with len 0");

    const char nul_data[] = { 'a', '\0', 'b' };
    CHECK(!rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, nul_data, sizeof(nul_data), &err),
          "write rejects embedded NUL");
    CHECK(err != NULL && strcmp(err, "embedded_nul") == 0, "write NUL err code");

    const unsigned char bad_utf8_data[] = { 'a', 0xFF, 'b' };
    CHECK(!rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, (const char *)bad_utf8_data, sizeof(bad_utf8_data), &err),
          "write rejects invalid UTF-8");
    CHECK(err != NULL && strcmp(err, "invalid_utf8") == 0, "write invalid UTF-8 err code");

    h = CreateFileW(ini_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h != INVALID_HANDLE_VALUE, "write NUL fixture");
    if (h != INVALID_HANDLE_VALUE) {
        DWORD put = 0;
        WriteFile(h, nul_data, (DWORD)sizeof(nul_data), &put, NULL);
        CloseHandle(h);
    }
    CHECK(!rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read rejects embedded NUL");
    CHECK(exists && err != NULL && strcmp(err, "embedded_nul") == 0, "read NUL err code");

    h = CreateFileW(ini_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h != INVALID_HANDLE_VALUE, "write bad UTF-8 fixture");
    if (h != INVALID_HANDLE_VALUE) {
        DWORD put = 0;
        WriteFile(h, bad_utf8_data, (DWORD)sizeof(bad_utf8_data), &put, NULL);
        CloseHandle(h);
    }
    CHECK(!rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "read rejects invalid UTF-8");
    CHECK(exists && err != NULL && strcmp(err, "invalid_utf8") == 0, "read invalid UTF-8 err code");

    /* 5. Oversize file rejected on read */
    char *over = (char *)malloc(RVI_MAX_INI_BYTES + 1u);
    CHECK(over != NULL, "alloc oversize file buffer");
    if (over) {
        memset(over, 'Z', RVI_MAX_INI_BYTES + 1u);
        h = CreateFileW(ini_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        CHECK(h != INVALID_HANDLE_VALUE, "write oversize fixture");
        if (h != INVALID_HANDLE_VALUE) {
            DWORD put = 0;
            WriteFile(h, over, (DWORD)(RVI_MAX_INI_BYTES + 1u), &put, NULL);
            CloseHandle(h);
        }
        CHECK(!rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err), "oversize file rejected on read");
        CHECK(exists && err != NULL && strcmp(err, "too_large") == 0, "oversize read error code");
        CHECK(!rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, over, RVI_MAX_INI_BYTES + 1u, &err),
              "oversize write rejected");
        CHECK(err != NULL && strcmp(err, "too_large") == 0, "oversize write error code");
        free(over);
    }

    /* 6. Cleanup temp artifacts */
    DeleteFileW(tmp_path);
    DeleteFileW(ini_path);
    RemoveDirectoryW(scripts_dir);
    RemoveDirectoryW(base_dir);
}

typedef struct rvi_unlock_ctx {
    HANDLE handle;
    DWORD delay_ms;
} rvi_unlock_ctx;

static DWORD WINAPI rvi_delayed_close_thread(LPVOID param) {
    rvi_unlock_ctx *ctx = (rvi_unlock_ctx *)param;
    Sleep(ctx->delay_ms);
    CloseHandle(ctx->handle);
    return 0;
}

static bool rvi_dir_has_tmp_files(const wchar_t *scripts_dir) {
    wchar_t pat[RVI_PATH_CAP];
    size_t pos = wcslen(scripts_dir);
    if (pos + 10u >= RVI_PATH_CAP) {
        return true;
    }
    memcpy(pat, scripts_dir, pos * sizeof(wchar_t));
    pat[pos] = L'\0';
    if (!rvi_wpath_append(pat, RVI_PATH_CAP, &pos, L"\\*.tmp")) {
        return true;
    }
    WIN32_FIND_DATAW fd;
    HANDLE hf = FindFirstFileW(pat, &fd);
    if (hf == INVALID_HANDLE_VALUE) {
        return false;
    }
    FindClose(hf);
    return true;
}

static void test_rename_failure_scenarios_and_unicode(void) {
    wchar_t temp_root[RVI_PATH_CAP];
    DWORD tlen = GetTempPathW((DWORD)RVI_PATH_CAP, temp_root);
    CHECK(tlen > 0 && tlen < RVI_PATH_CAP, "GetTempPathW for rename suite");
    if (tlen == 0 || tlen >= RVI_PATH_CAP) {
        return;
    }

    /* Unicode + spaces + special chars in path (Cyrillic + spaces + parens + &) */
    wchar_t base_dir[RVI_PATH_CAP];
    wchar_t mod_fake[RVI_PATH_CAP];
    wchar_t scripts_dir[RVI_PATH_CAP];
    wchar_t ini_path[RVI_PATH_CAP];
    wchar_t tmp_path[RVI_PATH_CAP];
    wchar_t vh_path[RVI_PATH_CAP];

    swprintf(base_dir, RVI_PATH_CAP,
             L"%srewindvi ini \x0442\x0435\x0441\x0442 (1) & [%lu]",
             temp_root, (unsigned long)GetCurrentProcessId());
    RemoveDirectoryW(base_dir);
    CHECK(CreateDirectoryW(base_dir, NULL) != 0, "create unicode/spaces temp dir");
    swprintf(mod_fake, RVI_PATH_CAP, L"%s\\RewindVI_INI.asi", base_dir);
    CHECK(rvi_build_paths_from_module(
              mod_fake,
              scripts_dir, RVI_PATH_CAP,
              ini_path, RVI_PATH_CAP,
              tmp_path, RVI_PATH_CAP,
              vh_path, RVI_PATH_CAP),
          "build unicode/spaces paths");

    char buf[RVI_MAX_INI_BYTES + 1u];
    size_t out_len = 0;
    bool exists = false;
    const char *err = NULL;
    DWORD werr = 0u;
    rvi_write_method method = RVI_WM_NONE;

    /* 1. Fresh save + repeated overwrites (25 rapid back-to-back saves) in Unicode/spaces path */
    for (int i = 0; i < 25; ++i) {
        char payload[128];
        int plen = snprintf(payload, sizeof(payload), "[SlowMo]\nspeed=%.2f\niter=%d\n", 0.05 + (i % 10) * 0.05, i);
        CHECK(plen > 0 && (size_t)plen < sizeof(payload), "format rapid save payload");
        bool ok = rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, payload, (size_t)plen, &err, &werr, &method);
        CHECK(ok, "rapid overwrite save succeeded");
        CHECK(rvi_read_ini_file_ex(ini_path, buf, sizeof(buf), &out_len, &exists, &err, &werr) &&
              exists && out_len == (size_t)plen && memcmp(buf, payload, out_len) == 0,
              "rapid overwrite read-back exact");
    }
    CHECK(!rvi_dir_has_tmp_files(scripts_dir), "no leftover .tmp files after rapid saves");

    /* 2. Exact rename_failed repro: external reader holding FILE_SHARE_READ|WRITE|DELETE
     * (like Zed.exe, Defender, SearchIndexer, or rvi_read_ini_file). MoveFileExW fails with
     * ERROR_ACCESS_DENIED (5), while ReplaceFileW succeeds atomically! */
    const char *baseline = "[General]\nstate=baseline\n";
    CHECK(rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, baseline, strlen(baseline), &err, &werr, &method),
          "write baseline before RWD test");
    HANDLE h_rwd = CreateFileW(
        ini_path,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        NULL
    );
    CHECK(h_rwd != INVALID_HANDLE_VALUE, "open ini with RWD sharing");
    if (h_rwd != INVALID_HANDLE_VALUE) {
        const char *v_rwd = "[General]\nstate=after_rwd_replace\n";
        bool ok = rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, v_rwd, strlen(v_rwd), &err, &werr, &method);
        CHECK(ok, "overwrite succeeds while reader holds RWD share");
        CHECK(method == RVI_WM_REPLACE, "RWD share uses atomic ReplaceFileW fallback");
        CHECK(!rvi_dir_has_tmp_files(scripts_dir), "no .tmp left after ReplaceFileW");
        /* Old handle still sees baseline; new handle sees updated content. */
        char old_buf[64] = {0};
        DWORD got = 0;
        CHECK(ReadFile(h_rwd, old_buf, sizeof(old_buf) - 1u, &got, NULL) &&
              got == (DWORD)strlen(baseline) && memcmp(old_buf, baseline, got) == 0,
              "RWD old reader preserves baseline snapshot");
        CloseHandle(h_rwd);
        CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
              exists && out_len == strlen(v_rwd) && memcmp(buf, v_rwd, out_len) == 0,
              "RWD new reader sees updated INI");
    }

    /* 3. Persistent FILE_SHARE_READ|FILE_SHARE_WRITE reader (no FILE_SHARE_DELETE, e.g. C fopen("rb")) */
    HANDLE h_rw = CreateFileW(
        ini_path,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        NULL
    );
    CHECK(h_rw != INVALID_HANDLE_VALUE, "open ini with RW share (no delete)");
    if (h_rw != INVALID_HANDLE_VALUE) {
        const char *v_short = "[A]\nk=short\n";
        bool ok = rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, v_short, strlen(v_short), &err, &werr, &method);
        CHECK(ok, "overwrite succeeds via guarded in-place fallback under RW share");
        CHECK(method == RVI_WM_INPLACE, "RW share (no delete) uses in-place fallback");
        CHECK(!rvi_dir_has_tmp_files(scripts_dir), "no .tmp left after in-place fallback");
        CloseHandle(h_rw);
        CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
              exists && out_len == strlen(v_short) && memcmp(buf, v_short, out_len) == 0,
              "in-place fallback truncated cleanly with no stale tail");
    }

    /* 4. Transient exclusive lock released after 35 ms -> retry succeeds atomically */
    const char *v_pre_retry = "[Retry]\nbefore=1\n";
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, v_pre_retry, strlen(v_pre_retry), &err),
          "write pre-retry baseline");
    HANDLE h_trans = CreateFileW(ini_path, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h_trans != INVALID_HANDLE_VALUE, "open transient exclusive lock");
    if (h_trans != INVALID_HANDLE_VALUE) {
        rvi_unlock_ctx ctx = { h_trans, 35u };
        HANDLE th = CreateThread(NULL, 0, rvi_delayed_close_thread, &ctx, 0, NULL);
        CHECK(th != NULL, "spawn delayed unlock thread");
        const char *v_after_retry = "[Retry]\nafter=2\n";
        bool ok = rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, v_after_retry, strlen(v_after_retry), &err, &werr, &method);
        if (th != NULL) {
            WaitForSingleObject(th, 2000u);
            CloseHandle(th);
        } else {
            CloseHandle(h_trans);
        }
        CHECK(ok && method != RVI_WM_INPLACE, "transient exclusive lock resolved via atomic retry");
        CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
              exists && out_len == strlen(v_after_retry) && memcmp(buf, v_after_retry, out_len) == 0,
              "post-retry INI exact");
    }

    /* 5. Read-only file must FAIL fast with Win32 ERROR_ACCESS_DENIED (5) and preserve contents */
    const char *v_ro = "[Keep]\nro=preserved\n";
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, v_ro, strlen(v_ro), &err),
          "write read-only baseline");
    CHECK(SetFileAttributesW(ini_path, FILE_ATTRIBUTE_READONLY) != 0, "set FILE_ATTRIBUTE_READONLY");
    const char *v_ro_new = "[Keep]\nro=MUST_NOT_OVERWRITE\n";
    err = NULL; werr = 0u;
    CHECK(!rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, v_ro_new, strlen(v_ro_new), &err, &werr, &method),
          "read-only write fails");
    CHECK(err != NULL && strcmp(err, "rename_failed") == 0 && werr == ERROR_ACCESS_DENIED,
          "read-only reports rename_failed with ERROR_ACCESS_DENIED");
    CHECK(!rvi_dir_has_tmp_files(scripts_dir), "no .tmp left after read-only failure");
    CHECK(SetFileAttributesW(ini_path, FILE_ATTRIBUTE_NORMAL) != 0, "clear FILE_ATTRIBUTE_READONLY");
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
          exists && out_len == strlen(v_ro) && memcmp(buf, v_ro, out_len) == 0,
          "read-only previous INI preserved byte-for-byte");

    /* 6. Exclusive persistent lock must FAIL with ERROR_SHARING_VIOLATION (32) and preserve contents */
    const char *v_lock = "[Keep]\nlock=preserved\n";
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, v_lock, strlen(v_lock), &err),
          "write locked baseline");
    HANDLE h_excl = CreateFileW(ini_path, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h_excl != INVALID_HANDLE_VALUE, "open persistent exclusive lock");
    if (h_excl != INVALID_HANDLE_VALUE) {
        const char *v_lock_new = "[Keep]\nlock=MUST_NOT_OVERWRITE\n";
        err = NULL; werr = 0u;
        CHECK(!rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, v_lock_new, strlen(v_lock_new), &err, &werr, &method),
              "persistent exclusive lock write fails");
        CHECK(err != NULL && strcmp(err, "rename_failed") == 0 && werr == ERROR_SHARING_VIOLATION,
              "exclusive lock reports rename_failed with ERROR_SHARING_VIOLATION");
        CHECK(!rvi_dir_has_tmp_files(scripts_dir), "no .tmp left after lock failure");
        CloseHandle(h_excl);
    }
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
          exists && out_len == strlen(v_lock) && memcmp(buf, v_lock, out_len) == 0,
          "exclusive lock previous INI preserved byte-for-byte");

    /* 7. Strict FILE_SHARE_READ-only reader (no write/delete share) must FAIL cleanly and preserve contents */
    HANDLE h_r_only = CreateFileW(ini_path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h_r_only != INVALID_HANDLE_VALUE, "open strict FILE_SHARE_READ handle");
    if (h_r_only != INVALID_HANDLE_VALUE) {
        err = NULL; werr = 0u;
        CHECK(!rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, "nope=1\n", 7u, &err, &werr, &method),
              "strict read-only share write fails");
        CHECK(err != NULL && strcmp(err, "rename_failed") == 0 && werr == ERROR_SHARING_VIOLATION,
              "strict read-only share reports rename_failed with ERROR_SHARING_VIOLATION");
        CloseHandle(h_r_only);
    }
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
          exists && out_len == strlen(v_lock) && memcmp(buf, v_lock, out_len) == 0,
          "strict read-only share previous INI preserved byte-for-byte");

    /* 8. Stale pre-existing RewindVI.ini.tmp does not block fresh unique-temp save */
    HANDLE h_stale = CreateFileW(tmp_path, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(h_stale != INVALID_HANDLE_VALUE, "create locked stale RewindVI.ini.tmp");
    if (h_stale != INVALID_HANDLE_VALUE) {
        const char *v_stale_ok = "[Stale]\nbypass=1\n";
        CHECK(rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, v_stale_ok, strlen(v_stale_ok), &err, &werr, &method),
              "locked stale RewindVI.ini.tmp does not block save");
        CloseHandle(h_stale);
        DeleteFileW(tmp_path);
        CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
              exists && out_len == strlen(v_stale_ok) && memcmp(buf, v_stale_ok, out_len) == 0,
              "post-stale save exact");
    }

    /* 9. Atomic preservation on invalid inputs (NUL / bad UTF-8 / oversize) */
    const char *v_safe = "[Keep]\nsafe=1\n";
    CHECK(rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, v_safe, strlen(v_safe), &err),
          "write safe baseline");
    const char nul_in[] = { 'x', '\0', 'y' };
    const unsigned char bad_u[] = { 'x', 0xFF, 'y' };
    CHECK(!rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, nul_in, sizeof(nul_in), &err),
          "NUL input rejected without touching ini");
    CHECK(!rvi_write_ini_atomic(scripts_dir, ini_path, tmp_path, (const char *)bad_u, sizeof(bad_u), &err),
          "bad UTF-8 input rejected without touching ini");
    CHECK(rvi_read_ini_file(ini_path, buf, sizeof(buf), &out_len, &exists, &err) &&
          exists && out_len == strlen(v_safe) && memcmp(buf, v_safe, out_len) == 0,
          "previous INI preserved after rejected invalid inputs");

    SetFileAttributesW(ini_path, FILE_ATTRIBUTE_NORMAL);
    DeleteFileW(tmp_path);
    DeleteFileW(ini_path);
    RemoveDirectoryW(scripts_dir);
    RemoveDirectoryW(base_dir);
}

static void test_menu_lock_and_world_scan_helpers(void) {
    /* 1. Control tables: 12 allowed, 84 blocked, 52 frontend-shared, 0 duplicates, 0 overlap */
    CHECK(RVI_MENU_ALLOWED_COUNT == 12, "12 allowed look+move controls");
    CHECK(RVI_MENU_BLOCKED_PLAYER_COUNT == 84, "84 blocked player controls");
    CHECK(RVI_MENU_BLOCKED_FE_COUNT == 52, "52 frontend-shared controls");
    bool overlap = false;
    bool dup = false;
    bool has_phone = false;
    for (int i = 0; i < RVI_MENU_BLOCKED_PLAYER_COUNT; ++i) {
        uint32_t h = RVI_MENU_BLOCKED_PLAYER_CTRL[i].hash;
        if (h == 0x4CF871D0u && RVI_MENU_BLOCKED_PLAYER_CTRL[i].disable_related == 1u) {
            has_phone = true;
        }
        for (int j = 0; j < RVI_MENU_ALLOWED_COUNT; ++j) {
            if (h == RVI_MENU_ALLOWED_CTRL[j]) overlap = true;
        }
        for (int j = i + 1; j < RVI_MENU_BLOCKED_PLAYER_COUNT; ++j) {
            if (h == RVI_MENU_BLOCKED_PLAYER_CTRL[j].hash) dup = true;
        }
    }
    CHECK(!overlap, "zero overlap between allowed and blocked controls");
    CHECK(!dup, "zero duplicates in blocked controls");
    CHECK(has_phone, "INPUT_PHONE present with disable_related=1");

    /* 2. blockGameKey VK policy: blocks arrows/nav/gameplay, preserves WASD & OS/ViceHook/mod keys */
    CHECK(rvi_should_block_vk(0x26, 0xDC), "blocks VK_UP (phone/dpad)");
    CHECK(rvi_should_block_vk(0x28, 0xDC), "blocks VK_DOWN");
    CHECK(rvi_should_block_vk(0x25, 0xDC), "blocks VK_LEFT");
    CHECK(rvi_should_block_vk(0x27, 0xDC), "blocks VK_RIGHT");
    CHECK(rvi_should_block_vk(0x0D, 0xDC), "blocks VK_RETURN");
    CHECK(rvi_should_block_vk(0x1B, 0xDC), "blocks VK_ESCAPE");
    CHECK(rvi_should_block_vk(0x08, 0xDC), "blocks VK_BACK");
    CHECK(rvi_should_block_vk(0x2E, 0xDC), "blocks VK_DELETE");
    CHECK(rvi_should_block_vk(0x20, 0xDC), "blocks VK_SPACE");
    CHECK(rvi_should_block_vk(0xDC, 0xDC), "blocks default menu key Backslash");
    CHECK(rvi_should_block_vk(0x45, 0xDC), "blocks E interact");
    CHECK(rvi_should_block_vk(0x46, 0xDC), "blocks F enter vehicle");
    CHECK(rvi_should_block_vk(0x54, 0xDC), "blocks T rewind");
    CHECK(!rvi_should_block_vk(0x57, 0xDC), "preserves W walking");
    CHECK(!rvi_should_block_vk(0x41, 0xDC), "preserves A walking");
    CHECK(!rvi_should_block_vk(0x53, 0xDC), "preserves S walking");
    CHECK(!rvi_should_block_vk(0x44, 0xDC), "preserves D walking");
    CHECK(!rvi_should_block_vk(0x57, 0x57), "preserves W even if menu_vk==W");
    CHECK(!rvi_should_block_vk(0x2D, 0xDC), "preserves Insert (ViceHook reload)");
    CHECK(!rvi_should_block_vk(0xC0, 0xDC), "preserves ` (ViceHook console)");
    CHECK(!rvi_should_block_vk(0x73, 0xDC), "preserves F4 (Kerosene/ViceMenu)");
    CHECK(!rvi_should_block_vk(0x79, 0xDC), "preserves F10 (layer Controls)");
    CHECK(!rvi_should_block_vk(0x12, 0xDC), "preserves Alt");
    CHECK(!rvi_should_block_vk(0x11, 0xDC), "preserves Ctrl");
    CHECK(!rvi_should_block_vk(0x01, 0xDC), "skips VK_LBUTTON (handled by VH_BLOCK_MOUSE)");

    /* 3. Watchdog expiry math (fail-open on timeout or clock rewind) */
    CHECK(!rvi_is_menu_lock_active(0, 1000u, 1050u, 500u), "inactive flag returns false");
    CHECK(rvi_is_menu_lock_active(1, 1000u, 1000u, 500u), "fresh heartbeat active at 0ms");
    CHECK(rvi_is_menu_lock_active(1, 1000u, 1500u, 500u), "heartbeat active at exact 500ms");
    CHECK(!rvi_is_menu_lock_active(1, 1000u, 1501u, 500u), "watchdog expires at 501ms");
    CHECK(!rvi_is_menu_lock_active(1, 2000u, 1999u, 500u), "clock rewind fails open");

    /* 4. menu_lock JSON parser */
    bool open_val = false;
    int menu_vk = -1;
    CHECK(rvi_json_parse_menu_lock("{\"open\":true,\"menu_vk\":220}", &open_val, &menu_vk) &&
          open_val && menu_vk == 220, "parse menu_lock open=true menu_vk=220");
    CHECK(rvi_json_parse_menu_lock("{\"open\":false,\"extra\":{\"a\":[1,2]}}", &open_val, &menu_vk) &&
          !open_val && menu_vk == 0, "parse menu_lock open=false with extra skipped");
    CHECK(rvi_json_parse_menu_lock("{\"open\":true,\"menu_vk\":999}", &open_val, &menu_vk) &&
          open_val && menu_vk == 0, "out-of-range menu_vk clamped to 0");
    CHECK(!rvi_json_parse_menu_lock("{}", &open_val, &menu_vk), "reject missing open");
    CHECK(!rvi_json_parse_menu_lock("{\"open\":1}", &open_val, &menu_vk), "reject non-bool open");
    CHECK(!rvi_json_parse_menu_lock("{\"open\":true,\"open\":false}", &open_val, &menu_vk), "reject duplicate open");
    CHECK(!rvi_json_parse_menu_lock("{\"open\":true} junk", &open_val, &menu_vk), "reject trailing junk");

    /* 5. world_scan JSON parser */
    rvi_world_scan_req req;
    CHECK(rvi_json_parse_world_scan("{\"seq\":42,\"px\":10.5,\"py\":-20.25,\"pz\":3.0,\"radius\":150.0,\"max_veh\":48,\"max_ped\":32,\"max_obj\":24}", &req) &&
          req.seq == 42u && req.px > 10.4f && req.px < 10.6f && req.py < -20.2f && req.pz > 2.9f &&
          req.radius > 149.9f && req.max_veh == 48 && req.max_ped == 32 && req.max_obj == 24,
          "parse full world_scan request with max_obj");
    CHECK(rvi_json_parse_world_scan("{\"seq\":1,\"px\":0,\"py\":0,\"pz\":0,\"radius\":99999,\"max_veh\":500,\"max_ped\":-5,\"max_obj\":999}", &req) &&
          req.radius == RVI_WORLD_MAX_RADIUS && req.max_veh == RVI_WORLD_TOP_CAP && req.max_ped == 0 && req.max_obj == RVI_WORLD_TOP_CAP,
          "clamp world_scan radius and counts incl max_obj");
    CHECK(rvi_json_parse_world_scan("{\"seq\":7,\"px\":0,\"py\":0,\"pz\":0,\"radius\":50}", &req) && req.max_obj == 0,
          "world_scan max_obj defaults to 0");
    CHECK(!rvi_json_parse_world_scan("{\"seq\":1,\"px\":0,\"py\":0,\"pz\":0}", &req), "reject missing radius");
    CHECK(!rvi_json_parse_world_scan("{\"seq\":1,\"px\":1e9,\"py\":0,\"pz\":0,\"radius\":50}", &req), "reject huge coord");
    CHECK(!rvi_json_parse_world_scan("{\"seq\":-1,\"px\":0,\"py\":0,\"pz\":0,\"radius\":50}", &req), "reject negative seq");

    /* 6. Entity 16-byte lowercase hex encoding/decoding & top-K nearest insertion */
    const uint8_t b0[16] = { 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff };
    const uint8_t b1[16] = { 1 };
    const uint8_t b2[16] = { 2 };
    const uint8_t b3[16] = { 3 };
    char hex[33];
    rvi_encode_entity_hex(b0, hex);
    CHECK(strcmp(hex, "00112233445566778899aabbccddeeff") == 0, "entity hex encoding exact lowercase");
    {
        uint64_t da = 0u, db = 0u, ea = 0u, eb = 0u;
        memcpy(&ea, b0, 8u);
        memcpy(&eb, b0 + 8u, 8u);
        CHECK(rvi_decode_entity_hex(hex, 32u, &da, &db) && da == ea && db == eb, "decode entity hex roundtrip");
        CHECK(rvi_decode_entity_hex("00112233445566778899AABBCCDDEEFF", 32u, &da, &db) && da == ea && db == eb,
              "decode uppercase entity hex");
        CHECK(rvi_decode_entity_hex("", 0u, &da, &db) && da == 0u && db == 0u, "decode empty entity hex -> zero");
        CHECK(!rvi_decode_entity_hex("0011", 4u, &da, &db), "reject short entity hex");
        CHECK(!rvi_decode_entity_hex("zzzz2233445566778899aabbccddeeff", 32u, &da, &db), "reject non-hex entity");
    }

    rvi_world_cand top[2];
    int tc = 0;
    rvi_topk_insert(top, &tc, 2, b1, 100.0f);
    rvi_topk_insert(top, &tc, 2, b2, 25.0f);
    rvi_topk_insert(top, &tc, 2, b3, 64.0f);
    CHECK(tc == 2 && top[0].bytes[0] == 2 && top[1].bytes[0] == 3, "top-K keeps nearest 2 sorted ascending");
}

/* ---- Mock ViceHook ViceMenu host for offline unit testing ---- */
typedef struct mock_vm_item {
    int            page;
    int            kind;
    char           label[128];
    const char    *label_ptr;
    char           options[256];
    int            value, min, max, step;
    int            link;
    VhMenuCallback callback;
    void          *ctx;
} mock_vm_item;

static struct {
    int          page_add_calls;
    int          page_ids[8];
    char         page_titles[8][128];
    int          item_add_calls;
    int          item_set_calls;
    int          page_open_calls;
    int          last_opened_page;
    int          emit_calls;
    int          last_page_id;
    char         page_title[128];
    mock_vm_item items[128];
    char         last_evt_name[64];
    char         last_evt_json[512];
    bool         sync_fire_loopback;
    rvi_vm_ops   ops;
    rvi_vm_state *active_state;
} g_mock_vm;

static void mock_vm_reset(void) {
    memset(&g_mock_vm, 0, sizeof(g_mock_vm));
}

static int mock_menuPageAdd(HMODULE mod, const char *title) {
    (void)mod;
    int idx = g_mock_vm.page_add_calls++;
    int pid = 7 + idx;
    g_mock_vm.last_page_id = pid;
    if (idx < 8) {
        g_mock_vm.page_ids[idx] = pid;
        if (title) {
            size_t n = strlen(title);
            if (n >= sizeof(g_mock_vm.page_titles[idx])) n = sizeof(g_mock_vm.page_titles[idx]) - 1u;
            memcpy(g_mock_vm.page_titles[idx], title, n);
            g_mock_vm.page_titles[idx][n] = '\0';
        }
    }
    if (idx == 0 && title) {
        size_t n = strlen(title);
        if (n >= sizeof(g_mock_vm.page_title)) n = sizeof(g_mock_vm.page_title) - 1u;
        memcpy(g_mock_vm.page_title, title, n);
        g_mock_vm.page_title[n] = '\0';
    }
    return pid;
}

static int mock_menuItemAdd(int page, const VhMenuItem *item) {
    bool valid_page = false;
    for (int i = 0; i < g_mock_vm.page_add_calls && i < 8; ++i) {
        if (g_mock_vm.page_ids[i] == page) { valid_page = true; break; }
    }
    if (!valid_page || !item || item->size != sizeof(VhMenuItem)) {
        return -1;
    }
    int idx = g_mock_vm.item_add_calls++;
    if (idx >= 96) return -1;
    mock_vm_item *dst = &g_mock_vm.items[idx];
    dst->page = page;
    dst->kind = item->kind;
    dst->label_ptr = item->label;
    dst->link = item->link;
    if (item->label) {
        size_t n = strlen(item->label);
        if (n >= sizeof(dst->label)) n = sizeof(dst->label) - 1u;
        memcpy(dst->label, item->label, n);
        dst->label[n] = '\0';
    }
    if (item->options) {
        size_t n = strlen(item->options);
        if (n >= sizeof(dst->options)) n = sizeof(dst->options) - 1u;
        memcpy(dst->options, item->options, n);
        dst->options[n] = '\0';
    }
    dst->value = item->value;
    dst->min = item->min;
    dst->max = item->max;
    dst->step = item->step;
    dst->callback = item->callback;
    dst->ctx = item->ctx;
    return idx;
}

static BOOL mock_menuItemSet(int page, int item, int value) {
    if (item < 0 || item >= g_mock_vm.item_add_calls || g_mock_vm.items[item].page != page) {
        return FALSE;
    }
    g_mock_vm.item_set_calls++;
    g_mock_vm.items[item].value = value;
    if (g_mock_vm.sync_fire_loopback && g_mock_vm.items[item].callback && g_mock_vm.active_state) {
        char buf[256];
        (void)rvi_vm_handle_callback(&g_mock_vm.ops, g_mock_vm.active_state, page, value,
                                     g_mock_vm.items[item].ctx, buf, sizeof(buf));
    }
    return TRUE;
}

static BOOL mock_menuPageOpen(int page) {
    g_mock_vm.page_open_calls++;
    g_mock_vm.last_opened_page = page;
    return TRUE;
}

static BOOL mock_eventEmit(const char *name, const char *json) {
    g_mock_vm.emit_calls++;
    if (name) {
        size_t n = strlen(name);
        if (n >= sizeof(g_mock_vm.last_evt_name)) n = sizeof(g_mock_vm.last_evt_name) - 1u;
        memcpy(g_mock_vm.last_evt_name, name, n);
        g_mock_vm.last_evt_name[n] = '\0';
    }
    if (json) {
        size_t n = strlen(json);
        if (n >= sizeof(g_mock_vm.last_evt_json)) n = sizeof(g_mock_vm.last_evt_json) - 1u;
        memcpy(g_mock_vm.last_evt_json, json, n);
        g_mock_vm.last_evt_json[n] = '\0';
    }
    return TRUE;
}

static void test_ui_mode_parser(void) {
    CHECK(rvi_parse_ui_mode(NULL, 0u) == RVI_UI_MODE_VICEMENU, "NULL INI defaults to vicemenu");
    CHECK(rvi_parse_ui_mode("", 0u) == RVI_UI_MODE_VICEMENU, "empty INI defaults to vicemenu");

    const char *s1 = "[General]\nui_mode = native\n";
    CHECK(rvi_parse_ui_mode(s1, strlen(s1)) == RVI_UI_MODE_NATIVE, "exact [General] ui_mode=native");

    const char *s2 = "[General]\nui_mode = vicemenu\n";
    CHECK(rvi_parse_ui_mode(s2, strlen(s2)) == RVI_UI_MODE_VICEMENU, "exact [General] ui_mode=vicemenu");

    const char *s3 = "\xEF\xBB\xBF; header comment\r\n[ GENERAL ] ; inline\r\n  UI_MODE =  NaTiVe  # trailing\r\n";
    CHECK(rvi_parse_ui_mode(s3, strlen(s3)) == RVI_UI_MODE_NATIVE, "BOM + CRLF + case + whitespace + comments");

    const char *s4 = "[General]\n; ui_mode = native\n# ui_mode = native\nui_mode = bogus\n";
    CHECK(rvi_parse_ui_mode(s4, strlen(s4)) == RVI_UI_MODE_VICEMENU, "commented native + invalid falls back to vicemenu");

    const char *s5 = "[SlowMo]\nui_mode = native\n[General]\ndev_hud_visible = true\n";
    CHECK(rvi_parse_ui_mode(s5, strlen(s5)) == RVI_UI_MODE_VICEMENU, "ui_mode outside [General] ignored");

    const char *s6 = "[General]\nui_mode = \"native\"\n";
    CHECK(rvi_parse_ui_mode(s6, strlen(s6)) == RVI_UI_MODE_NATIVE, "quoted ui_mode=\"native\" accepted");

    const char *s7 = "[General]\nui_mode = native\nui_mode = invalid\n";
    CHECK(rvi_parse_ui_mode(s7, strlen(s7)) == RVI_UI_MODE_NATIVE, "invalid later ui_mode preserves prior valid value");

    const char *s8 = "[General]\nui_mode = native\n[General]\nui_mode = vicemenu\n";
    CHECK(rvi_parse_ui_mode(s8, strlen(s8)) == RVI_UI_MODE_VICEMENU, "later valid [General] ui_mode wins");

    const char *s8b = "[General]\nui_mode = native\nui_mode = vice\n";
    CHECK(rvi_parse_ui_mode(s8b, strlen(s8b)) == RVI_UI_MODE_VICEMENU, "alias vice overrides prior native");

    const char *s9 = "[General]\n[Broken\nui_mode = native\n";
    CHECK(rvi_parse_ui_mode(s9, strlen(s9)) == RVI_UI_MODE_VICEMENU, "malformed header exits [General]");

    const char *s10 = "ui_mode = native\n";
    CHECK(rvi_parse_ui_mode(s10, strlen(s10)) == RVI_UI_MODE_VICEMENU, "orphan ui_mode before [General] ignored");
}

static int find_mock_item_by_label(const char *label) {
    for (int i = 0; i < g_mock_vm.item_add_calls; ++i) {
        if (strcmp(g_mock_vm.items[i].label, label) == 0) {
            return i;
        }
    }
    return -1;
}

static int find_mock_item_on_page_prefix(int page, const char *prefix) {
    size_t plen = strlen(prefix);
    for (int i = 0; i < g_mock_vm.item_add_calls; ++i) {
        if (g_mock_vm.items[i].page == page &&
            strncmp(g_mock_vm.items[i].label, prefix, plen) == 0) {
            return i;
        }
    }
    return -1;
}

static void test_vicemenu_registration_sync_and_callbacks(void) {
    rvi_vm_state st;
    rvi_vm_ops ops = {
        mock_menuPageAdd,
        mock_menuItemAdd,
        mock_menuItemSet,
        mock_menuPageOpen,
        mock_eventEmit
    };

    /* 1. ui_mode = native skips menuPageAdd completely */
    mock_vm_reset();
    CHECK(!rvi_vm_register_page(NULL, RVI_UI_MODE_NATIVE, &ops, &st, NULL), "native mode skips registration");
    CHECK(g_mock_vm.page_add_calls == 0 && g_mock_vm.item_add_calls == 0 && st.page_id == 0,
          "native mode invokes zero menu exports");
    CHECK(!rvi_vm_open_page(&ops, &st) && g_mock_vm.page_open_calls == 0,
          "menu_open is a no-op when native / unregistered");
    CHECK(!rvi_vm_should_subscribe_events(RVI_UI_MODE_NATIVE, &st),
          "native mode skips menu_sync/menu_open subscriptions");
    {
        char ready_buf[240];
        CHECK(rvi_format_menu_lock_ready(true, true, true, true, false, ready_buf, sizeof(ready_buf)) &&
              strstr(ready_buf, "\"world_freeze\":true,\"world_freeze_ver\":1,\"vm_page\":false}") != NULL,
              "menu_lock_ready reports vm_page=false in native mode");
    }

    /* 2. Missing menu exports degrade gracefully */
    mock_vm_reset();
    rvi_vm_ops empty_ops = { NULL, NULL, NULL, NULL, mock_eventEmit };
    CHECK(!rvi_vm_register_page(NULL, RVI_UI_MODE_VICEMENU, &empty_ops, &st, NULL),
          "missing menu exports fail cleanly");
    CHECK(st.page_id == 0, "page_id stays 0 without menu exports");
    CHECK(!rvi_vm_should_subscribe_events(RVI_UI_MODE_VICEMENU, &st),
          "vicemenu without registered page skips menu_sync/menu_open subscriptions");

    /* 3. ui_mode = vicemenu registers 3 pages: RewindVI + Keyboard Binds + Gamepad Binds (NO flat dropdowns!) */
    mock_vm_reset();
    g_mock_vm.ops = ops;
    g_mock_vm.active_state = &st;
    CHECK(rvi_vm_register_page(NULL, RVI_UI_MODE_VICEMENU, &ops, &st, NULL), "vicemenu registers pages");
    CHECK(rvi_vm_should_subscribe_events(RVI_UI_MODE_VICEMENU, &st),
          "vicemenu with registered page subscribes to menu_sync/menu_open");
    {
        char ready_buf[240];
        CHECK(rvi_format_menu_lock_ready(true, true, true, true, true, ready_buf, sizeof(ready_buf)) &&
              strstr(ready_buf, "\"world_freeze\":true,\"world_freeze_ver\":1,\"vm_page\":true}") != NULL,
              "menu_lock_ready reports vm_page=true when page registered");
    }
    CHECK(g_mock_vm.page_add_calls == 3, "registers 3 pages (main + kb + gp)");
    CHECK(strcmp(g_mock_vm.page_titles[0], "RewindVI") == 0, "main page title is RewindVI");
    CHECK(strcmp(g_mock_vm.page_titles[1], "RewindVI - Keyboard Binds") == 0, "kb subpage title exact");
    CHECK(strcmp(g_mock_vm.page_titles[2], "RewindVI - Gamepad Binds") == 0, "gp subpage title exact");
    CHECK(st.page_id == 7 && st.kb_page_id == 8 && st.gp_page_id == 9, "3 distinct positive page IDs");

    /* Main page has Keyboard Binds & Gamepad Binds links, and ZERO old dropdown/selector rows! */
    CHECK(find_mock_item_by_label("UI Mode") == -1 && find_mock_item_by_label("ui_mode") == -1,
          "no ui_mode toggle exposed on ViceMenu page");
    CHECK(find_mock_item_by_label("Rewind Anim") == -1 &&
          rvi_vm_find_def_by_key("rewind_anim_mode", 16u) == RVI_VM_ITEM_COUNT,
          "Rewind Anim / rewind_anim_mode absent");
    CHECK(find_mock_item_by_label("Key: Menu") == -1 && find_mock_item_by_label("Key: Time Stop") == -1,
          "no flat key_* dropdown rows on main page");
    CHECK(find_mock_item_by_label("Pad Action Target") == -1 &&
          find_mock_item_by_label("Capture Pad Combo (5s)") == -1 &&
          find_mock_item_by_label("Clear Pad Combo") == -1,
          "no old pad_target/capture_pad/clear_pad selector on main page");
    {
        int idx_rw_spd = find_mock_item_by_label("Rewind Speed");
        int idx_rw_en  = find_mock_item_by_label("Rewind Enabled");
        CHECK(idx_rw_spd >= 0 && idx_rw_en == idx_rw_spd + 1 &&
              g_mock_vm.items[idx_rw_en].kind == VH_ITEM_TOGGLE &&
              g_mock_vm.items[idx_rw_en].value == 1,
              "Rewind Enabled toggle intact in former Rewind Anim slot defaulting to 1");
    }
    int idx_kb_link = find_mock_item_by_label("Keyboard Binds");
    int idx_gp_link = find_mock_item_by_label("Gamepad Binds");
    CHECK(idx_kb_link >= 0 && g_mock_vm.items[idx_kb_link].kind == VH_ITEM_LINK &&
          g_mock_vm.items[idx_kb_link].link == st.kb_page_id && g_mock_vm.items[idx_kb_link].page == st.page_id,
          "Keyboard Binds link points to kb_page_id");
    CHECK(idx_gp_link >= 0 && g_mock_vm.items[idx_gp_link].kind == VH_ITEM_LINK &&
          g_mock_vm.items[idx_gp_link].link == st.gp_page_id && g_mock_vm.items[idx_gp_link].page == st.page_id,
          "Gamepad Binds link points to gp_page_id");
    CHECK(find_mock_item_by_label("Dev HUD") >= 0, "Dev HUD item present");
    CHECK(find_mock_item_by_label("Slow-Mo Speed") >= 0, "Slow-Mo Speed item present");
    CHECK(find_mock_item_by_label("Return Velocity") >= 0, "Return Velocity item present");
    CHECK(find_mock_item_by_label("Repair Vehicle Fully") >= 0, "bm_post_repair_vehicle item present");
    CHECK(find_mock_item_by_label("Flip Vehicle Upright") >= 0, "bm_post_flip_upright item present");
    CHECK(find_mock_item_by_label("Keybinds") >= 0, "Keybinds header present");
    CHECK(find_mock_item_by_label("Save Config") >= 0, "save action present");
    CHECK(find_mock_item_by_label("Reload Config") >= 0, "reload action present");
    CHECK(find_mock_item_by_label("Reset Defaults") >= 0, "reset action present");

    /* Verify exact item counts per page: main=26, kb=1+14*2+3=32, gp=1+13*2+3=30 -> 88 total. */
    {
        int n_main = 0, n_kb = 0, n_gp = 0;
        for (int i = 0; i < g_mock_vm.item_add_calls; ++i) {
            if (g_mock_vm.items[i].page == st.page_id) n_main++;
            else if (g_mock_vm.items[i].page == st.kb_page_id) n_kb++;
            else if (g_mock_vm.items[i].page == st.gp_page_id) n_gp++;
        }
        CHECK(n_main == (int)RVI_VM_ITEM_COUNT && n_kb == (int)(RVI_VM_KB_COUNT * 2u + 4u) && n_gp == (int)(RVI_VM_GP_COUNT * 2u + 4u),
              "exact item counts on main, keyboard, and gamepad pages");
    }
    CHECK(find_mock_item_on_page_prefix(st.kb_page_id, "Back") >= 0, "KB page has Back button");
    CHECK(st.kb_val_ids[0] >= 0 && g_mock_vm.items[st.kb_val_ids[0]].kind == VH_ITEM_CHOICE &&
          g_mock_vm.items[st.kb_val_ids[0]].value == rvi_vm_kb_str_to_idx("Backslash", 9u),
          "KB Menu live choice defaults to Backslash");
    CHECK(find_mock_item_on_page_prefix(st.kb_page_id, "  Set Menu") >= 0, "KB page has Set Menu button");
    CHECK(find_mock_item_on_page_prefix(st.kb_page_id, "  Set Time Stop") >= 0, "KB page has Set Time Stop button");
    CHECK(find_mock_item_on_page_prefix(st.kb_page_id, "  Set Shift Modifier") >= 0, "KB page has Set Shift Modifier button");
    CHECK(find_mock_item_on_page_prefix(st.kb_page_id, "Clear Key Target") >= 0, "KB page has Clear Key Target");
    CHECK(find_mock_item_on_page_prefix(st.kb_page_id, "Clear Selected Key") >= 0, "KB page has Clear Selected Key");

    CHECK(find_mock_item_on_page_prefix(st.gp_page_id, "Back") >= 0, "GP page has Back button");
    CHECK(st.gp_val_ids[0] >= 0 && g_mock_vm.items[st.gp_val_ids[0]].kind == VH_ITEM_CHOICE &&
          g_mock_vm.items[st.gp_val_ids[0]].value == rvi_vm_gp_str_to_idx("LB+RS", 5u),
          "GP Menu live choice defaults to LB+RS");
    CHECK(st.gp_val_ids[12] >= 0 && g_mock_vm.items[st.gp_val_ids[12]].value == rvi_vm_gp_str_to_idx("LB+RB+BACK", 10u),
          "GP order-independent match RB+LB+BACK == LB+RB+BACK");
    CHECK(find_mock_item_on_page_prefix(st.gp_page_id, "  Set Menu") >= 0, "GP page has Set Menu button");
    CHECK(find_mock_item_on_page_prefix(st.gp_page_id, "  Set Time Stop") >= 0, "GP page has Set Time Stop button");
    CHECK(find_mock_item_on_page_prefix(st.gp_page_id, "  Set Panic Reset") >= 0, "GP page has Set Panic Reset button");
    CHECK(find_mock_item_on_page_prefix(st.gp_page_id, "Clear Pad Target") >= 0, "GP page has Clear Pad Target");
    CHECK(find_mock_item_on_page_prefix(st.gp_page_id, "Clear Selected Pad") >= 0, "GP page has Clear Selected Pad");

    /* 3b. Seed ViceMenu from RewindVI.ini incl. keyboard combo + gamepad combo + legacy anim_mode */
    {
        rvi_vm_seed seed;
        size_t rw_en_def = rvi_vm_find_def_by_key("rewind_enabled", 14u);
        CHECK(rw_en_def < RVI_VM_ITEM_COUNT && RVI_VM_ITEMS[rw_en_def].def_val == 1,
              "rewind_enabled def present with default 1");
        rvi_vm_seed_from_ini_full(NULL, 0u, &seed);
        CHECK(seed.vals[rw_en_def] == 1, "seed default rewind_enabled=1");

        const char *ini_sample =
            "[General]\ndev_hud_visible=false\npreserve_velocity=false\n"
            "[SlowMo]\nbackend=focus\nspeed=0.55\n"
            "[TimeStop]\nmode=world_only\n"
            "[Rewind]\nspeed_idx=4\nanim_mode=frozen\nenabled=false\n"
            "[Bookmark]\nslot=8\nin_veh_policy=exit_vehicle\npost_clear_wanted=true\n"
            "[Keybinds]\nfreeze=Shift+Home\nslowmo=Alt+Z\nrewind_down=LBracket\nrewind_up=RBracket\npanic=Del\ndev_hud=Unbound\n"
            "[Gamepad]\nfreeze=RB+X\nslowmo=LB+Y\npanic=None\n";
        rvi_vm_seed_from_ini_full(ini_sample, strlen(ini_sample), &seed);
        CHECK(seed.vals[rvi_vm_find_def_by_key("dev_hud_visible", 15u)] == 0, "seed dev_hud_visible=false");
        CHECK(seed.vals[rvi_vm_find_def_by_key("slowmo_speed", 12u)] == 55, "seed slowmo_speed=55");
        CHECK(seed.vals[rvi_vm_find_def_by_key("slowmo_backend", 14u)] == 1, "seed slowmo_backend=focus");
        CHECK(seed.vals[rvi_vm_find_def_by_key("preserve_velocity", 17u)] == 0, "seed preserve_velocity=false");
        CHECK(seed.vals[rvi_vm_find_def_by_key("rewind_speed_idx", 16u)] == 3, "seed rewind_speed_idx=4 -> 3");
        CHECK(seed.vals[rw_en_def] == 0, "seed [Rewind] enabled=false -> rewind_enabled=0 (anim_mode ignored)");
        CHECK(seed.vals[rvi_vm_find_def_by_key("time_stop_mode", 14u)] == 1, "seed time_stop_mode=world_only");
        CHECK(seed.vals[rvi_vm_find_def_by_key("bookmark_slot", 13u)] == 8, "seed bookmark_slot=8");
        CHECK(seed.vals[rvi_vm_find_def_by_key("bookmark_in_veh_policy", 22u)] == 1, "seed bookmark_in_veh_policy=exit_vehicle");
        CHECK(seed.vals[rvi_vm_find_def_by_key("bm_post_clear_wanted", 20u)] == 1, "seed bm_post_clear_wanted=true");
        CHECK(strcmp(seed.kb_vals[rvi_vm_find_bind_by_action(RVI_VM_KB_BINDS, RVI_VM_KB_COUNT, "freeze", 6u)], "Shift+Home") == 0,
              "seed KB combo freeze=Shift+Home");
        CHECK(strcmp(seed.kb_vals[rvi_vm_find_bind_by_action(RVI_VM_KB_BINDS, RVI_VM_KB_COUNT, "slowmo", 6u)], "Alt+Z") == 0,
              "seed KB combo slowmo=Alt+Z");
        CHECK(strcmp(seed.kb_vals[rvi_vm_find_bind_by_action(RVI_VM_KB_BINDS, RVI_VM_KB_COUNT, "rewind_down", 11u)], "LBracket") == 0,
              "seed KB rewind_down=LBracket");
        CHECK(strcmp(seed.kb_vals[rvi_vm_find_bind_by_action(RVI_VM_KB_BINDS, RVI_VM_KB_COUNT, "dev_hud", 7u)], "None") == 0,
              "seed KB Unbound -> None");
        CHECK(strcmp(seed.gp_vals[rvi_vm_find_bind_by_action(RVI_VM_GP_BINDS, RVI_VM_GP_COUNT, "freeze", 6u)], "RB+X") == 0,
              "seed GP combo freeze=RB+X");
        CHECK(strcmp(seed.gp_vals[rvi_vm_find_bind_by_action(RVI_VM_GP_BINDS, RVI_VM_GP_COUNT, "panic", 5u)], "None") == 0,
              "seed GP panic=None");

        /* Confirm seeded page registration sets live VH_ITEM_CHOICE values straight into menuItemAdd! */
        rvi_vm_state seeded_st;
        mock_vm_reset();
        CHECK(rvi_vm_register_page_seeded(NULL, RVI_UI_MODE_VICEMENU, &ops, &seeded_st, NULL, &seed),
              "seeded register succeeds");
        CHECK(g_mock_vm.items[seeded_st.kb_val_ids[1]].value == RVI_VM_KB_IDX_SHIFT_COMBO,
              "seeded KB Time Stop choice shows Shift+Key");
        CHECK(g_mock_vm.items[seeded_st.gp_val_ids[1]].value == rvi_vm_gp_str_to_idx("RB+X", 4u),
              "seeded GP Time Stop choice shows RB+X");
        CHECK(g_mock_vm.items[seeded_st.gp_val_ids[12]].value == 0,
              "seeded GP Panic Reset choice shows None");
    }

    /* Restore default unseeded registration for callback tests below. */
    mock_vm_reset();
    g_mock_vm.ops = ops;
    g_mock_vm.active_state = &st;
    CHECK(rvi_vm_register_page(NULL, RVI_UI_MODE_VICEMENU, &ops, &st, NULL), "re-register default 3 pages");
    idx_kb_link = find_mock_item_by_label("Keyboard Binds");
    idx_gp_link = find_mock_item_by_label("Gamepad Binds");

    /* 4. menu_open calls menuPageOpen with main/keyboard/gamepad */
    CHECK(rvi_vm_open_page(&ops, &st) && g_mock_vm.page_open_calls == 1 && g_mock_vm.last_opened_page == st.page_id,
          "menu_open calls menuPageOpen with main pageId");
    CHECK(rvi_vm_open_page_by_json(&ops, &st, "{\"page\":\"keyboard\"}") && g_mock_vm.last_opened_page == st.kb_page_id,
          "menu_open page=keyboard opens kb_page_id");
    CHECK(rvi_vm_open_page_by_json(&ops, &st, "{\"page\":\"gamepad\"}") && g_mock_vm.last_opened_page == st.gp_page_id,
          "menu_open page=gamepad opens gp_page_id");
    CHECK(rvi_vm_open_page_by_json(&ops, &st, "{}") && g_mock_vm.last_opened_page == st.page_id,
          "menu_open empty JSON opens main pageId");

    /* 5. rewindvi:menu_sync updates main settings + live KB/GP label buffers WITHOUT loopback */
    g_mock_vm.sync_fire_loopback = true;
    int updated = 0;
    const char *sync_json =
        "{"
        "\"ui_mode\":\"native\","
        "\"unknown_key\":[1,2,3],"
        "\"dev_hud_visible\":false,"
        "\"slowmo_speed\":0.55,"
        "\"slowmo_backend\":\"focus\","
        "\"slowmo_keep_on_action\":false,"
        "\"preserve_velocity\":false,"
        "\"rewind_speed_idx\":4,"
        "\"rewind_anim_mode\":\"frozen\","
        "\"rewind_enabled\":false,"
        "\"time_stop_freeze_world\":false,"
        "\"time_stop_mode\":\"world_only\","
        "\"bookmark_slot\":7,"
        "\"bookmark_in_veh_policy\":\"exit_vehicle\","
        "\"bm_post_repair_vehicle\":false,"
        "\"bm_post_heal_player\":false,"
        "\"bm_post_clear_wanted\":true,"
        "\"bm_post_refill_stamina\":true,"
        "\"bm_post_refill_focus\":true,"
        "\"bm_post_extinguish_fire\":true,"
        "\"bm_post_flip_upright\":true,"
        "\"kb_freeze\":\"Ctrl+T\","
        "\"kb_dev_hud\":\"None\","
        "\"gp_freeze\":\"RB+LB+Y\","
        "\"gp_slowmo\":\"A\""
        "}";
    CHECK(rvi_vm_apply_sync_json(sync_json, &ops, &st, &updated) && updated == 22,
          "menu_sync parsed and applied 18 settings + 2 kb_* + 2 gp_* labels");
    CHECK(g_mock_vm.emit_calls == 0, "menu_sync emits zero loopback events even if mock fires callback");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Dev HUD")].value == 0, "synced dev_hud_visible=false");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Slow-Mo Speed")].value == 55, "synced slowmo_speed=0.55 -> 55");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Slow-Mo Backend")].value == 1, "synced slowmo_backend=focus -> 1");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Return Velocity")].value == 0, "synced preserve_velocity=false -> ZERO");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Rewind Speed")].value == 3, "synced rewind_speed_idx=4 -> 3");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Rewind Enabled")].value == 0, "synced rewind_enabled=false -> 0");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Time Stop (world=dev)")].value == 1, "synced time_stop_mode=world_only -> 1");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Bookmark Slot")].value == 7, "synced bookmark_slot=7");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Bookmark Veh Policy")].value == 1, "synced exit_vehicle -> 1");
    CHECK(g_mock_vm.items[find_mock_item_by_label("Flip Vehicle Upright")].value == 1, "synced bm_post_flip_upright=true");
    CHECK(strcmp(st.kb_labels[1], "Time Stop: Ctrl+T") == 0, "kb_freeze label updated dynamically to Ctrl+T");
    CHECK(g_mock_vm.items[st.kb_val_ids[1]].value == RVI_VM_KB_IDX_CTRL_COMBO,
          "kb_freeze live VH_ITEM_CHOICE updated via menuItemSet to Ctrl+Key");
    CHECK(strcmp(st.kb_labels[11], "Dev HUD Toggle: None") == 0, "kb_dev_hud label updated dynamically to None");
    CHECK(g_mock_vm.items[st.kb_val_ids[11]].value == 0,
          "kb_dev_hud live VH_ITEM_CHOICE updated via menuItemSet to None");
    CHECK(strcmp(st.gp_labels[1], "Time Stop: RB+LB+Y") == 0, "gp_freeze label updated dynamically to RB+LB+Y");
    CHECK(g_mock_vm.items[st.gp_val_ids[1]].value == rvi_vm_gp_str_to_idx("RB+LB+Y", 7u),
          "gp_freeze live VH_ITEM_CHOICE updated via menuItemSet to RB+LB+Y");
    CHECK(strcmp(st.gp_labels[2], "Slow-Mo: A") == 0, "gp_slowmo label updated dynamically to A");
    CHECK(g_mock_vm.items[st.gp_val_ids[2]].value == rvi_vm_gp_str_to_idx("A", 1u),
          "gp_slowmo live VH_ITEM_CHOICE updated via menuItemSet to A");
    CHECK(g_mock_vm.items[st.kb_item_ids[1]].label_ptr == st.kb_act_labels[1], "KB Set item points to static Set label buffer");
    CHECK(g_mock_vm.items[st.gp_item_ids[1]].label_ptr == st.gp_act_labels[1], "GP Set item points to static Set label buffer");

    CHECK(rvi_vm_apply_sync_json("{\"rewind_enabled\":true}", &ops, &st, &updated) &&
          updated == 1 &&
          g_mock_vm.items[find_mock_item_by_label("Rewind Enabled")].value == 1,
          "synced rewind_enabled=true -> 1");

    /* Redundant sync does not churn menuItemSet */
    int prev_sets = g_mock_vm.item_set_calls;
    CHECK(rvi_vm_apply_sync_json("{\"bookmark_slot\":7,\"slowmo_speed\":0.55,\"rewind_enabled\":true}", &ops, &st, &updated) &&
          g_mock_vm.item_set_calls == prev_sets,
          "unchanged sync skips redundant menuItemSet");

    /* Invalid sync JSON rejected cleanly */
    CHECK(!rvi_vm_apply_sync_json("{\"slowmo_speed\":", &ops, &st, &updated), "reject malformed menu_sync JSON");

    /* 6. Main page links & subpage Back / live capture / Clear callbacks */
    g_mock_vm.sync_fire_loopback = false;
    char evt[256];
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_kb_link].ctx, evt, sizeof(evt)) &&
          g_mock_vm.last_opened_page == st.kb_page_id,
          "Keyboard Binds link callback opens kb_page_id");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_gp_link].ctx, evt, sizeof(evt)) &&
          g_mock_vm.last_opened_page == st.gp_page_id,
          "Gamepad Binds link callback opens gp_page_id");

    int idx_kb_back = st.kb_back_item_id;
    CHECK(rvi_vm_handle_callback(&ops, &st, st.kb_page_id, 0, g_mock_vm.items[idx_kb_back].ctx, evt, sizeof(evt)) &&
          g_mock_vm.last_opened_page == st.page_id,
          "KB Back button returns to main page_id");
    int idx_gp_back = st.gp_back_item_id;
    CHECK(rvi_vm_handle_callback(&ops, &st, st.gp_page_id, 0, g_mock_vm.items[idx_gp_back].ctx, evt, sizeof(evt)) &&
          g_mock_vm.last_opened_page == st.page_id,
          "GP Back button returns to main page_id");

    /* Direct live capture on Keyboard Binds Set row updates VH_ITEM_CHOICE via menuItemSet & emits capture_kb */
    int idx_kb_frz = st.kb_item_ids[1];
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.kb_page_id, 0, g_mock_vm.items[idx_kb_frz].ctx, 1000u, evt, sizeof(evt)) &&
          g_mock_vm.items[st.kb_val_ids[1]].value == RVI_VM_KB_IDX_CAPTURING &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"capture_kb\",\"target\":\"freeze\"}") == 0,
          "KB Set Time Stop row flips live choice to Press key... + emits capture_kb");
    CHECK(rvi_vm_apply_sync_json("{\"kb_freeze\":\"Slash\"}", &ops, &st, &updated) &&
          g_mock_vm.items[st.kb_val_ids[1]].value == rvi_vm_kb_str_to_idx("Slash", 5u) &&
          g_mock_vm.items[st.kb_val_ids[1]].value > 0 &&
          g_mock_vm.items[st.kb_val_ids[1]].value < (int)RVI_VM_KB_KEY_COUNT,
          "KB Time Stop live choice updates via menuItemSet to Slash");
    CHECK(rvi_vm_apply_sync_json("{\"kb_freeze\":\"Shift+Home\"}", &ops, &st, &updated) &&
          g_mock_vm.items[st.kb_val_ids[1]].value == RVI_VM_KB_IDX_SHIFT_COMBO,
          "KB Time Stop live choice updates to Shift+Key");
    /* Left/Right on KB choice row emits set key_freeze; sentinel index rejected */
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.kb_page_id, 11, g_mock_vm.items[st.kb_val_ids[1]].ctx, 1000u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"key_freeze\",\"value\":11}") == 0,
          "KB choice row emits set key_freeze with index");
    CHECK(!rvi_vm_handle_callback_at(&ops, &st, st.kb_page_id, RVI_VM_KB_IDX_CAPTURING, g_mock_vm.items[st.kb_val_ids[1]].ctx, 1000u, evt, sizeof(evt)),
          "KB sentinel index rejected");

    /* KB Clear Target + Clear Selected Key */
    int emits_before_kct = g_mock_vm.emit_calls;
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.kb_page_id, 12, g_mock_vm.items[st.kb_clear_target_item_id].ctx, 1000u, evt, sizeof(evt)) &&
          g_mock_vm.emit_calls == emits_before_kct,
          "KB clear target updates locally without emitting");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.kb_page_id, 0, g_mock_vm.items[st.kb_clear_btn_item_id].ctx, 1000u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"clear_kb\",\"target\":\"panic\"}") == 0,
          "KB clear button emits clear_kb with selected target panic");

    /* Direct live capture on Gamepad Binds Set row updates VH_ITEM_CHOICE via menuItemSet & emits capture_pad */
    int idx_gp_frz = st.gp_item_ids[1];
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.gp_page_id, 0, g_mock_vm.items[idx_gp_frz].ctx, 1000u, evt, sizeof(evt)) &&
          g_mock_vm.items[st.gp_val_ids[1]].value == RVI_VM_GP_IDX_CAPTURING &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"capture_pad\",\"target\":\"freeze\"}") == 0,
          "GP Set Time Stop row flips live choice to Press buttons... + emits capture_pad");
    CHECK(rvi_vm_apply_sync_json("{\"gp_freeze\":\"RB+Y\"}", &ops, &st, &updated) &&
          g_mock_vm.items[st.gp_val_ids[1]].value == rvi_vm_gp_str_to_idx("RB+Y", 4u) &&
          g_mock_vm.items[st.gp_val_ids[1]].value > 0 &&
          g_mock_vm.items[st.gp_val_ids[1]].value < (int)RVI_VM_GP_PRESET_COUNT,
          "GP Time Stop live choice updates via menuItemSet to RB+Y");
    CHECK(rvi_vm_apply_sync_json("{\"gp_freeze\":\"Y+RB\"}", &ops, &st, &updated) &&
          g_mock_vm.items[st.gp_val_ids[1]].value == rvi_vm_gp_str_to_idx("RB+Y", 4u),
          "GP combo matching is order-independent (Y+RB == RB+Y)");
    CHECK(rvi_vm_apply_sync_json("{\"gp_freeze\":\"A+X+START\"}", &ops, &st, &updated) &&
          g_mock_vm.items[st.gp_val_ids[1]].value == RVI_VM_GP_IDX_CUSTOM,
          "GP unknown exotic combo shows Custom Combo");
    /* Left/Right on GP choice row emits set_pad; sentinel index rejected */
    {
        int rbx = rvi_vm_gp_str_to_idx("RB+X", 4u);
        CHECK(rbx > 0 && rbx < (int)RVI_VM_GP_PRESET_COUNT, "rbx resolves to real preset index");
        CHECK(rvi_vm_handle_callback_at(&ops, &st, st.gp_page_id, rbx, g_mock_vm.items[st.gp_val_ids[1]].ctx, 1000u, evt, sizeof(evt)) &&
              strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set_pad\",\"target\":\"freeze\",\"value\":\"RB+X\"}") == 0,
              "GP choice row emits set_pad JSON");
        CHECK(!rvi_vm_handle_callback_at(&ops, &st, st.gp_page_id, RVI_VM_GP_IDX_CUSTOM, g_mock_vm.items[st.gp_val_ids[1]].ctx, 1000u, evt, sizeof(evt)),
              "GP sentinel index rejected");
    }

    /* GP Clear Target + Clear Selected Pad */
    int emits_before_gct = g_mock_vm.emit_calls;
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.gp_page_id, 2, g_mock_vm.items[st.gp_clear_target_item_id].ctx, 1000u, evt, sizeof(evt)) &&
          g_mock_vm.emit_calls == emits_before_gct,
          "GP clear target updates locally without emitting");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.gp_page_id, 0, g_mock_vm.items[st.gp_clear_btn_item_id].ctx, 1000u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"clear_pad\",\"target\":\"slowmo\"}") == 0,
          "GP clear button emits clear_pad with selected target slowmo");

    /* Standard main page item callbacks */
    int idx_speed = find_mock_item_by_label("Slow-Mo Speed");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 30, g_mock_vm.items[idx_speed].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_name, "rewindvi:menu_action") == 0 &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"slowmo_speed\",\"value\":0.30}") == 0,
          "slowmo_speed callback emits exact float JSON");

    int idx_hud = find_mock_item_by_label("Dev HUD");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 1, g_mock_vm.items[idx_hud].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"dev_hud_visible\",\"value\":true}") == 0,
          "dev_hud_visible callback emits exact bool JSON");

    int idx_vel = find_mock_item_by_label("Return Velocity");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 1, g_mock_vm.items[idx_vel].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"preserve_velocity\",\"value\":true}") == 0,
          "preserve_velocity KEEP emits exact bool true JSON");

    int idx_rw = find_mock_item_by_label("Rewind Speed");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_rw].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"rewind_speed_idx\",\"value\":1}") == 0,
          "rewind_speed_idx 0 -> 1-based JSON 1");
    int idx_rwe = find_mock_item_by_label("Rewind Enabled");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_rwe].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"rewind_enabled\",\"value\":false}") == 0,
          "rewind_enabled toggle emits exact bool false JSON");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 1, g_mock_vm.items[idx_rwe].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"rewind_enabled\",\"value\":true}") == 0,
          "rewind_enabled toggle emits exact bool true JSON");

    int idx_ts = find_mock_item_by_label("Time Stop (world=dev)");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 1, g_mock_vm.items[idx_ts].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"time_stop_mode\",\"value\":\"world_only\"}") == 0,
          "time_stop_mode choice emits exact string JSON");

    int idx_slot = find_mock_item_by_label("Bookmark Slot");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 5, g_mock_vm.items[idx_slot].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"set\",\"key\":\"bookmark_slot\",\"value\":5}") == 0,
          "bookmark_slot emits exact int JSON");

    int idx_save = find_mock_item_by_label("Save Config");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_save].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"save\"}") == 0,
          "save action emits exact action JSON");

    int idx_reload = find_mock_item_by_label("Reload Config");
    CHECK(rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_reload].ctx, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"reload\"}") == 0,
          "reload action emits exact action JSON");

    int idx_reset = find_mock_item_by_label("Reset Defaults");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_reset].ctx, 10000u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"reset_arm\"}") == 0,
          "reset 1st click emits reset_arm");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_reset].ctx, 13001u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"reset_arm\"}") == 0,
          "reset expired (>3000ms) re-arms");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_reset].ctx, 12999u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"reset_arm\"}") == 0,
          "reset backward clock jump re-arms safely");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_reset].ctx, 14500u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"reset\"}") == 0,
          "reset 2nd click within 3000ms emits reset");
    CHECK(rvi_vm_handle_callback_at(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_reset].ctx, 14600u, evt, sizeof(evt)) &&
          strcmp(g_mock_vm.last_evt_json, "{\"kind\":\"action\",\"id\":\"reset_arm\"}") == 0,
          "reset disarms after confirm");

    /* Out-of-range choice, wrong page, and cross-page tag mismatch rejected */
    int prev_emits = g_mock_vm.emit_calls;
    CHECK(!rvi_vm_handle_callback(&ops, &st, st.page_id, 99, g_mock_vm.items[idx_ts].ctx, evt, sizeof(evt)),
          "out-of-range choice rejected");
    CHECK(!rvi_vm_handle_callback(&ops, &st, 999, 1, g_mock_vm.items[idx_hud].ctx, evt, sizeof(evt)),
          "wrong page id rejected");
    CHECK(!rvi_vm_handle_callback(&ops, &st, st.page_id, 0, g_mock_vm.items[idx_kb_frz].ctx, evt, sizeof(evt)),
          "KB item tag rejected on main page");
    CHECK(!rvi_vm_handle_callback(&ops, &st, st.kb_page_id, 0, g_mock_vm.items[idx_gp_frz].ctx, evt, sizeof(evt)),
          "GP item tag rejected on KB page");
    CHECK(g_mock_vm.emit_calls == prev_emits, "rejected callbacks do not emit events");

    /* Re-syncing authoritative value reverts UI after callback changed local cache */
    CHECK(rvi_vm_apply_sync_json("{\"dev_hud_visible\":false}", &ops, &st, &updated) &&
          g_mock_vm.items[idx_hud].value == 0,
          "re-sync reverts UI item after callback");
}

static void test_telemetry_contract(void) {
    _Alignas(16) rwvi_telem_v1 t;
    memset(&t, 0, sizeof(t));
    rvi_telem_init(&t, 12345ULL, RWVI_TF_BRIDGE_FRAME_LOCK | RWVI_TF_WORLD_SCAN_OK | RWVI_TF_UI_VICEMENU, 400u);
    CHECK(t.magic == 0x49565752314D4C54ULL, "telemetry magic exact");
    CHECK(t.schema_version == 1u && t.struct_size == 256u, "telemetry version/size exact");
    CHECK((t.seq_gen & 1u) == 0u && t.seq_gen >= 2u, "telemetry seq_gen even after init");
    CHECK(t.session_start_ms == 12345ULL && t.last_update_ms == 12345ULL, "telemetry timestamps set");
    CHECK(t.flags == (RWVI_TF_BRIDGE_FRAME_LOCK | RWVI_TF_WORLD_SCAN_OK | RWVI_TF_UI_VICEMENU), "telemetry bridge flags");
    CHECK(t.crc32 == rvi_telem_compute_crc32(&t), "telemetry init CRC32 valid");
    /* Verify CRC32 skips seq_gen at 0x10..0x14 */
    uint32_t orig_crc = t.crc32;
    t.seq_gen += 2u;
    CHECK(rvi_telem_compute_crc32(&t) == orig_crc, "telemetry CRC32 ignores seq_gen");
    t.seq_gen -= 2u;

    /* Valid packet + clamping + bridge-owned flags protection + UTF-8 truncation */
    rvi_telem_packet pkt;
    const char *j =
        "{\"uptime_ms\":98765,\"tick_count\":1234,\"build_id\":1794606036,\"fsm\":2,\"mode_flags\":3,"
        "\"flags\":137,\"tick_hz\":28.5,\"us_min\":100,\"us_mean\":420,\"us_p95\":1200,\"us_p99\":2100,\"us_max\":3400,"
        "\"slowmo_x1000\":300,\"rewind_x1000\":2000,\"luau_kb\":4096,\"buf_bytes\":3895296,"
        "\"self_n\":500,\"world_n\":120,\"sparse_n\":40,\"entities\":16,\"seg\":7,"
        "\"pcall_errs\":2,\"native_fails\":3,\"over5ms\":1,\"focus\":0.75,\"drift_m\":0.125,"
        "\"last_err\":\"err:\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82\",\"extra\":[1,2]}";
    CHECK(rvi_json_parse_telemetry(j, &pkt), "parse telemetry JSON");
    rvi_telem_apply_packet(&t, &pkt, 22345ULL, RWVI_TF_BRIDGE_FRAME_LOCK | RWVI_TF_WORLD_SCAN_OK, 405u);
    CHECK((t.seq_gen & 1u) == 0u, "telemetry seq_gen even after update");
    CHECK(t.session_start_ms == 12345ULL && t.last_update_ms == 22345ULL, "start preserved, last_update updated");
    CHECK(t.session_uptime_ms == 98765ULL && t.tick_count == 1234ULL && t.game_build_id == 1794606036u, "core counters exact");
    CHECK(t.fsm_state == 2u && t.mode_flags == 3u && t.luau_heap_kb == 4096u && t.buffer_bytes == 3895296u, "state/mem exact");
    CHECK(t.asi_bridge_rss_kb == 405u && t.pcall_error_count == 2u && t.native_fail_count == 3u && t.over5ms_count == 1u, "rss/err exact");
    CHECK((t.flags & RWVI_TF_LUAU_ATTACHED) != 0u && (t.flags & RWVI_TF_BRIDGE_FRAME_LOCK) != 0u &&
          (t.flags & RWVI_TF_WORLD_SCAN_OK) != 0u && (t.flags & RWVI_TF_UI_VICEMENU) == 0u &&
          (t.flags & RWVI_TF_DEV_HUD_VISIBLE) != 0u && (t.flags & RWVI_TF_ERROR_STATE) != 0u,
          "bridge-owned flags preserved and luau flags merged");
    CHECK(strcmp(t.last_error, "err:\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82") == 0, "UTF-8 last_err exact");
    CHECK(t.crc32 == rvi_telem_compute_crc32(&t), "telemetry post-update CRC32 valid");

    /* Truncation on 4-byte emoji boundary never leaves dangling UTF-8 lead bytes */
    char trunc[9];
    const char *emoji_str = "abcdef\xF0\x9F\x9A\x97!"; /* 6 + 4 = 10 > 8 bytes */
    rvi_utf8_trunc_copy(trunc, sizeof(trunc), emoji_str, strlen(emoji_str));
    CHECK(strcmp(trunc, "abcdef") == 0 && strlen(trunc) == 6u, "UTF-8 trunc cuts cleanly before 4-byte emoji");

    /* Clamping out-of-range telemetry values + bad JSON rejection */
    CHECK(rvi_json_parse_telemetry("{\"fsm\":99,\"tick_hz\":99999,\"focus\":-5,\"drift_m\":1e9}", &pkt),
          "parse clamping telemetry JSON");
    CHECK(pkt.fsm == 5u && pkt.tick_hz == 1000.0f && pkt.focus == 0.0f && pkt.drift_m == 1.0e6f, "telemetry clamps bounds");
    CHECK(!rvi_json_parse_telemetry("{\"fsm\":1", &pkt), "reject truncated telemetry JSON");
}

/* ---- Mock 4-Pool World Freeze host for offline unit testing ---- */
#define MOCK_WF_MAX_ENTS 16

typedef struct mock_wf_ent {
    bool          present;
    uint8_t       kind;
    rvi_wf_handle h;
    uint32_t      model;
    float         x, y, z;
    float         vx, vy, vz;
    float         wx, wy, wz;
    bool          frozen;
    bool          grav;
    bool          dyn;
    bool          hb;
    int           horn_stops;
    bool          ragdoll;
    bool          ev_block;
    float         move_rate;
    int           move_rate_clears;
    int           mut_count;
} mock_wf_ent;

static struct {
    bool          has_pool;
    uint64_t      now_us;
    mock_wf_ent   ents[MOCK_WF_MAX_ENTS];
    int           ent_n;
    rvi_wf_handle player_ped;
    rvi_wf_handle veh_using_cur;
    rvi_wf_handle veh_using_last;
    rvi_wf_handle veh_entering;
    rvi_wf_handle veh_alt;
    bool          in_any_veh;
    bool          exiting;
    bool          entering;
    bool          jumping;
    bool          density_toggles_frozen;
    bool          walla_frozen;
    bool          weather_frozen;
    bool          clock_paused;
    bool          ptfx_disabled;
    int           ms_per_min;
    int           density_frames;
    int           ai_frames;
    int           clock_pins;
    int           stats_emits;
    int           watchdog_logs;
    char          last_stats[256];
} g_mwf;

static rvi_wf_state g_test_wf_st;

static void mwf_reset(void) {
    memset(&g_mwf, 0, sizeof(g_mwf));
    g_mwf.has_pool = true;
    g_mwf.ms_per_min = 5000;
    rvi_wf_state_reset(&g_test_wf_st);
}

static mock_wf_ent *mwf_add(uint8_t kind, uint64_t a, uint32_t model, float x, float vx, float wx) {
    mock_wf_ent *e = &g_mwf.ents[g_mwf.ent_n++];
    memset(e, 0, sizeof(*e));
    e->present = true;
    e->kind = kind;
    e->h.a = a;
    e->h.b = 0x100u + a;
    e->model = model;
    e->x = x;
    e->vx = vx;
    e->wx = wx;
    e->grav = true;
    e->dyn = true;
    e->ragdoll = true;
    e->move_rate = 1.0f;
    return e;
}

static mock_wf_ent *mwf_find(rvi_wf_handle h) {
    for (int i = 0; i < g_mwf.ent_n; ++i) {
        if (g_mwf.ents[i].present && rvi_wf_eq_h(g_mwf.ents[i].h, h)) return &g_mwf.ents[i];
    }
    return NULL;
}

static bool mwf_has_pool(void) { return g_mwf.has_pool; }
static int mwf_world_get_all(int kind, rvi_wf_handle *out, int cap) {
    int c = 0;
    for (int i = 0; i < g_mwf.ent_n && c < cap; ++i) {
        if (g_mwf.ents[i].present && g_mwf.ents[i].kind == (uint8_t)kind) out[c++] = g_mwf.ents[i].h;
    }
    return c;
}
static uint64_t mwf_now_us(void) { g_mwf.now_us += 250u; return g_mwf.now_us; }
static void mwf_emit_stats(const char *json) {
    g_mwf.stats_emits++;
    strncpy(g_mwf.last_stats, json, sizeof(g_mwf.last_stats) - 1u);
    g_mwf.last_stats[sizeof(g_mwf.last_stats) - 1u] = '\0';
}
static void mwf_log(const char *msg) {
    if (msg && strstr(msg, "watchdog")) g_mwf.watchdog_logs++;
}
static rvi_wf_handle mwf_player_ped(void) { return g_mwf.player_ped; }
static bool mwf_exists(rvi_wf_handle h) { return mwf_find(h) != NULL; }
static bool mwf_get_model(rvi_wf_handle h, uint32_t *m) {
    mock_wf_ent *e = mwf_find(h);
    if (!e) return false;
    *m = e->model;
    return true;
}
static bool mwf_get_coords(rvi_wf_handle h, float *x, float *y, float *z) {
    mock_wf_ent *e = mwf_find(h);
    if (!e) return false;
    *x = e->x; *y = e->y; *z = e->z;
    return true;
}
static rvi_wf_handle mwf_veh_using(rvi_wf_handle ped, bool inc_last) {
    (void)ped;
    return inc_last ? g_mwf.veh_using_last : g_mwf.veh_using_cur;
}
static rvi_wf_handle mwf_veh_entering(rvi_wf_handle ped) { (void)ped; return g_mwf.veh_entering; }
static rvi_wf_handle mwf_veh_alt(rvi_wf_handle ped) { (void)ped; return g_mwf.veh_alt; }
static bool mwf_in_any_veh(rvi_wf_handle ped) { (void)ped; return g_mwf.in_any_veh; }
static bool mwf_exiting(rvi_wf_handle ped, rvi_wf_handle v) { (void)ped; (void)v; return g_mwf.exiting; }
static bool mwf_entering(rvi_wf_handle ped, rvi_wf_handle v) { (void)ped; (void)v; return g_mwf.entering; }
static bool mwf_jumping(rvi_wf_handle ped) { (void)ped; return g_mwf.jumping; }
static bool mwf_get_vel(rvi_wf_handle h, float *vx, float *vy, float *vz) {
    mock_wf_ent *e = mwf_find(h);
    if (!e) return false;
    *vx = e->vx; *vy = e->vy; *vz = e->vz;
    return true;
}
static bool mwf_get_rotvel(rvi_wf_handle h, float *wx, float *wy, float *wz) {
    mock_wf_ent *e = mwf_find(h);
    if (!e) return false;
    *wx = e->wx; *wy = e->wy; *wz = e->wz;
    return true;
}
static void mwf_set_freeze(rvi_wf_handle h, bool f) { mock_wf_ent *e = mwf_find(h); if (e) { e->frozen = f; e->mut_count++; } }
static void mwf_set_vel(rvi_wf_handle h, float vx, float vy, float vz) { mock_wf_ent *e = mwf_find(h); if (e) { e->vx = vx; e->vy = vy; e->vz = vz; e->mut_count++; } }
static void mwf_set_angvel(rvi_wf_handle h, float wx, float wy, float wz) { mock_wf_ent *e = mwf_find(h); if (e) { e->wx = wx; e->wy = wy; e->wz = wz; e->mut_count++; } }
static bool mwf_set_ent_grav(rvi_wf_handle h, bool on) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->grav = on; e->mut_count++; return true; }
static bool mwf_set_ent_dyn(rvi_wf_handle h, bool on) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->dyn = on; e->mut_count++; return true; }
static bool mwf_set_veh_hb(rvi_wf_handle h, bool on) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->hb = on; e->mut_count++; return true; }
static bool mwf_set_veh_grav(rvi_wf_handle h, bool on) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->grav = on; e->mut_count++; return true; }
static void mwf_stop_horn(rvi_wf_handle h) { mock_wf_ent *e = mwf_find(h); if (e) { e->horn_stops++; e->mut_count++; } }
static bool mwf_set_ragdoll(rvi_wf_handle h, bool on) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->ragdoll = on; e->mut_count++; return true; }
static bool mwf_set_ev_block(rvi_wf_handle h, bool on) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->ev_block = on; e->mut_count++; return true; }
static bool mwf_set_move_rate(rvi_wf_handle h, float r) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->move_rate = r; e->mut_count++; return true; }
static bool mwf_clear_move_rate(rvi_wf_handle h) { mock_wf_ent *e = mwf_find(h); if (!e) return false; e->move_rate = 1.0f; e->move_rate_clears++; e->mut_count++; return true; }
static void mwf_density_frame(void) { g_mwf.density_frames++; }
static void mwf_density_toggles(bool frozen) { g_mwf.density_toggles_frozen = frozen; }
static void mwf_ai_frame(void) { g_mwf.ai_frames++; }
static void mwf_walla(bool frozen) { g_mwf.walla_frozen = frozen; }
static void mwf_weather(bool frozen) { g_mwf.weather_frozen = frozen; }
static void mwf_ptfx(bool frozen) { g_mwf.ptfx_disabled = frozen; }
static bool mwf_save_clock(int *hh, int *mm, int *ss, int *dd, int *mo, int *yy, int *mspm) {
    *hh = 14; *mm = 30; *ss = 15; *dd = 5; *mo = 11; *yy = 2026; *mspm = g_mwf.ms_per_min;
    return true;
}
static void mwf_clock_pause(bool pause, int mspm) {
    g_mwf.clock_paused = pause;
    if (pause && mspm > 0) g_mwf.ms_per_min = mspm;
}
static void mwf_pin_clock(int hh, int mm, int ss, int dd, int mo, int yy) {
    (void)hh; (void)mm; (void)ss; (void)dd; (void)mo; (void)yy;
    g_mwf.clock_pins++;
}
static void mwf_restore_mspm(int saved) { g_mwf.ms_per_min = (saved > 0) ? saved : 5000; }

static const rvi_wf_ops MOCK_WF_OPS = {
    mwf_has_pool, mwf_world_get_all, mwf_now_us, mwf_emit_stats, mwf_log,
    mwf_player_ped, mwf_exists, mwf_get_model, mwf_get_coords,
    mwf_veh_using, mwf_veh_entering, mwf_veh_alt, mwf_in_any_veh,
    mwf_exiting, mwf_entering, mwf_jumping,
    mwf_get_vel, mwf_get_rotvel, mwf_set_freeze, mwf_set_vel, mwf_set_angvel,
    mwf_set_ent_grav, mwf_set_ent_dyn, mwf_set_veh_hb, mwf_set_veh_grav, mwf_stop_horn,
    mwf_set_ragdoll, mwf_set_ev_block, mwf_set_move_rate, mwf_clear_move_rate,
    mwf_density_frame, mwf_density_toggles, mwf_ai_frame, mwf_walla, mwf_weather, mwf_ptfx,
    mwf_save_clock, mwf_clock_pause, mwf_pin_clock, mwf_restore_mspm
};

static void test_world_freeze_engine(void) {
    /* 1. JSON parsing */
    rvi_wf_req req;
    CHECK(rvi_json_parse_world_freeze(
              "{\"active\":true,\"seq\":5,\"radius\":0,\"freeze_objects\":true,\"freeze_pickups\":false,"
              "\"freeze_weather\":true,\"freeze_density\":true,\"freeze_dynamic\":false,\"restore_vel\":true,"
              "\"slowmo_scale\":0.5,\"player_ped\":\"01000000000000000101000000000000\",\"player_veh\":\"\"}", &req) &&
          req.active && req.seq == 5u && req.radius == 0.0f && req.freeze_objects && !req.freeze_pickups &&
          req.slowmo_scale == 0.5f && req.player_ped.a == 1u && req.player_veh.a == 0u,
          "parse world_freeze JSON");
    CHECK(rvi_json_parse_world_freeze("{\"active\":true,\"radius\":2.0,\"slowmo_scale\":0.01}", &req) &&
          req.radius == RVI_WF_MIN_RADIUS && req.slowmo_scale == 0.05f,
          "world_freeze clamps radius & slowmo_scale");
    CHECK(!rvi_json_parse_world_freeze("{\"seq\":1}", &req), "reject missing active");
    CHECK(!rvi_json_parse_world_freeze("{\"active\":true,\"player_ped\":\"bad\"}", &req), "reject bad player_ped hex");
    CHECK(!rvi_json_parse_world_freeze("{\"active\":true,\"radius\":-1}", &req), "reject negative radius");

    /* 2. Full 4-pool freeze, model-reuse guard, player/car-exit exemption, clean restore */
    mwf_reset();
    mock_wf_ent *p_ped = mwf_add(RVI_WF_KIND_PED, 1u, 0xAAAAu, 0.0f, 0.0f, 0.0f);
    mock_wf_ent *p_car = mwf_add(RVI_WF_KIND_VEH, 2u, 0xBBBBu, 1.0f, 10.0f, 0.0f);
    mock_wf_ent *npc   = mwf_add(RVI_WF_KIND_PED, 3u, 0xCCCCu, 5.0f, 2.0f, 0.0f);
    mock_wf_ent *car   = mwf_add(RVI_WF_KIND_VEH, 4u, 0xDDDDu, 10.0f, 25.0f, 3.0f);
    mock_wf_ent *obj   = mwf_add(RVI_WF_KIND_OBJ, 5u, 0xEEEEu, 15.0f, 7.0f, 1.5f);
    mock_wf_ent *pkp   = mwf_add(RVI_WF_KIND_PKP, 6u, 0xFFFFu, 20.0f, 1.0f, 0.0f);
    mock_wf_ent *far_v = mwf_add(RVI_WF_KIND_VEH, 7u, 0x7777u, 200.0f, 15.0f, 0.0f);
    (void)far_v;

    g_mwf.player_ped = p_ped->h;
    g_mwf.veh_using_cur = p_car->h;
    g_mwf.veh_using_last = p_car->h;

    memset(&req, 0, sizeof(req));
    req.active = true; req.seq = 1u; req.radius = 0.0f;
    req.freeze_objects = true; req.freeze_pickups = true;
    req.freeze_weather = true; req.freeze_density = true;
    req.freeze_dynamic = false; req.restore_vel = true; req.slowmo_scale = 0.5f;

    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 1000u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 1000u);

    CHECK(!p_ped->frozen && !p_car->frozen, "player ped & active car exempt");
    CHECK(npc->frozen && !npc->ragdoll && npc->ev_block && npc->move_rate == 0.0f && npc->dyn, "npc frozen (dynamic untouched)");
    CHECK(car->frozen && car->hb && !car->grav && car->horn_stops == 1 && car->vx == 0.0f && car->wx == 0.0f, "world car frozen + horn stopped");
    CHECK(obj->frozen && !obj->grav && obj->vx == 0.0f && obj->wx == 0.0f, "object frozen + zeroed");
    CHECK(pkp->frozen && !pkp->grav && pkp->vx == 0.0f, "pickup frozen + zeroed");
    CHECK(g_mwf.density_toggles_frozen && g_mwf.walla_frozen && g_mwf.weather_frozen &&
          g_mwf.clock_paused && g_mwf.ptfx_disabled && g_mwf.ms_per_min == 0x7FFFFFFF &&
          g_mwf.density_frames == 1 && g_mwf.ai_frames == 1 && g_mwf.clock_pins == 1,
          "all global freeze layers applied");
    CHECK(strstr(g_mwf.last_stats, "\"veh\":2,\"ped\":1,\"obj\":1,\"pkp\":1") != NULL, "stats counts exact 4 pools");

    /* Car-exit grace (slowmo_scale=0.5 -> 5000ms grace!): player exits p_car at t=1100 */
    g_mwf.veh_using_cur = (rvi_wf_handle){ 0u, 0u };
    g_mwf.exiting = true;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 1100u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 1100u);
    CHECK(!p_car->frozen, "exiting car stays exempt");
    g_mwf.exiting = false;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 5900u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 5900u);
    CHECK(!p_car->frozen, "car remains exempt during scaled 5000ms grace");

    /* Entering a previously frozen car unfreezes it with ZERO velocity, grav=true, hb=false! */
    g_mwf.veh_entering = car->h;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 6200u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 6200u);
    CHECK(!car->frozen && car->grav && !car->hb && car->vx == 0.0f && car->wx == 0.0f,
          "entering frozen car unfreezes with zero velocity & restored grav/hb");
    CHECK(p_car->frozen, "old exited car freezes after scaled grace elapsed");

    /* Recycled slot guard: obj handle reused with new model must NOT be mutated! */
    obj->model = 0x9999u;
    int muts_before = obj->mut_count;
    req.active = false; req.restore_vel = true;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 6300u);
    CHECK(obj->mut_count == muts_before, "reused slot with changed model skipped with zero mutations");

    /* Clean restore verifies velocity, ped flags, pkp grav, and globals restored */
    CHECK(!npc->frozen && npc->ragdoll && !npc->ev_block && npc->move_rate == 1.0f && npc->move_rate_clears == 1 && npc->vx == 2.0f,
          "npc cleanly restored incl clear_move_rate & vel");
    CHECK(!pkp->frozen && pkp->grav && pkp->vx == 1.0f, "pickup restored");
    CHECK(!p_car->frozen && p_car->grav && !p_car->hb && p_car->vx == 10.0f, "exited car restored with saved vel");
    CHECK(!g_mwf.density_toggles_frozen && !g_mwf.walla_frozen && !g_mwf.weather_frozen &&
          !g_mwf.clock_paused && !g_mwf.ptfx_disabled && g_mwf.ms_per_min == 5000,
          "all global freeze layers restored cleanly");

    /* 3. Watchdog expiry (+501ms) auto-releases with ZERO velocity */
    mwf_reset();
    mock_wf_ent *wc = mwf_add(RVI_WF_KIND_VEH, 10u, 0x1111u, 10.0f, 33.0f, 4.0f);
    req.active = true; req.seq = 9u; req.restore_vel = true; req.freeze_dynamic = true;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 2000u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 2000u);
    CHECK(wc->frozen && !wc->dyn, "watchdog setup entity frozen & non-dynamic");
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 2501u);
    CHECK(!g_test_wf_st.active && !wc->frozen && wc->dyn && wc->grav && !wc->hb && wc->vx == 0.0f && wc->wx == 0.0f,
          "watchdog expiry releases cleanly with zero velocity");
    CHECK(g_mwf.watchdog_logs == 1 && strstr(g_mwf.last_stats, "\"watchdog\":true") != NULL,
          "watchdog stats and log emitted");

    /* 4. Radius > 0 skips far entities & no_world_api fails cleanly */
    mwf_reset();
    mock_wf_ent *near_v = mwf_add(RVI_WF_KIND_VEH, 11u, 0x2222u, 10.0f, 5.0f, 0.0f);
    mock_wf_ent *dist_v = mwf_add(RVI_WF_KIND_VEH, 12u, 0x3333u, 100.0f, 5.0f, 0.0f);
    g_mwf.player_ped = mwf_add(RVI_WF_KIND_PED, 1u, 0xAAAAu, 0.0f, 0.0f, 0.0f)->h;
    req.active = true; req.radius = 50.0f; req.freeze_dynamic = false;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 3000u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 3000u);
    CHECK(near_v->frozen && !dist_v->frozen, "radius sphere freezes near and skips far");
    near_v->x = 80.0f;
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 3150u);
    CHECK(!near_v->frozen && near_v->vx == 5.0f, "entity leaving radius sphere restored cleanly");

    /* Alt vehicle getter exemption when is_in_any_veh && !veh_using_cur */
    mwf_reset();
    g_mwf.player_ped = mwf_add(RVI_WF_KIND_PED, 1u, 0xAAAAu, 0.0f, 0.0f, 0.0f)->h;
    mock_wf_ent *alt_v = mwf_add(RVI_WF_KIND_VEH, 20u, 0x4444u, 0.0f, 12.0f, 0.0f);
    g_mwf.in_any_veh = true;
    g_mwf.veh_alt = alt_v->h;
    req.active = true; req.radius = 0.0f;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 4000u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 4000u);
    CHECK(!alt_v->frozen, "alt vehicle getter exempts driving car when GET_VEHICLE_PED_IS_USING returns null");

    /* Mid-session toggle off freeze_objects releases objects without releasing vehicles */
    mock_wf_ent *sv = mwf_add(RVI_WF_KIND_VEH, 21u, 0x5555u, 10.0f, 9.0f, 0.0f);
    mock_wf_ent *so = mwf_add(RVI_WF_KIND_OBJ, 22u, 0x6666u, 10.0f, 4.0f, 0.0f);
    req.freeze_objects = true;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 4100u);
    rvi_wf_tick(&MOCK_WF_OPS, &g_test_wf_st, 4100u);
    CHECK(sv->frozen && so->frozen, "both veh and obj frozen before toggle");
    req.freeze_objects = false;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 4150u);
    CHECK(sv->frozen && !so->frozen && so->grav && so->vx == 4.0f, "disabling freeze_objects restores only objects");

    /* Unavailable pool API reports explicit error */
    mwf_reset();
    g_mwf.has_pool = false;
    rvi_wf_apply_cmd(&MOCK_WF_OPS, &g_test_wf_st, &req, 5000u);
    CHECK(!g_test_wf_st.active && strstr(g_mwf.last_stats, "\"ok\":false") != NULL &&
          strstr(g_mwf.last_stats, "no_world_api") != NULL, "missing pool API reports no_world_api");

    /* Check static BSS size stays lean (< 512 KiB) */
    CHECK(sizeof(rvi_wf_state) < 524288u, "rvi_wf_state static BSS < 512 KiB");
}

int main(void) {
    test_json_escape_and_roundtrip();
    test_json_decode_cases();
    test_oversize_limits();
    test_path_builder_and_atomic_io();
    test_rename_failure_scenarios_and_unicode();
    test_menu_lock_and_world_scan_helpers();
    test_ui_mode_parser();
    test_vicemenu_registration_sync_and_callbacks();
    test_telemetry_contract();
    test_world_freeze_engine();

    printf("test_ini_bridge: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail == 0) ? 0 : 1;
}
