#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <wchar.h>

/*
 * RewindVI_INI.asi — minimal plain-C11 ViceHook event bridge for atomic
 * read/write access to <mods>\scripts\RewindVI.ini.
 *
 * Guarantees:
 *   - ZERO game-memory hooks
 *   - ZERO native calls
 *   - ZERO background threads
 *   - ZERO heap allocations on the event path
 *   - Bounded JSON decoding/escaping and strict UTF-8 / non-NUL validation
 *   - Atomic temp-file + FlushFileBuffers + MoveFileExW/ReplaceFileW writes
 *     with unique temp names, bounded retry backoff, guarded in-place fallback
 *     for non-delete-sharing RW readers, and exact Win32 error reporting
 */

#define RVI_MAX_INI_BYTES     24576u
#define RVI_MAX_EVENT_BYTES   32000u
#define RVI_MAX_JSON_INPUT    32768u
#define RVI_JSON_MAX_DEPTH    32
#define RVI_PATH_CAP          1024u

typedef enum rvi_status {
    RVI_OK = 0,
    RVI_ERR_BAD_ARG,
    RVI_ERR_JSON,
    RVI_ERR_MISSING_INI,
    RVI_ERR_BAD_TYPE,
    RVI_ERR_NUL,
    RVI_ERR_UTF8,
    RVI_ERR_TOO_LARGE
} rvi_status;

static const char *rvi_status_err_code(rvi_status st) {
    switch (st) {
        case RVI_ERR_JSON:        return "bad_json";
        case RVI_ERR_MISSING_INI: return "missing_ini";
        case RVI_ERR_BAD_TYPE:    return "bad_type";
        case RVI_ERR_NUL:         return "embedded_nul";
        case RVI_ERR_UTF8:        return "invalid_utf8";
        case RVI_ERR_TOO_LARGE:   return "too_large";
        default:                  return "bad_arg";
    }
}

static size_t rvi_strnlen(const char *s, size_t max_len) {
    size_t i = 0;
    while (i < max_len && s[i] != '\0') {
        ++i;
    }
    return i;
}

static bool rvi_buf_append_bytes(char *dst, size_t dst_cap, size_t *pos, const char *src, size_t len) {
    if (*pos >= dst_cap || len >= dst_cap - *pos) {
        return false;
    }
    if (len > 0) {
        memcpy(dst + *pos, src, len);
        *pos += len;
    }
    dst[*pos] = '\0';
    return true;
}

static bool rvi_buf_append_cstr(char *dst, size_t dst_cap, size_t *pos, const char *s) {
    return rvi_buf_append_bytes(dst, dst_cap, pos, s, strlen(s));
}

static bool rvi_buf_append_char(char *dst, size_t dst_cap, size_t *pos, char ch) {
    if (*pos + 1u >= dst_cap) {
        return false;
    }
    dst[*pos] = ch;
    (*pos)++;
    dst[*pos] = '\0';
    return true;
}

static bool rvi_is_valid_utf8(const unsigned char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        unsigned char c0 = s[i];
        if (c0 <= 0x7Fu) {
            i += 1u;
        } else if (c0 >= 0xC2u && c0 <= 0xDFu) {
            if (i + 1u >= len) return false;
            unsigned char c1 = s[i + 1u];
            if ((c1 & 0xC0u) != 0x80u) return false;
            i += 2u;
        } else if (c0 == 0xE0u) {
            if (i + 2u >= len) return false;
            unsigned char c1 = s[i + 1u];
            unsigned char c2 = s[i + 2u];
            if (c1 < 0xA0u || c1 > 0xBFu || (c2 & 0xC0u) != 0x80u) return false;
            i += 3u;
        } else if ((c0 >= 0xE1u && c0 <= 0xECu) || c0 == 0xEEu || c0 == 0xEFu) {
            if (i + 2u >= len) return false;
            unsigned char c1 = s[i + 1u];
            unsigned char c2 = s[i + 2u];
            if ((c1 & 0xC0u) != 0x80u || (c2 & 0xC0u) != 0x80u) return false;
            i += 3u;
        } else if (c0 == 0xEDu) {
            if (i + 2u >= len) return false;
            unsigned char c1 = s[i + 1u];
            unsigned char c2 = s[i + 2u];
            if (c1 < 0x80u || c1 > 0x9Fu || (c2 & 0xC0u) != 0x80u) return false;
            i += 3u;
        } else if (c0 == 0xF0u) {
            if (i + 3u >= len) return false;
            unsigned char c1 = s[i + 1u];
            unsigned char c2 = s[i + 2u];
            unsigned char c3 = s[i + 3u];
            if (c1 < 0x90u || c1 > 0xBFu || (c2 & 0xC0u) != 0x80u || (c3 & 0xC0u) != 0x80u) return false;
            i += 4u;
        } else if (c0 >= 0xF1u && c0 <= 0xF3u) {
            if (i + 3u >= len) return false;
            unsigned char c1 = s[i + 1u];
            unsigned char c2 = s[i + 2u];
            unsigned char c3 = s[i + 3u];
            if ((c1 & 0xC0u) != 0x80u || (c2 & 0xC0u) != 0x80u || (c3 & 0xC0u) != 0x80u) return false;
            i += 4u;
        } else if (c0 == 0xF4u) {
            if (i + 3u >= len) return false;
            unsigned char c1 = s[i + 1u];
            unsigned char c2 = s[i + 2u];
            unsigned char c3 = s[i + 3u];
            if (c1 < 0x80u || c1 > 0x8Fu || (c2 & 0xC0u) != 0x80u || (c3 & 0xC0u) != 0x80u) return false;
            i += 4u;
        } else {
            return false;
        }
    }
    return true;
}

static bool rvi_has_nul(const char *s, size_t len) {
    return len > 0 && memchr(s, '\0', len) != NULL;
}

static rvi_status rvi_json_escape_append(
    const char *src,
    size_t src_len,
    char *dst,
    size_t dst_cap,
    size_t *io_pos
) {
    static const char HEX[] = "0123456789abcdef";

    if (!dst || dst_cap == 0 || !io_pos || (*io_pos >= dst_cap)) {
        return RVI_ERR_BAD_ARG;
    }
    if (!src && src_len > 0) {
        return RVI_ERR_BAD_ARG;
    }
    if (rvi_has_nul(src, src_len)) {
        return RVI_ERR_NUL;
    }
    if (!rvi_is_valid_utf8((const unsigned char *)src, src_len)) {
        return RVI_ERR_UTF8;
    }

    for (size_t i = 0; i < src_len; ++i) {
        unsigned char c = (unsigned char)src[i];
        if (c == '"') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\\"", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c == '\\') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\\\", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c == '\b') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\b", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c == '\f') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\f", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c == '\n') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\n", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c == '\r') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\r", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c == '\t') {
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, "\\t", 2u)) return RVI_ERR_TOO_LARGE;
        } else if (c < 0x20u) {
            char esc[6];
            esc[0] = '\\';
            esc[1] = 'u';
            esc[2] = '0';
            esc[3] = '0';
            esc[4] = HEX[(c >> 4u) & 0x0Fu];
            esc[5] = HEX[c & 0x0Fu];
            if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, esc, 6u)) return RVI_ERR_TOO_LARGE;
        } else {
            if (!rvi_buf_append_char(dst, dst_cap, io_pos, (char)c)) return RVI_ERR_TOO_LARGE;
        }
    }

    dst[*io_pos] = '\0';
    return RVI_OK;
}

typedef struct rvi_jcursor {
    const char *s;
    size_t len;
    size_t pos;
} rvi_jcursor;

static void rvi_j_skip_ws(rvi_jcursor *c) {
    while (c->pos < c->len) {
        char ch = c->s[c->pos];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            c->pos++;
        } else {
            break;
        }
    }
}

static bool rvi_hex_digit(char ch, uint32_t *out) {
    if (ch >= '0' && ch <= '9') {
        *out = (uint32_t)(ch - '0');
        return true;
    }
    if (ch >= 'a' && ch <= 'f') {
        *out = (uint32_t)(10 + (ch - 'a'));
        return true;
    }
    if (ch >= 'A' && ch <= 'F') {
        *out = (uint32_t)(10 + (ch - 'A'));
        return true;
    }
    return false;
}

static bool rvi_j_parse_hex4(rvi_jcursor *c, uint32_t *out) {
    uint32_t val = 0;
    if (c->len - c->pos < 4u) {
        return false;
    }
    for (int i = 0; i < 4; ++i) {
        uint32_t d = 0;
        if (!rvi_hex_digit(c->s[c->pos + (size_t)i], &d)) {
            return false;
        }
        val = (val << 4u) | d;
    }
    c->pos += 4u;
    *out = val;
    return true;
}

static rvi_status rvi_encode_utf8(uint32_t cp, char *dst, size_t dst_cap, size_t *io_pos) {
    char tmp[4];
    size_t n = 0;
    if (cp == 0u) {
        return RVI_ERR_NUL;
    }
    if (cp <= 0x7Fu) {
        tmp[0] = (char)cp;
        n = 1u;
    } else if (cp <= 0x7FFu) {
        tmp[0] = (char)(0xC0u | (cp >> 6u));
        tmp[1] = (char)(0x80u | (cp & 0x3Fu));
        n = 2u;
    } else if (cp <= 0xFFFFu) {
        if (cp >= 0xD800u && cp <= 0xDFFFu) {
            return RVI_ERR_JSON;
        }
        tmp[0] = (char)(0xE0u | (cp >> 12u));
        tmp[1] = (char)(0x80u | ((cp >> 6u) & 0x3Fu));
        tmp[2] = (char)(0x80u | (cp & 0x3Fu));
        n = 3u;
    } else if (cp <= 0x10FFFFu) {
        tmp[0] = (char)(0xF0u | (cp >> 18u));
        tmp[1] = (char)(0x80u | ((cp >> 12u) & 0x3Fu));
        tmp[2] = (char)(0x80u | ((cp >> 6u) & 0x3Fu));
        tmp[3] = (char)(0x80u | (cp & 0x3Fu));
        n = 4u;
    } else {
        return RVI_ERR_JSON;
    }
    return rvi_buf_append_bytes(dst, dst_cap, io_pos, tmp, n) ? RVI_OK : RVI_ERR_TOO_LARGE;
}

static rvi_status rvi_j_decode_string(
    rvi_jcursor *c,
    char *dst,
    size_t dst_cap,
    size_t *out_len,
    bool capture
) {
    size_t pos = 0;
    if (capture) {
        if (!dst || dst_cap == 0) {
            return RVI_ERR_BAD_ARG;
        }
        dst[0] = '\0';
    }
    if (c->pos >= c->len || c->s[c->pos] != '"') {
        return RVI_ERR_JSON;
    }
    c->pos++;

    while (c->pos < c->len) {
        unsigned char ch = (unsigned char)c->s[c->pos++];
        if (ch == '"') {
            if (capture) {
                if (!rvi_is_valid_utf8((const unsigned char *)dst, pos)) {
                    dst[0] = '\0';
                    return RVI_ERR_UTF8;
                }
                if (out_len) *out_len = pos;
            }
            return RVI_OK;
        }
        if (ch == '\0') {
            return RVI_ERR_NUL;
        }
        if (ch < 0x20u) {
            return RVI_ERR_JSON;
        }
        if (ch == '\\') {
            if (c->pos >= c->len) {
                return RVI_ERR_JSON;
            }
            char esc = c->s[c->pos++];
            char decoded = 0;
            switch (esc) {
                case '"':  decoded = '"';  break;
                case '\\': decoded = '\\'; break;
                case '/':  decoded = '/';  break;
                case 'b':  decoded = '\b'; break;
                case 'f':  decoded = '\f'; break;
                case 'n':  decoded = '\n'; break;
                case 'r':  decoded = '\r'; break;
                case 't':  decoded = '\t'; break;
                case 'u': {
                    uint32_t u1 = 0;
                    uint32_t cp = 0;
                    if (!rvi_j_parse_hex4(c, &u1)) {
                        return RVI_ERR_JSON;
                    }
                    if (u1 == 0u) {
                        return RVI_ERR_NUL;
                    }
                    if (u1 >= 0xD800u && u1 <= 0xDBFFu) {
                        uint32_t u2 = 0;
                        if (c->len - c->pos < 2u || c->s[c->pos] != '\\' || c->s[c->pos + 1u] != 'u') {
                            return RVI_ERR_JSON;
                        }
                        c->pos += 2u;
                        if (!rvi_j_parse_hex4(c, &u2) || u2 < 0xDC00u || u2 > 0xDFFFu) {
                            return RVI_ERR_JSON;
                        }
                        cp = 0x10000u + (((u1 - 0xD800u) << 10u) | (u2 - 0xDC00u));
                    } else if (u1 >= 0xDC00u && u1 <= 0xDFFFu) {
                        return RVI_ERR_JSON;
                    } else {
                        cp = u1;
                    }
                    if (capture) {
                        rvi_status st = rvi_encode_utf8(cp, dst, dst_cap, &pos);
                        if (st != RVI_OK) return st;
                    }
                    continue;
                }
                default:
                    return RVI_ERR_JSON;
            }
            if (capture) {
                if (!rvi_buf_append_char(dst, dst_cap, &pos, decoded)) {
                    return RVI_ERR_TOO_LARGE;
                }
            }
        } else {
            if (capture) {
                if (!rvi_buf_append_char(dst, dst_cap, &pos, (char)ch)) {
                    return RVI_ERR_TOO_LARGE;
                }
            }
        }
    }

    return RVI_ERR_JSON;
}

static bool rvi_j_match_lit(rvi_jcursor *c, const char *lit, size_t lit_len) {
    if (c->len - c->pos < lit_len) {
        return false;
    }
    if (memcmp(c->s + c->pos, lit, lit_len) != 0) {
        return false;
    }
    c->pos += lit_len;
    return true;
}

static rvi_status rvi_j_skip_number(rvi_jcursor *c) {
    if (c->pos < c->len && c->s[c->pos] == '-') {
        c->pos++;
    }
    if (c->pos >= c->len) {
        return RVI_ERR_JSON;
    }
    if (c->s[c->pos] == '0') {
        c->pos++;
    } else if (c->s[c->pos] >= '1' && c->s[c->pos] <= '9') {
        c->pos++;
        while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') {
            c->pos++;
        }
    } else {
        return RVI_ERR_JSON;
    }
    if (c->pos < c->len && c->s[c->pos] == '.') {
        c->pos++;
        if (c->pos >= c->len || c->s[c->pos] < '0' || c->s[c->pos] > '9') {
            return RVI_ERR_JSON;
        }
        while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') {
            c->pos++;
        }
    }
    if (c->pos < c->len && (c->s[c->pos] == 'e' || c->s[c->pos] == 'E')) {
        c->pos++;
        if (c->pos < c->len && (c->s[c->pos] == '+' || c->s[c->pos] == '-')) {
            c->pos++;
        }
        if (c->pos >= c->len || c->s[c->pos] < '0' || c->s[c->pos] > '9') {
            return RVI_ERR_JSON;
        }
        while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') {
            c->pos++;
        }
    }
    return RVI_OK;
}

static rvi_status rvi_j_skip_value(rvi_jcursor *c, int depth) {
    if (depth > RVI_JSON_MAX_DEPTH) {
        return RVI_ERR_JSON;
    }
    rvi_j_skip_ws(c);
    if (c->pos >= c->len) {
        return RVI_ERR_JSON;
    }
    char ch = c->s[c->pos];
    if (ch == '"') {
        return rvi_j_decode_string(c, NULL, 0, NULL, false);
    }
    if (ch == '{') {
        c->pos++;
        rvi_j_skip_ws(c);
        if (c->pos < c->len && c->s[c->pos] == '}') {
            c->pos++;
            return RVI_OK;
        }
        for (;;) {
            rvi_j_skip_ws(c);
            rvi_status st = rvi_j_decode_string(c, NULL, 0, NULL, false);
            if (st != RVI_OK) return st;
            rvi_j_skip_ws(c);
            if (c->pos >= c->len || c->s[c->pos] != ':') return RVI_ERR_JSON;
            c->pos++;
            st = rvi_j_skip_value(c, depth + 1);
            if (st != RVI_OK) return st;
            rvi_j_skip_ws(c);
            if (c->pos >= c->len) return RVI_ERR_JSON;
            if (c->s[c->pos] == '}') {
                c->pos++;
                return RVI_OK;
            }
            if (c->s[c->pos] != ',') return RVI_ERR_JSON;
            c->pos++;
        }
    }
    if (ch == '[') {
        c->pos++;
        rvi_j_skip_ws(c);
        if (c->pos < c->len && c->s[c->pos] == ']') {
            c->pos++;
            return RVI_OK;
        }
        for (;;) {
            rvi_status st = rvi_j_skip_value(c, depth + 1);
            if (st != RVI_OK) return st;
            rvi_j_skip_ws(c);
            if (c->pos >= c->len) return RVI_ERR_JSON;
            if (c->s[c->pos] == ']') {
                c->pos++;
                return RVI_OK;
            }
            if (c->s[c->pos] != ',') return RVI_ERR_JSON;
            c->pos++;
        }
    }
    if (ch == 't') {
        return rvi_j_match_lit(c, "true", 4u) ? RVI_OK : RVI_ERR_JSON;
    }
    if (ch == 'f') {
        return rvi_j_match_lit(c, "false", 5u) ? RVI_OK : RVI_ERR_JSON;
    }
    if (ch == 'n') {
        return rvi_j_match_lit(c, "null", 4u) ? RVI_OK : RVI_ERR_JSON;
    }
    if (ch == '-' || (ch >= '0' && ch <= '9')) {
        return rvi_j_skip_number(c);
    }
    return RVI_ERR_JSON;
}

static rvi_status rvi_json_extract_ini_len(
    const char *json,
    size_t json_len,
    char *dst,
    size_t dst_cap,
    size_t *out_len
) {
    if (!json || !dst || dst_cap == 0) {
        return RVI_ERR_BAD_ARG;
    }
    dst[0] = '\0';
    if (out_len) *out_len = 0;
    if (json_len > RVI_MAX_JSON_INPUT) {
        return RVI_ERR_TOO_LARGE;
    }

    rvi_jcursor c;
    c.s = json;
    c.len = json_len;
    c.pos = 0;

    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') {
        return RVI_ERR_JSON;
    }
    c.pos++;

    bool found_ini = false;
    size_t ini_len = 0;

    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') {
        c.pos++;
        rvi_j_skip_ws(&c);
        return (c.pos == c.len) ? RVI_ERR_MISSING_INI : RVI_ERR_JSON;
    }

    for (;;) {
        char key_buf[16];
        size_t key_len = 0;
        rvi_j_skip_ws(&c);
        size_t key_start = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key_buf, sizeof(key_buf), &key_len, true);
        bool is_ini = false;
        if (kst == RVI_OK) {
            is_ini = (key_len == 3u && memcmp(key_buf, "ini", 3u) == 0);
        } else if (kst == RVI_ERR_TOO_LARGE) {
            /* Key is longer than 15 bytes, so it cannot be "ini"; validate cleanly. */
            c.pos = key_start;
            kst = rvi_j_decode_string(&c, NULL, 0, NULL, false);
            if (kst != RVI_OK) {
                dst[0] = '\0';
                return kst;
            }
            is_ini = false;
        } else {
            dst[0] = '\0';
            return kst;
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') {
            dst[0] = '\0';
            return RVI_ERR_JSON;
        }
        c.pos++;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) {
            dst[0] = '\0';
            return RVI_ERR_JSON;
        }

        if (is_ini) {
            if (found_ini) {
                dst[0] = '\0';
                return RVI_ERR_JSON;
            }
            if (c.s[c.pos] != '"') {
                dst[0] = '\0';
                return RVI_ERR_BAD_TYPE;
            }
            rvi_status vst = rvi_j_decode_string(&c, dst, dst_cap, &ini_len, true);
            if (vst != RVI_OK) {
                dst[0] = '\0';
                return vst;
            }
            found_ini = true;
        } else {
            rvi_status sst = rvi_j_skip_value(&c, 1);
            if (sst != RVI_OK) {
                dst[0] = '\0';
                return sst;
            }
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) {
            dst[0] = '\0';
            return RVI_ERR_JSON;
        }
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') {
            dst[0] = '\0';
            return RVI_ERR_JSON;
        }
        c.pos++;
    }

    rvi_j_skip_ws(&c);
    if (c.pos != c.len) {
        dst[0] = '\0';
        return RVI_ERR_JSON;
    }
    if (!found_ini) {
        dst[0] = '\0';
        return RVI_ERR_MISSING_INI;
    }
    if (out_len) *out_len = ini_len;
    return RVI_OK;
}

static rvi_status rvi_json_extract_ini(
    const char *json,
    char *dst,
    size_t dst_cap,
    size_t *out_len
) {
    if (!json) {
        return RVI_ERR_BAD_ARG;
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len > RVI_MAX_JSON_INPUT) {
        return RVI_ERR_TOO_LARGE;
    }
    return rvi_json_extract_ini_len(json, len, dst, dst_cap, out_len);
}

static rvi_status rvi_format_loaded_ok(
    const char *raw,
    size_t raw_len,
    char *dst,
    size_t dst_cap,
    size_t *out_len
) {
    static const char PREFIX[] = "{\"ok\":true,\"exists\":true,\"ini\":\"";
    static const char SUFFIX[] = "\"}";
    size_t cap = dst_cap;
    size_t pos = 0;

    if (!dst || dst_cap == 0) {
        return RVI_ERR_BAD_ARG;
    }
    if (cap > RVI_MAX_EVENT_BYTES + 1u) {
        cap = RVI_MAX_EVENT_BYTES + 1u;
    }
    dst[0] = '\0';
    if (!rvi_buf_append_bytes(dst, cap, &pos, PREFIX, sizeof(PREFIX) - 1u)) {
        return RVI_ERR_TOO_LARGE;
    }
    rvi_status st = rvi_json_escape_append(raw, raw_len, dst, cap, &pos);
    if (st != RVI_OK) {
        dst[0] = '\0';
        if (out_len) *out_len = 0;
        return st;
    }
    if (!rvi_buf_append_bytes(dst, cap, &pos, SUFFIX, sizeof(SUFFIX) - 1u)) {
        dst[0] = '\0';
        if (out_len) *out_len = 0;
        return RVI_ERR_TOO_LARGE;
    }
    if (out_len) *out_len = pos;
    return RVI_OK;
}

static bool rvi_buf_append_u32_dec(char *dst, size_t dst_cap, size_t *pos, uint32_t v) {
    char tmp[16];
    size_t n = 0;
    if (v == 0u) {
        return rvi_buf_append_char(dst, dst_cap, pos, '0');
    }
    while (v > 0u && n < sizeof(tmp)) {
        tmp[n++] = (char)('0' + (v % 10u));
        v /= 10u;
    }
    while (n > 0u) {
        if (!rvi_buf_append_char(dst, dst_cap, pos, tmp[--n])) {
            return false;
        }
    }
    return true;
}

static bool rvi_format_err_json_win32(
    const char *prefix,
    const char *err_code,
    DWORD win32_err,
    char *dst,
    size_t dst_cap
) {
    size_t pos = 0;
    if (!dst || dst_cap == 0) {
        return false;
    }
    dst[0] = '\0';
    if (!rvi_buf_append_cstr(dst, dst_cap, &pos, prefix)) return false;
    if (!rvi_buf_append_cstr(dst, dst_cap, &pos, err_code)) return false;
    if (win32_err != 0u) {
        if (!rvi_buf_append_char(dst, dst_cap, &pos, ':')) return false;
        if (!rvi_buf_append_u32_dec(dst, dst_cap, &pos, (uint32_t)win32_err)) return false;
        if (!rvi_buf_append_cstr(dst, dst_cap, &pos, "\",\"win32\":")) return false;
        if (!rvi_buf_append_u32_dec(dst, dst_cap, &pos, (uint32_t)win32_err)) return false;
        if (!rvi_buf_append_char(dst, dst_cap, &pos, '}')) return false;
    } else {
        if (!rvi_buf_append_bytes(dst, dst_cap, &pos, "\"}", 2u)) return false;
    }
    return true;
}

static bool rvi_format_err_json(const char *prefix, const char *err_code, char *dst, size_t dst_cap) {
    return rvi_format_err_json_win32(prefix, err_code, 0u, dst, dst_cap);
}

static bool rvi_wpath_append(wchar_t *dst, size_t cap, size_t *io_len, const wchar_t *src) {
    size_t add = wcslen(src);
    if (*io_len >= cap || add >= cap - *io_len) {
        return false;
    }
    memcpy(dst + *io_len, src, add * sizeof(wchar_t));
    *io_len += add;
    dst[*io_len] = L'\0';
    return true;
}

static bool rvi_wpath_append_hex(wchar_t *dst, size_t cap, size_t *io_len, uint32_t val) {
    static const wchar_t HEX[] = L"0123456789abcdef";
    wchar_t tmp[8];
    size_t n = 0;
    if (val == 0u) {
        return rvi_wpath_append(dst, cap, io_len, L"0");
    }
    while (val > 0u && n < 8u) {
        tmp[n++] = HEX[val & 0x0Fu];
        val >>= 4u;
    }
    if (*io_len >= cap || n >= cap - *io_len) {
        return false;
    }
    while (n > 0u) {
        dst[(*io_len)++] = tmp[--n];
    }
    dst[*io_len] = L'\0';
    return true;
}

static bool rvi_build_paths_from_module(
    const wchar_t *mod_path,
    wchar_t *scripts_dir,
    size_t scripts_cap,
    wchar_t *ini_path,
    size_t ini_cap,
    wchar_t *tmp_path,
    size_t tmp_cap,
    wchar_t *vh_path,
    size_t vh_cap
) {
    if (!mod_path || !scripts_dir || !ini_path || !tmp_path || !vh_path) {
        return false;
    }
    size_t len = wcslen(mod_path);
    size_t slash = len;
    while (slash > 0) {
        wchar_t ch = mod_path[slash - 1u];
        if (ch == L'\\' || ch == L'/') {
            break;
        }
        slash--;
    }
    if (slash == 0 || slash >= scripts_cap || slash >= ini_cap || slash >= tmp_cap || slash >= vh_cap) {
        return false;
    }

    size_t s_len = slash;
    size_t i_len = slash;
    size_t t_len = slash;
    size_t v_len = slash;
    memcpy(scripts_dir, mod_path, slash * sizeof(wchar_t));
    memcpy(ini_path, mod_path, slash * sizeof(wchar_t));
    memcpy(tmp_path, mod_path, slash * sizeof(wchar_t));
    memcpy(vh_path, mod_path, slash * sizeof(wchar_t));
    scripts_dir[s_len] = L'\0';
    ini_path[i_len] = L'\0';
    tmp_path[t_len] = L'\0';
    vh_path[v_len] = L'\0';

    if (!rvi_wpath_append(scripts_dir, scripts_cap, &s_len, L"scripts")) return false;
    if (!rvi_wpath_append(ini_path, ini_cap, &i_len, L"scripts\\RewindVI.ini")) return false;
    if (!rvi_wpath_append(tmp_path, tmp_cap, &t_len, L"scripts\\RewindVI.ini.tmp")) return false;
    if (!rvi_wpath_append(vh_path, vh_cap, &v_len, L"ViceHook.dll")) return false;
    return true;
}

/* Short bounded backoff (~155 ms worst case, 0 ms happy path) for transient AV/indexer locks. */
static const DWORD RVI_RETRY_DELAYS_MS[] = { 5u, 10u, 15u, 25u, 40u, 60u };
#define RVI_RETRY_COUNT (sizeof(RVI_RETRY_DELAYS_MS) / sizeof(RVI_RETRY_DELAYS_MS[0]))

static volatile LONG g_tmp_seq = 0;

typedef enum rvi_write_method {
    RVI_WM_NONE = 0,
    RVI_WM_MOVE_WT,
    RVI_WM_MOVE,
    RVI_WM_REPLACE,
    RVI_WM_INPLACE
} rvi_write_method;

static bool rvi_is_retryable_win32(DWORD e) {
    return e == ERROR_SHARING_VIOLATION ||
           e == ERROR_ACCESS_DENIED ||
           e == ERROR_LOCK_VIOLATION ||
           e == ERROR_UNABLE_TO_MOVE_REPLACEMENT ||
           e == ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 ||
           e == ERROR_UNABLE_TO_REMOVE_REPLACED;
}

static bool rvi_is_share_retryable(DWORD e) {
    return e == ERROR_SHARING_VIOLATION || e == ERROR_LOCK_VIOLATION;
}

static void rvi_stat_path(const wchar_t *path, bool *out_exists, DWORD *out_attrs) {
    DWORD attrs = GetFileAttributesW(path);
    if (attrs == INVALID_FILE_ATTRIBUTES) {
        if (out_exists) *out_exists = false;
        if (out_attrs) *out_attrs = 0u;
        return;
    }
    if (out_exists) *out_exists = true;
    if (out_attrs) *out_attrs = attrs;
}

static bool rvi_ensure_dir_ex(const wchar_t *dir_path, DWORD *out_win32) {
    if (out_win32) *out_win32 = 0u;
    if (!dir_path || dir_path[0] == L'\0') {
        return false;
    }
    if (CreateDirectoryW(dir_path, NULL)) {
        return true;
    }
    DWORD err = GetLastError();
    if (err != ERROR_ALREADY_EXISTS) {
        if (out_win32) *out_win32 = err;
        return false;
    }
    DWORD attrs = GetFileAttributesW(dir_path);
    if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
        return true;
    }
    if (out_win32) *out_win32 = (attrs == INVALID_FILE_ATTRIBUTES) ? GetLastError() : ERROR_DIRECTORY;
    return false;
}

static bool rvi_build_unique_tmp_path(
    const wchar_t *ini_path,
    const wchar_t *fallback_tmp,
    uint32_t seq,
    wchar_t *out,
    size_t out_cap
) {
    if (!ini_path || !out || out_cap == 0) {
        return false;
    }
    size_t ini_len = wcslen(ini_path);
    bool has_long_prefix = (ini_len >= 4u &&
                            ini_path[0] == L'\\' && ini_path[1] == L'\\' &&
                            ini_path[2] == L'?' && ini_path[3] == L'\\');
    if ((ini_len + 24u < out_cap) && (has_long_prefix || ini_len < 235u)) {
        size_t pos = ini_len;
        memcpy(out, ini_path, ini_len * sizeof(wchar_t));
        out[pos] = L'\0';
        if (rvi_wpath_append(out, out_cap, &pos, L".") &&
            rvi_wpath_append_hex(out, out_cap, &pos, (uint32_t)GetCurrentProcessId()) &&
            rvi_wpath_append(out, out_cap, &pos, L".") &&
            rvi_wpath_append_hex(out, out_cap, &pos, seq) &&
            rvi_wpath_append(out, out_cap, &pos, L".tmp")) {
            return true;
        }
    }
    if (!fallback_tmp) {
        return false;
    }
    size_t fb_len = wcslen(fallback_tmp);
    if (fb_len >= out_cap) {
        return false;
    }
    memcpy(out, fallback_tmp, (fb_len + 1u) * sizeof(wchar_t));
    return true;
}

static bool rvi_write_all_handle(HANDLE h, const char *data, size_t len, DWORD *out_win32) {
    size_t written_total = 0;
    while (written_total < len) {
        DWORD chunk = (DWORD)((len - written_total) > 65536u ? 65536u : (len - written_total));
        DWORD put = 0;
        if (!WriteFile(h, data + written_total, chunk, &put, NULL)) {
            if (out_win32) *out_win32 = GetLastError();
            return false;
        }
        if (put == 0) {
            if (out_win32) *out_win32 = ERROR_WRITE_FAULT;
            return false;
        }
        written_total += (size_t)put;
    }
    return true;
}

static bool rvi_read_ini_file_ex(
    const wchar_t *ini_path,
    char *dst,
    size_t dst_cap,
    size_t *out_len,
    bool *out_exists,
    const char **out_err,
    DWORD *out_win32
) {
    if (out_len) *out_len = 0;
    if (out_exists) *out_exists = false;
    if (out_err) *out_err = NULL;
    if (out_win32) *out_win32 = 0u;
    if (!ini_path || !dst || dst_cap == 0) {
        if (out_err) *out_err = "path_error";
        return false;
    }
    dst[0] = '\0';

    HANDLE h = INVALID_HANDLE_VALUE;
    DWORD open_err = 0u;
    for (size_t attempt = 0; attempt <= 4u; ++attempt) {
        h = CreateFileW(
            ini_path,
            GENERIC_READ,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            NULL,
            OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL,
            NULL
        );
        if (h != INVALID_HANDLE_VALUE) {
            break;
        }
        open_err = GetLastError();
        if (open_err == ERROR_FILE_NOT_FOUND || open_err == ERROR_PATH_NOT_FOUND) {
            return true;
        }
        if (!rvi_is_share_retryable(open_err) || attempt >= 4u) {
            if (out_exists) *out_exists = true;
            if (out_err) *out_err = "read_failed";
            if (out_win32) *out_win32 = open_err;
            return false;
        }
        Sleep(RVI_RETRY_DELAYS_MS[attempt]);
    }

    if (out_exists) *out_exists = true;

    LARGE_INTEGER sz;
    if (!GetFileSizeEx(h, &sz)) {
        DWORD e = GetLastError();
        CloseHandle(h);
        if (out_err) *out_err = "read_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }
    if (sz.QuadPart < 0 || (unsigned long long)sz.QuadPart > RVI_MAX_INI_BYTES) {
        CloseHandle(h);
        if (out_err) *out_err = "too_large";
        return false;
    }

    size_t expected = (size_t)sz.QuadPart;
    if (expected >= dst_cap) {
        CloseHandle(h);
        if (out_err) *out_err = "too_large";
        return false;
    }

    size_t total = 0;
    while (total < expected) {
        DWORD chunk = (DWORD)((expected - total) > 65536u ? 65536u : (expected - total));
        DWORD got = 0;
        if (!ReadFile(h, dst + total, chunk, &got, NULL)) {
            DWORD e = GetLastError();
            CloseHandle(h);
            dst[0] = '\0';
            if (out_err) *out_err = "read_failed";
            if (out_win32) *out_win32 = e;
            return false;
        }
        if (got == 0) {
            break;
        }
        total += (size_t)got;
    }

    if (total == RVI_MAX_INI_BYTES) {
        unsigned char extra = 0;
        DWORD got = 0;
        if (ReadFile(h, &extra, 1u, &got, NULL) && got > 0) {
            CloseHandle(h);
            dst[0] = '\0';
            if (out_err) *out_err = "too_large";
            return false;
        }
    }

    CloseHandle(h);

    if (rvi_has_nul(dst, total)) {
        dst[0] = '\0';
        if (out_err) *out_err = "embedded_nul";
        return false;
    }

    if (total >= 3u &&
        (unsigned char)dst[0] == 0xEFu &&
        (unsigned char)dst[1] == 0xBBu &&
        (unsigned char)dst[2] == 0xBFu) {
        total -= 3u;
        if (total > 0) {
            memmove(dst, dst + 3u, total);
        }
    }

    dst[total] = '\0';
    if (!rvi_is_valid_utf8((const unsigned char *)dst, total)) {
        dst[0] = '\0';
        if (out_err) *out_err = "invalid_utf8";
        return false;
    }

    if (out_len) *out_len = total;
    return true;
}

#ifdef REWINDVI_BRIDGE_NO_DLLMAIN
static bool rvi_read_ini_file(
    const wchar_t *ini_path,
    char *dst,
    size_t dst_cap,
    size_t *out_len,
    bool *out_exists,
    const char **out_err
) {
    return rvi_read_ini_file_ex(ini_path, dst, dst_cap, out_len, out_exists, out_err, NULL);
}
#endif

/*
 * Guarded last-resort fallback when both MoveFileExW and ReplaceFileW fail
 * because another process holds ini_path open with FILE_SHARE_READ|FILE_SHARE_WRITE
 * (without FILE_SHARE_DELETE, e.g. C fopen("rb") or legacy editors).
 * Never runs on read-only files, directories, reparse points, exclusive locks,
 * or FILE_SHARE_READ-only handles.
 */
static bool rvi_write_inplace_fallback(
    const wchar_t *ini_path,
    const char *data,
    size_t len,
    const char **out_err,
    DWORD *out_win32
) {
    bool exists = false;
    DWORD attrs = 0u;
    rvi_stat_path(ini_path, &exists, &attrs);
    if (!exists || (attrs & (FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) {
        return false;
    }

    HANDLE hi = CreateFileW(
        ini_path,
        GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    if (hi == INVALID_HANDLE_VALUE) {
        return false;
    }

    BY_HANDLE_FILE_INFORMATION fi;
    if (!GetFileInformationByHandle(hi, &fi) ||
        (fi.dwFileAttributes & (FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) {
        CloseHandle(hi);
        return false;
    }

    LARGE_INTEGER zero;
    zero.QuadPart = 0;
    if (!SetFilePointerEx(hi, zero, NULL, FILE_BEGIN)) {
        DWORD e = GetLastError();
        CloseHandle(hi);
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }

    DWORD io_err = 0u;
    if (!rvi_write_all_handle(hi, data, len, &io_err)) {
        CloseHandle(hi);
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = io_err;
        return false;
    }

    if (!SetEndOfFile(hi)) {
        DWORD e = GetLastError();
        CloseHandle(hi);
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }

    if (!FlushFileBuffers(hi)) {
        DWORD e = GetLastError();
        CloseHandle(hi);
        if (out_err) *out_err = "flush_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }

    if (!CloseHandle(hi)) {
        DWORD e = GetLastError();
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }

    if (out_err) *out_err = NULL;
    if (out_win32) *out_win32 = 0u;
    return true;
}

static bool rvi_write_ini_atomic_ex(
    const wchar_t *scripts_dir,
    const wchar_t *ini_path,
    const wchar_t *tmp_path,
    const char *data,
    size_t len,
    const char **out_err,
    DWORD *out_win32,
    rvi_write_method *out_method
) {
    if (out_err) *out_err = NULL;
    if (out_win32) *out_win32 = 0u;
    if (out_method) *out_method = RVI_WM_NONE;
    if (!scripts_dir || !ini_path || !tmp_path || (!data && len > 0)) {
        if (out_err) *out_err = "path_error";
        return false;
    }
    if (len > RVI_MAX_INI_BYTES) {
        if (out_err) *out_err = "too_large";
        return false;
    }
    if (rvi_has_nul(data, len)) {
        if (out_err) *out_err = "embedded_nul";
        return false;
    }
    if (!rvi_is_valid_utf8((const unsigned char *)data, len)) {
        if (out_err) *out_err = "invalid_utf8";
        return false;
    }
    DWORD dir_err = 0u;
    if (!rvi_ensure_dir_ex(scripts_dir, &dir_err)) {
        if (out_err) *out_err = "mkdir_failed";
        if (out_win32) *out_win32 = dir_err;
        return false;
    }

    /* Fail fast without touching temp files when target is explicitly read-only or a directory. */
    {
        bool tgt_exists = false;
        DWORD tgt_attrs = 0u;
        rvi_stat_path(ini_path, &tgt_exists, &tgt_attrs);
        if (tgt_exists && (tgt_attrs & (FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY)) != 0) {
            if (out_err) *out_err = "rename_failed";
            if (out_win32) *out_win32 = ERROR_ACCESS_DENIED;
            return false;
        }
    }

    /* Use a unique temp filename in the same directory so concurrent/AV-held .tmp never collides. */
    wchar_t actual_tmp[RVI_PATH_CAP];
    HANDLE h = INVALID_HANDLE_VALUE;
    DWORD create_err = 0u;
    bool using_unique = false;

    for (size_t i = 0; i < 4u; ++i) {
        uint32_t seq = (uint32_t)InterlockedIncrement(&g_tmp_seq);
        if (!rvi_build_unique_tmp_path(ini_path, tmp_path, seq, actual_tmp, RVI_PATH_CAP)) {
            if (out_err) *out_err = "path_error";
            return false;
        }
        using_unique = (wcscmp(actual_tmp, tmp_path) != 0);
        h = CreateFileW(
            actual_tmp,
            GENERIC_WRITE,
            0,
            NULL,
            using_unique ? CREATE_NEW : CREATE_ALWAYS,
            FILE_ATTRIBUTE_NORMAL,
            NULL
        );
        if (h != INVALID_HANDLE_VALUE) {
            break;
        }
        create_err = GetLastError();
        if (using_unique && (create_err == ERROR_FILE_EXISTS || create_err == ERROR_ALREADY_EXISTS || rvi_is_share_retryable(create_err))) {
            continue;
        }
        if (!using_unique && rvi_is_share_retryable(create_err) && i < 3u) {
            Sleep(RVI_RETRY_DELAYS_MS[i]);
            continue;
        }
        break;
    }

    if (h == INVALID_HANDLE_VALUE) {
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = create_err;
        return false;
    }

    DWORD io_err = 0u;
    if (!rvi_write_all_handle(h, data, len, &io_err)) {
        CloseHandle(h);
        DeleteFileW(actual_tmp);
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = io_err;
        return false;
    }

    if (!FlushFileBuffers(h)) {
        DWORD e = GetLastError();
        CloseHandle(h);
        DeleteFileW(actual_tmp);
        if (out_err) *out_err = "flush_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }

    if (!CloseHandle(h)) {
        DWORD e = GetLastError();
        DeleteFileW(actual_tmp);
        if (out_err) *out_err = "write_failed";
        if (out_win32) *out_win32 = e;
        return false;
    }

    /*
     * Commit actual_tmp -> ini_path:
     *   1. MoveFileExW(REPLACE_EXISTING | WRITE_THROUGH) — fast atomic happy path.
     *   2. ReplaceFileW — succeeds atomically even when a reader holds ini_path open
     *      with FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE (where MoveFileExW
     *      returns ERROR_ACCESS_DENIED=5 on Windows NTFS!).
     *   3. MoveFileExW(REPLACE_EXISTING) — fallback if filter driver rejects WRITE_THROUGH
     *      (data is already flushed via FlushFileBuffers above).
     *   4. Bounded retry backoff for transient AV/SearchIndexer sharing locks.
     */
    DWORD last_err = 0u;
    for (size_t attempt = 0; attempt <= RVI_RETRY_COUNT; ++attempt) {
        if (MoveFileExW(actual_tmp, ini_path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            if (out_method) *out_method = RVI_WM_MOVE_WT;
            return true;
        }
        DWORD move_err = GetLastError();
        last_err = move_err;

        bool tgt_exists = false;
        DWORD tgt_attrs = 0u;
        rvi_stat_path(ini_path, &tgt_exists, &tgt_attrs);
        if (tgt_exists && (tgt_attrs & (FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY)) != 0) {
            last_err = (move_err != 0u) ? move_err : ERROR_ACCESS_DENIED;
            break;
        }

        if (tgt_exists &&
            (rvi_is_retryable_win32(move_err) || move_err == ERROR_INVALID_PARAMETER || move_err == ERROR_NOT_SUPPORTED)) {
            if (ReplaceFileW(ini_path, actual_tmp, NULL, REPLACEFILE_IGNORE_MERGE_ERRORS, NULL, NULL)) {
                if (out_method) *out_method = RVI_WM_REPLACE;
                return true;
            }
            DWORD rep_err = GetLastError();
            if (rep_err != 0u && rep_err != ERROR_FILE_NOT_FOUND) {
                last_err = rep_err;
            }
        }

        if (!tgt_exists || move_err == ERROR_INVALID_PARAMETER || move_err == ERROR_NOT_SUPPORTED) {
            if (MoveFileExW(actual_tmp, ini_path, MOVEFILE_REPLACE_EXISTING)) {
                if (out_method) *out_method = RVI_WM_MOVE;
                return true;
            }
            DWORD m2_err = GetLastError();
            if (m2_err != 0u) {
                last_err = m2_err;
            }
        }

        if (!rvi_is_retryable_win32(last_err) || attempt >= RVI_RETRY_COUNT) {
            break;
        }
        Sleep(RVI_RETRY_DELAYS_MS[attempt]);
    }

    if (rvi_is_retryable_win32(last_err)) {
        const char *fb_err = NULL;
        DWORD fb_win32 = 0u;
        if (rvi_write_inplace_fallback(ini_path, data, len, &fb_err, &fb_win32)) {
            DeleteFileW(actual_tmp);
            if (out_method) *out_method = RVI_WM_INPLACE;
            return true;
        }
        if (fb_err != NULL) {
            DeleteFileW(actual_tmp);
            if (out_err) *out_err = fb_err;
            if (out_win32) *out_win32 = fb_win32;
            return false;
        }
    }

    DeleteFileW(actual_tmp);
    if (out_err) *out_err = "rename_failed";
    if (out_win32) *out_win32 = last_err;
    return false;
}

#ifdef REWINDVI_BRIDGE_NO_DLLMAIN
static bool rvi_write_ini_atomic(
    const wchar_t *scripts_dir,
    const wchar_t *ini_path,
    const wchar_t *tmp_path,
    const char *data,
    size_t len,
    const char **out_err
) {
    return rvi_write_ini_atomic_ex(scripts_dir, ini_path, tmp_path, data, len, out_err, NULL, NULL);
}
#endif

#ifndef REWINDVI_BRIDGE_NO_DLLMAIN

/* ---- ViceHook C11 ABI (sdk/inc/main.h) ---- */
typedef void (*VhEventHandler)(const char *name, const char *json, void *ctx);
typedef int  (*PFN_eventSubscribe)(HMODULE module, const char *name, VhEventHandler handler, void *ctx);
typedef BOOL (*PFN_eventUnsubscribe)(int id);
typedef BOOL (*PFN_eventEmit)(const char *name, const char *json);
typedef void (*PFN_scriptRegister)(HMODULE module, void (*main)(void));
typedef void (*PFN_scriptUnregister)(HMODULE module);
typedef void (*PFN_scriptWait)(DWORD ms);
typedef void (*PFN_unloadHandlerRegister)(HMODULE module, void (*handler)(void));
typedef void (*PFN_logLine)(const char *utf8);

typedef struct vh_api {
    PFN_scriptRegister        scriptRegister;
    PFN_scriptUnregister      scriptUnregister;
    PFN_scriptWait            scriptWait;
    PFN_unloadHandlerRegister unloadHandlerRegister;
    PFN_eventSubscribe        eventSubscribe;
    PFN_eventUnsubscribe      eventUnsubscribe;
    PFN_eventEmit             eventEmit;
    PFN_logLine               logLine;
} vh_api;

static HMODULE g_hMod = NULL;
static vh_api  g_vh = {0};

static wchar_t g_scripts_dir[RVI_PATH_CAP];
static wchar_t g_ini_path[RVI_PATH_CAP];
static wchar_t g_tmp_path[RVI_PATH_CAP];
static wchar_t g_vh_path[RVI_PATH_CAP];

static volatile LONG g_stopping = 0;
static volatile LONG g_registered = 0;
static volatile LONG g_sub_load = 0;
static volatile LONG g_sub_save = 0;

/* Recursive lock guards static buffers across threads and synchronous eventEmit re-entrancy. */
static INIT_ONCE        g_cs_once = INIT_ONCE_STATIC_INIT;
static CRITICAL_SECTION g_io_cs;
static volatile LONG    g_cs_ready = 0;
static volatile LONG    g_logged_fallback = 0;

/* Script-thread-only static buffers (avoids fiber stack pressure and malloc). */
static char g_ini_buf[RVI_MAX_INI_BYTES + 1u];
static char g_evt_buf[RVI_MAX_EVENT_BYTES + 1u];

static BOOL CALLBACK rvi_init_cs_cb(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once;
    (void)param;
    (void)ctx;
    InitializeCriticalSection(&g_io_cs);
    InterlockedExchange(&g_cs_ready, 1);
    return TRUE;
}

static void rvi_lock_io(void) {
    (void)InitOnceExecuteOnce(&g_cs_once, rvi_init_cs_cb, NULL, NULL);
    EnterCriticalSection(&g_io_cs);
}

static void rvi_unlock_io(void) {
    LeaveCriticalSection(&g_io_cs);
}

static void rvi_log_save_err(const char *err, DWORD win32_err) {
    if (!g_vh.logLine) {
        return;
    }
    char msg[128];
    size_t pos = 0;
    msg[0] = '\0';
    if (!rvi_buf_append_cstr(msg, sizeof(msg), &pos, "[RewindVI_INI] save failed: ")) return;
    if (!rvi_buf_append_cstr(msg, sizeof(msg), &pos, err ? err : "write_failed")) return;
    if (win32_err != 0u) {
        if (!rvi_buf_append_cstr(msg, sizeof(msg), &pos, " (win32=")) return;
        if (!rvi_buf_append_u32_dec(msg, sizeof(msg), &pos, (uint32_t)win32_err)) return;
        if (!rvi_buf_append_char(msg, sizeof(msg), &pos, ')')) return;
    }
    g_vh.logLine(msg);
}

static void rvi_log_fallback_once(rvi_write_method method) {
    if (!g_vh.logLine || method == RVI_WM_NONE || method == RVI_WM_MOVE_WT) {
        return;
    }
    LONG bit = (LONG)(1u << (unsigned)method);
    LONG prev = 0;
    do {
        prev = InterlockedCompareExchange(&g_logged_fallback, 0, 0);
        if ((prev & bit) != 0) {
            return;
        }
    } while (InterlockedCompareExchange(&g_logged_fallback, prev | bit, prev) != prev);

    if (method == RVI_WM_REPLACE) {
        g_vh.logLine("[RewindVI_INI] save used atomic ReplaceFileW fallback");
    } else if (method == RVI_WM_MOVE) {
        g_vh.logLine("[RewindVI_INI] save used MoveFileExW without WRITE_THROUGH fallback");
    } else if (method == RVI_WM_INPLACE) {
        g_vh.logLine("[RewindVI_INI] save used in-place fallback (external reader lacks FILE_SHARE_DELETE)");
    }
}

static bool rvi_load_proc(HMODULE mod, const char *name, void *out_fn_ptr) {
    FARPROC fp = GetProcAddress(mod, name);
    if (!fp) {
        return false;
    }
    memcpy(out_fn_ptr, &fp, sizeof(fp));
    return true;
}

static bool rvi_bind_vicehook(void) {
    HMODULE vh = GetModuleHandleW(g_vh_path);
    if (!vh) {
        vh = GetModuleHandleW(L"ViceHook.dll");
    }
    if (!vh) {
        return false;
    }

    vh_api api = {0};
    if (!rvi_load_proc(vh, "scriptRegister", &api.scriptRegister) ||
        !rvi_load_proc(vh, "scriptUnregister", &api.scriptUnregister) ||
        !rvi_load_proc(vh, "scriptWait", &api.scriptWait) ||
        !rvi_load_proc(vh, "unloadHandlerRegister", &api.unloadHandlerRegister) ||
        !rvi_load_proc(vh, "eventSubscribe", &api.eventSubscribe) ||
        !rvi_load_proc(vh, "eventUnsubscribe", &api.eventUnsubscribe) ||
        !rvi_load_proc(vh, "eventEmit", &api.eventEmit)) {
        return false;
    }
    (void)rvi_load_proc(vh, "logLine", &api.logLine);
    g_vh = api;
    return true;
}

static void rvi_unsubscribe_all(void) {
    if (!g_vh.eventUnsubscribe) {
        return;
    }
    LONG id_load = InterlockedExchange(&g_sub_load, 0);
    if (id_load > 0) {
        (void)g_vh.eventUnsubscribe((int)id_load);
    }
    LONG id_save = InterlockedExchange(&g_sub_save, 0);
    if (id_save > 0) {
        (void)g_vh.eventUnsubscribe((int)id_save);
    }
}

static void rvi_on_ini_load(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)json;
    (void)ctx;

    if (!g_vh.eventEmit || InterlockedCompareExchange(&g_stopping, 0, 0) != 0) {
        return;
    }

    rvi_lock_io();
    size_t ini_len = 0;
    bool exists = false;
    const char *err = NULL;
    DWORD win32_err = 0u;
    if (!rvi_read_ini_file_ex(g_ini_path, g_ini_buf, sizeof(g_ini_buf), &ini_len, &exists, &err, &win32_err)) {
        if (rvi_format_err_json_win32("{\"ok\":false,\"exists\":true,\"err\":\"",
                                      err ? err : "read_failed",
                                      win32_err,
                                      g_evt_buf, sizeof(g_evt_buf))) {
            (void)g_vh.eventEmit("rewindvi:ini_loaded", g_evt_buf);
        }
        rvi_unlock_io();
        return;
    }

    if (!exists) {
        (void)g_vh.eventEmit("rewindvi:ini_loaded", "{\"ok\":true,\"exists\":false,\"ini\":\"\"}");
        rvi_unlock_io();
        return;
    }

    size_t evt_len = 0;
    rvi_status st = rvi_format_loaded_ok(g_ini_buf, ini_len, g_evt_buf, sizeof(g_evt_buf), &evt_len);
    if (st != RVI_OK) {
        if (rvi_format_err_json("{\"ok\":false,\"exists\":true,\"err\":\"",
                                rvi_status_err_code(st),
                                g_evt_buf, sizeof(g_evt_buf))) {
            (void)g_vh.eventEmit("rewindvi:ini_loaded", g_evt_buf);
        }
        rvi_unlock_io();
        return;
    }

    (void)g_vh.eventEmit("rewindvi:ini_loaded", g_evt_buf);
    rvi_unlock_io();
}

static void rvi_on_ini_save(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;

    if (!g_vh.eventEmit || InterlockedCompareExchange(&g_stopping, 0, 0) != 0) {
        return;
    }

    if (!json) {
        (void)g_vh.eventEmit("rewindvi:ini_saved", "{\"ok\":false,\"err\":\"bad_json\"}");
        return;
    }

    rvi_lock_io();
    size_t ini_len = 0;
    rvi_status st = rvi_json_extract_ini(json, g_ini_buf, sizeof(g_ini_buf), &ini_len);
    if (st != RVI_OK) {
        if (rvi_format_err_json("{\"ok\":false,\"err\":\"",
                                rvi_status_err_code(st),
                                g_evt_buf, sizeof(g_evt_buf))) {
            (void)g_vh.eventEmit("rewindvi:ini_saved", g_evt_buf);
        }
        rvi_unlock_io();
        return;
    }

    const char *err = NULL;
    DWORD win32_err = 0u;
    rvi_write_method method = RVI_WM_NONE;
    if (!rvi_write_ini_atomic_ex(g_scripts_dir, g_ini_path, g_tmp_path, g_ini_buf, ini_len, &err, &win32_err, &method)) {
        rvi_log_save_err(err, win32_err);
        if (rvi_format_err_json_win32("{\"ok\":false,\"err\":\"",
                                      err ? err : "write_failed",
                                      win32_err,
                                      g_evt_buf, sizeof(g_evt_buf))) {
            (void)g_vh.eventEmit("rewindvi:ini_saved", g_evt_buf);
        }
        rvi_unlock_io();
        return;
    }

    rvi_log_fallback_once(method);
    (void)g_vh.eventEmit("rewindvi:ini_saved", "{\"ok\":true}");
    rvi_unlock_io();
}

static void rvi_subscribe_all(void) {
    if (!g_vh.eventSubscribe || !g_vh.eventUnsubscribe) {
        return;
    }
    if (InterlockedCompareExchange(&g_sub_load, 0, 0) == 0) {
        int id = g_vh.eventSubscribe(g_hMod, "rewindvi:ini_load", rvi_on_ini_load, NULL);
        if (id > 0) {
            if (InterlockedCompareExchange(&g_sub_load, (LONG)id, 0) != 0) {
                (void)g_vh.eventUnsubscribe(id);
            }
        }
    }
    if (InterlockedCompareExchange(&g_sub_save, 0, 0) == 0) {
        int id = g_vh.eventSubscribe(g_hMod, "rewindvi:ini_save", rvi_on_ini_save, NULL);
        if (id > 0) {
            if (InterlockedCompareExchange(&g_sub_save, (LONG)id, 0) != 0) {
                (void)g_vh.eventUnsubscribe(id);
            }
        }
    }
}

static void rvi_on_unload(void) {
    InterlockedExchange(&g_stopping, 1);
    rvi_unsubscribe_all();
}

static void rvi_script_main(void) {
    if (InterlockedCompareExchange(&g_stopping, 0, 0) != 0) {
        return;
    }

    rvi_subscribe_all();
    if (g_vh.logLine) {
        g_vh.logLine("[RewindVI_INI] ready (scripts\\RewindVI.ini)");
    }
    if (g_vh.eventEmit) {
        (void)g_vh.eventEmit("rewindvi:ini_ready", "{\"ok\":true,\"path\":\"scripts\\\\RewindVI.ini\"}");
    }

    while (InterlockedCompareExchange(&g_stopping, 0, 0) == 0) {
        g_vh.scriptWait(250u);
    }

    rvi_unsubscribe_all();
}

BOOL WINAPI DllMain(HINSTANCE hMod, DWORD reason, LPVOID lpReserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        wchar_t mod_path[RVI_PATH_CAP];
        g_hMod = hMod;
        DisableThreadLibraryCalls(hMod);

        DWORD len = GetModuleFileNameW(hMod, mod_path, (DWORD)RVI_PATH_CAP);
        if (len == 0 || len >= (DWORD)RVI_PATH_CAP) {
            return TRUE;
        }
        mod_path[len] = L'\0';

        if (!rvi_build_paths_from_module(
                mod_path,
                g_scripts_dir, RVI_PATH_CAP,
                g_ini_path, RVI_PATH_CAP,
                g_tmp_path, RVI_PATH_CAP,
                g_vh_path, RVI_PATH_CAP)) {
            return TRUE;
        }

        if (!rvi_bind_vicehook()) {
            return TRUE;
        }

        InterlockedExchange(&g_stopping, 0);
        g_vh.scriptRegister(g_hMod, rvi_script_main);
        g_vh.unloadHandlerRegister(g_hMod, rvi_on_unload);
        InterlockedExchange(&g_registered, 1);
    } else if (reason == DLL_PROCESS_DETACH) {
        InterlockedExchange(&g_stopping, 1);
        if (lpReserved == NULL) {
            rvi_unsubscribe_all();
            if (InterlockedExchange(&g_registered, 0) != 0 && g_vh.scriptUnregister) {
                g_vh.scriptUnregister(g_hMod);
            }
            if (InterlockedExchange(&g_cs_ready, 0) != 0) {
                DeleteCriticalSection(&g_io_cs);
            }
        }
    }
    return TRUE;
}

#endif /* REWINDVI_BRIDGE_NO_DLLMAIN */
