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

int main(void) {
    test_json_escape_and_roundtrip();
    test_json_decode_cases();
    test_oversize_limits();
    test_path_builder_and_atomic_io();
    test_rename_failure_scenarios_and_unicode();

    printf("test_ini_bridge: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail == 0) ? 0 : 1;
}
