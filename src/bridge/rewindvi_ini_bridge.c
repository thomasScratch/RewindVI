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
 * RewindVI_INI.asi — minimal plain-C11 ViceHook bridge for:
 *   1. Atomic read/write access to <mods>\scripts\RewindVI.ini.
 *   2. Per-frame menu input lock (runs on the game script thread via scriptWait(0),
 *      eliminating ViceLuau's ~25 Hz gap vs 60 FPS game frames!) using ViceHook's
 *      blockGameInput(VH_BLOCK_PAD_NAV | VH_BLOCK_MOUSE), blockGameKey(vk) (excluding
 *      WASD walking & system/mod hotkeys), and nativeExists-gated PAD::* natives,
 *      with an automatic 500 ms watchdog auto-release.
 *   3. Read-only world entity pool scan (rewindvi:world_scan -> rewindvi:world_entities)
 *      via ViceHook's worldGetAll + GET_ENTITY_COORDS (ZERO entity mutations in C).
 *   4. Optional ViceMenu plugin page (ViceMenu > Plugins > RewindVI) registered ONLY
 *      when [General].ui_mode = vicemenu (default) in scripts\RewindVI.ini, using
 *      dynamically resolved ViceHook v0.12+ menu exports (ABI verified against
 *      sdk/inc/main.h v0.31.0 and local ViceHook.dll v0.28.1).
 *
 * Guarantees:
 *   - ZERO game-memory hooks
 *   - ZERO background threads
 *   - ZERO heap allocations on event or per-frame paths
 *   - Bounded JSON decoding/escaping and strict UTF-8 / non-NUL validation
 *   - Atomic temp-file + FlushFileBuffers + MoveFileExW/ReplaceFileW writes
 *     with unique temp names, bounded retry backoff, guarded in-place fallback
 *     for non-delete-sharing RW readers, and exact Win32 error reporting
 */

#define RVI_MAX_INI_BYTES        24576u
#define RVI_MAX_EVENT_BYTES      32000u
#define RVI_MAX_JSON_INPUT       32768u
#define RVI_JSON_MAX_DEPTH       32
#define RVI_PATH_CAP             1024u

#define RVI_VH_BLOCK_PAD_NAV     2u
#define RVI_VH_BLOCK_MOUSE       4u
#define RVI_VH_WORLD_PEDS        0
#define RVI_VH_WORLD_VEHICLES    1
#define RVI_VH_WORLD_OBJECTS     2
#define RVI_VH_WORLD_PICKUPS     3
#define RVI_MENU_LOCK_TIMEOUT_MS 500ull
#define RVI_WORLD_RAW_CAP        1024
#define RVI_WORLD_TOP_CAP        64
#define RVI_WORLD_MIN_RADIUS     1.0f
#define RVI_WORLD_MAX_RADIUS     1000.0f
#define RVI_RESET_CONFIRM_MS     3000ull

#define RVI_NAT_GET_ENTITY_COORDS      0x6C660BB25792A0F9ULL
#define RVI_NAT_DISABLE_ALL_CTRL       0xEF835089D65467A5ULL
#define RVI_NAT_DISABLE_CTRL           0xF863094301664992ULL
#define RVI_NAT_ENABLE_CTRL            0xA29B3EAACAEDDFDAULL

/* Option 1: 4-Pool World Freeze Engine verified hashes (index.json / 1794606036). */
#define RVI_NAT_PLAYER_PED_ID          0x6471F11FF69D8A77ULL /* ->h */
#define RVI_NAT_DOES_ENTITY_EXIST      0xD1F0E9882BD42914ULL /* h->b */
#define RVI_NAT_GET_ENTITY_MODEL       0x6DEF2C9A2589560CULL /* h->u32 */
#define RVI_NAT_GET_VEH_PED_IS_USING   0xE5D157829F6B52FEULL /* h,b->h */
#define RVI_NAT_GET_VEH_PED_ENTERING   0x27C85A0306D96E51ULL /* h,b->h */
#define RVI_NAT_GET_VEH_PED_ALT        0x1BAF6545A8D34CFDULL /* h->h (comp71+2232 no-flag alt) */
#define RVI_NAT_IS_PED_IN_ANY_VEH      0xE2DA35F466854298ULL /* h,b,b,b->b */
#define RVI_NAT_IS_PED_EXITING_TRANS   0x9FEA8FB799F9C643ULL /* h,h->b */
#define RVI_NAT_IS_PED_JUMPING_OUT_VEH 0xDFBB49C9BCC22001ULL /* h->b */
#define RVI_NAT_IS_PED_ENTERING_TRANS  0xF403FF699E619C67ULL /* h,h,b->b */
#define RVI_NAT_FREEZE_ENTITY_POS      0x294E68AB82610485ULL /* h,b-> */
#define RVI_NAT_GET_ENTITY_SPEED_VEC   0x95BE623A0D24F67EULL /* h,b->v3 */
#define RVI_NAT_GET_ENTITY_ROTVEL      0x9749C5EA51F1FB46ULL /* h->v3 */
#define RVI_NAT_SET_ENTITY_VELOCITY    0x91692E90E3664484ULL /* h,v3-> */
#define RVI_NAT_SET_ENTITY_ANGVEL      0x6C024422F1CAC1EAULL /* h,v3-> */
#define RVI_NAT_SET_ENTITY_HAS_GRAVITY 0x5EF7C058F31248D7ULL /* h,b-> */
#define RVI_NAT_SET_ENTITY_DYNAMIC     0x09931CBB0403BB8CULL /* h,b-> */
#define RVI_NAT_SET_VEH_HANDBRAKE      0x3B1668EF6E41AE51ULL /* h,b-> */
#define RVI_NAT_SET_VEH_GRAVITY        0x588ADBCC60B33179ULL /* h,b-> */
#define RVI_NAT_STOP_VEH_HORN          0xF11E7CCD193A47CCULL /* h-> */
#define RVI_NAT_SET_PED_CAN_RAGDOLL    0xA95AB1D54ED7C88FULL /* h,b-> */
#define RVI_NAT_SET_PED_BLOCK_EVENTS   0x9268240B607556B2ULL /* h,b-> */
#define RVI_NAT_SET_PED_MOVE_RATE      0x5AF5C62EF7A407F0ULL /* h,f32-> */
#define RVI_NAT_CLEAR_PED_MOVE_RATE    0xA61F8F084BE6748AULL /* h-> */
#define RVI_NAT_SET_VEH_DENS_FRAME     0x03D84ECC9F9C8B14ULL /* f32-> */
#define RVI_NAT_SET_RND_VEH_DENS_FRAME 0x6F1E15F3E06E2BBBULL /* f32-> */
#define RVI_NAT_SET_PRK_VEH_DENS_FRAME 0xC729E2B501205689ULL /* f32-> */
#define RVI_NAT_SET_PED_DENS_FRAME     0x20E10293D13ADD21ULL /* f32-> */
#define RVI_NAT_SET_SCN_PED_DENS_FRAME 0x5E3FC76785AA9EBCULL /* f32-> */
#define RVI_NAT_DISABLE_TRAINS_FRAME   0x178990082BD779FCULL /* b-> */
#define RVI_NAT_SET_RANDOM_BOATS       0xB1C924780BB2BB92ULL /* b-> */
#define RVI_NAT_SET_RANDOM_COPS        0xFDB2AC92EFD1974DULL /* b-> */
#define RVI_NAT_BLOCK_AMB_PEDS_FRAME   0xBB7A09AC66EE0B5DULL /* b-> */
#define RVI_NAT_SUPPRESS_SHOCKING      0xB1B1B1967B66B052ULL /* -> */
#define RVI_NAT_SUPPRESS_AGITATION     0xAC6DFA7D490B7DAEULL /* -> */
#define RVI_NAT_SET_WEATHER_FROZEN     0x247EEB5028B53208ULL /* b-> */
#define RVI_NAT_PAUSE_CLOCK            0x6D40C881B2E5A6F3ULL /* b,b-> */
#define RVI_NAT_GET_MS_PER_GAME_MIN    0x9AFE13AD1B3472EDULL /* ->i32 */
#define RVI_NAT_SET_MS_PER_GAME_MIN    0xB7253097FB1124C7ULL /* i32-> */
#define RVI_NAT_RESET_MS_PER_GAME_MIN  0xD20E6BAF34F4CF18ULL /* -> */
#define RVI_NAT_GET_CLOCK_HOURS        0x3D4E6E6637D30DF7ULL /* ->i32 */
#define RVI_NAT_GET_CLOCK_MINUTES      0x47DC2440B1E9DDCEULL /* ->i32 */
#define RVI_NAT_GET_CLOCK_SECONDS      0x9D4A0F7F49EFE541ULL /* ->i32 */
#define RVI_NAT_GET_CLOCK_DAY          0x3ABB7F5A20D02869ULL /* ->i32 */
#define RVI_NAT_GET_CLOCK_MONTH        0x86154E53D2BB1703ULL /* ->i32 */
#define RVI_NAT_GET_CLOCK_YEAR         0x73B5B7451EC9235DULL /* ->i32 */
#define RVI_NAT_SET_CLOCK_TIME         0x04D21127C5AD3A60ULL /* i32,i32,i32,b-> */
#define RVI_NAT_SET_CLOCK_DATE         0xA9D6BE1DFD52CF6DULL /* i32,i32(0-11),i32-> */
#define RVI_NAT_DISABLE_WATER_PTFX     0xCC2F12410497F564ULL /* b-> */
#define RVI_NAT_DISABLE_DOWNWASH_PTFX  0x32745BC262D684F9ULL /* b-> */
#define RVI_NAT_SET_PED_WALLA_DENSITY  0xA5376627704B4511ULL /* f32,f32-> */
#define RVI_NAT_RESET_PED_WALLA_DENS   0x6A7450138E6A4C29ULL /* -> */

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

/* ---- Menu-lock & read-only world-scan pure helpers (tested offline) ---- */

typedef struct rvi_ctrl_entry {
    uint32_t hash;
    uint8_t  disable_related;
} rvi_ctrl_entry;

typedef struct rvi_world_scan_req {
    uint32_t seq;
    float    px;
    float    py;
    float    pz;
    float    radius;
    int      max_veh;
    int      max_ped;
    int      max_obj;
} rvi_world_scan_req;

typedef struct rvi_world_cand {
    uint8_t bytes[16];
    float   d2;
} rvi_world_cand;

/* Exact 12 camera-look + walking controls kept ENABLED on group 0 while menu is open. */
static const uint32_t RVI_MENU_ALLOWED_CTRL[12] = {
    0xA987235Fu, /* INPUT_LOOK_LR */
    0xD2047988u, /* INPUT_LOOK_UD */
    0xC0651D40u, /* INPUT_LOOK_UP_ONLY */
    0x8ED92E16u, /* INPUT_LOOK_DOWN_ONLY */
    0x08F8BC6Du, /* INPUT_LOOK_LEFT_ONLY */
    0xA1EB1353u, /* INPUT_LOOK_RIGHT_ONLY */
    0x4D8FB4C1u, /* INPUT_MOVE_LR */
    0xFDA83190u, /* INPUT_MOVE_UD */
    0x8FD015D8u, /* INPUT_MOVE_UP_ONLY */
    0xD27782E3u, /* INPUT_MOVE_DOWN_ONLY */
    0x7065027Du, /* INPUT_MOVE_LEFT_ONLY */
    0xB4E465B4u  /* INPUT_MOVE_RIGHT_ONLY */
};

/*
 * Explicit player-group controls disabled every game frame while menu is open.
 * disable_related=1 ONLY on phone/dpad/game_menu/script_pad/frontend hashes that never share WASD/look.
 * disable_related=0 on gameplay/vehicle hashes (e.g. VEH_ACCELERATE/BRAKE) to avoid breaking walking.
 */
static const rvi_ctrl_entry RVI_MENU_BLOCKED_PLAYER_CTRL[] = {
    /* Phone (Arrow Up opens phone via D-pad Up in VODKA) */
    { 0x4CF871D0u, 1u }, /* INPUT_PHONE */
    { 0x68F04D71u, 1u }, /* INPUT_PHONE_UP */
    { 0x03136198u, 1u }, /* INPUT_PHONE_DOWN */
    { 0x7CDDBE3Eu, 1u }, /* INPUT_PHONE_LEFT */
    { 0xA1A6ECB5u, 1u }, /* INPUT_PHONE_RIGHT */
    { 0xB5380F59u, 1u }, /* INPUT_PHONE_SELECT */
    { 0x4FA6140Cu, 1u }, /* INPUT_PHONE_CANCEL */
    { 0x977E4D98u, 1u }, /* INPUT_PHONE_OPTION */
    { 0x3D192A64u, 1u }, /* INPUT_PHONE_EXTRA_OPTION */
    { 0xBDE29C83u, 1u }, /* INPUT_PHONE_CAMERA_FOCUS_LOCK */
    { 0xD2EE3B1Eu, 1u }, /* INPUT_CELLPHONE_UP */
    { 0x82196002u, 1u }, /* INPUT_CELLPHONE_DOWN */
    { 0x3ABBE990u, 1u }, /* INPUT_CELLPHONE_LEFT */
    { 0xD25EFDCDu, 1u }, /* INPUT_CELLPHONE_RIGHT */
    { 0xDC264018u, 1u }, /* INPUT_CELLPHONE_SELECT */
    { 0xDD833287u, 1u }, /* INPUT_CELLPHONE_CANCEL */
    /* D-pad / Game Menu (verified live in vi_emotes.luau) */
    { 0x911CB09Eu, 1u }, /* INPUT_GAME_MENU_UP */
    { 0x4403F97Fu, 1u }, /* INPUT_GAME_MENU_DOWN */
    { 0xAD7FCC5Bu, 1u }, /* INPUT_GAME_MENU_LEFT */
    { 0x65F9EC5Bu, 1u }, /* INPUT_GAME_MENU_RIGHT */
    { 0x43DBF61Fu, 1u }, /* INPUT_GAME_MENU_ACCEPT */
    { 0x308588E6u, 1u }, /* INPUT_GAME_MENU_CANCEL */
    { 0xFBD7B3E6u, 1u }, /* INPUT_GAME_MENU_OPTION */
    { 0xD596CFB0u, 1u }, /* INPUT_GAME_MENU_EXTRA_OPTION */
    { 0xCBD5B26Eu, 1u }, /* INPUT_GAME_MENU_TAB_LEFT */
    { 0x110AD1D2u, 1u }, /* INPUT_GAME_MENU_TAB_RIGHT */
    /* Script Pad / Script Buttons (verified live in vi_emotes.luau) */
    { 0x0DC15ADDu, 1u }, /* INPUT_SCRIPT_PAD_UP */
    { 0xB1DA5574u, 1u }, /* INPUT_SCRIPT_PAD_DOWN */
    { 0x1AF81D9Eu, 1u }, /* INPUT_SCRIPT_PAD_LEFT */
    { 0x82A9B758u, 1u }, /* INPUT_SCRIPT_PAD_RIGHT */
    { 0x37933367u, 1u }, /* INPUT_SCRIPT_RDOWN */
    { 0x22A3B800u, 1u }, /* INPUT_SCRIPT_RRIGHT */
    { 0xA4DB0458u, 1u }, /* INPUT_SCRIPT_RLEFT */
    { 0x771D6E13u, 1u }, /* INPUT_SCRIPT_RUP */
    { 0xE624C062u, 1u }, /* INPUT_SCRIPT_LB */
    { 0x91E9231Cu, 1u }, /* INPUT_SCRIPT_RB */
    { 0x2B314A1Eu, 1u }, /* INPUT_SCRIPT_LT */
    { 0x26E9CD17u, 1u }, /* INPUT_SCRIPT_RT */
    /* Frontend (verified live in vi_emotes.luau + pause) */
    { 0x6319DB71u, 1u }, /* INPUT_FRONTEND_UP */
    { 0x05CA7C52u, 1u }, /* INPUT_FRONTEND_DOWN */
    { 0xA65EBAB4u, 1u }, /* INPUT_FRONTEND_LEFT */
    { 0xDEB34313u, 1u }, /* INPUT_FRONTEND_RIGHT */
    { 0xC7B5340Au, 1u }, /* INPUT_FRONTEND_ACCEPT */
    { 0x156F7119u, 1u }, /* INPUT_FRONTEND_CANCEL */
    { 0x6DB8C62Fu, 1u }, /* INPUT_FRONTEND_X */
    { 0x7C0162C0u, 1u }, /* INPUT_FRONTEND_Y */
    { 0xE885EF16u, 1u }, /* INPUT_FRONTEND_LB */
    { 0x17BEC168u, 1u }, /* INPUT_FRONTEND_RB */
    { 0x51104035u, 1u }, /* INPUT_FRONTEND_LT */
    { 0x6FED71BCu, 1u }, /* INPUT_FRONTEND_RT */
    { 0xD82E0BD2u, 1u }, /* INPUT_FRONTEND_PAUSE */
    { 0x4A903C11u, 1u }, /* INPUT_FRONTEND_PAUSE_ALTERNATE */
    /* Gameplay / Vehicle (disable_related=0) */
    { 0xAC4BD4F1u, 0u }, /* INPUT_OPEN_WHEEL_MENU */
    { 0xDE794E3Eu, 0u }, /* INPUT_COVER */
    { 0xE30CD707u, 0u }, /* INPUT_RELOAD */
    { 0xB2F377E8u, 0u }, /* INPUT_MELEE_ATTACK */
    { 0xCEFD9220u, 0u }, /* INPUT_ENTER */
    { 0x07CE1E61u, 0u }, /* INPUT_ATTACK */
    { 0xF84FA74Fu, 0u }, /* INPUT_AIM */
    { 0xD9D0E1C0u, 0u }, /* INPUT_JUMP */
    { 0xD0842EDFu, 0u }, /* INPUT_SELECT_NEXT_WEAPON */
    { 0xF78D7337u, 0u }, /* INPUT_SELECT_PREV_WEAPON */
    { 0x972F8D1Eu, 0u }, /* INPUT_CHARACTER_WHEEL */
    { 0x0F39B3D4u, 0u }, /* INPUT_SELECT_RADAR_MODE */
    { 0xB73BCA77u, 0u }, /* INPUT_CONTEXT */
    { 0xF19BE385u, 0u }, /* INPUT_CONTEXT_SECONDARY */
    { 0xF6BB7378u, 0u }, /* INPUT_INTERACT_POS */
    { 0xDB096B85u, 0u }, /* INPUT_DUCK */
    { 0x7F8D09B8u, 0u }, /* INPUT_NEXT_CAMERA */
    { 0x8FFC75D6u, 0u }, /* INPUT_SPRINT */
    { 0xCF8A4ECAu, 0u }, /* INPUT_REVEAL_HUD */
    { 0xE31C6A41u, 0u }, /* INPUT_MAP */
    { 0xFEFAB9B4u, 0u }, /* INPUT_VEH_EXIT */
    { 0x5B9FD4E2u, 0u }, /* INPUT_VEH_ACCELERATE */
    { 0x6E1F639Bu, 0u }, /* INPUT_VEH_BRAKE */
    { 0x4915AC0Au, 0u }, /* INPUT_VEH_RADIO_WHEEL */
    { 0x22E0F7E7u, 0u }, /* INPUT_VEH_NEXT_RADIO */
    { 0x9785CE13u, 0u }, /* INPUT_VEH_PREV_RADIO */
    { 0x63A0D258u, 0u }, /* INPUT_VEH_HORN */
    { 0x65D24C98u, 0u }, /* INPUT_VEH_HANDBRAKE */
    { 0xF1301666u, 0u }, /* INPUT_VEH_HEADLIGHT */
    { 0xD3D76761u, 0u }, /* INPUT_VEH_CIN_CAM */
    { 0x26E9DC00u, 0u }, /* vi_emotes live LT */
    { 0x8CC9CD42u, 0u }  /* vi_emotes live RT */
};

#define RVI_MENU_ALLOWED_COUNT        ((int)(sizeof(RVI_MENU_ALLOWED_CTRL) / sizeof(RVI_MENU_ALLOWED_CTRL[0])))
#define RVI_MENU_BLOCKED_PLAYER_COUNT ((int)(sizeof(RVI_MENU_BLOCKED_PLAYER_CTRL) / sizeof(RVI_MENU_BLOCKED_PLAYER_CTRL[0])))
/* First 52 entries cover phone, cellphone, game_menu, script_pad, and frontend/pause hashes. */
#define RVI_MENU_BLOCKED_FE_COUNT     52

static bool rvi_is_finite_coord(float v) {
    return (v == v) && (v > -1.0e7f) && (v < 1.0e7f);
}

static bool rvi_j_parse_double(rvi_jcursor *c, double *out) {
    size_t start = c->pos;
    if (rvi_j_skip_number(c) != RVI_OK) {
        return false;
    }
    size_t end = c->pos;
    size_t p = start;
    bool neg = false;
    if (p < end && c->s[p] == '-') {
        neg = true;
        p++;
    }
    double val = 0.0;
    while (p < end && c->s[p] >= '0' && c->s[p] <= '9') {
        val = val * 10.0 + (double)(c->s[p] - '0');
        p++;
    }
    if (p < end && c->s[p] == '.') {
        double frac = 0.1;
        p++;
        while (p < end && c->s[p] >= '0' && c->s[p] <= '9') {
            val += (double)(c->s[p] - '0') * frac;
            frac *= 0.1;
            p++;
        }
    }
    if (p < end && (c->s[p] == 'e' || c->s[p] == 'E')) {
        bool exp_neg = false;
        int exp = 0;
        p++;
        if (p < end && (c->s[p] == '+' || c->s[p] == '-')) {
            exp_neg = (c->s[p] == '-');
            p++;
        }
        while (p < end && c->s[p] >= '0' && c->s[p] <= '9') {
            if (exp < 400) {
                exp = exp * 10 + (int)(c->s[p] - '0');
            }
            p++;
        }
        if (exp > 300) {
            return false;
        }
        double scale = 1.0;
        double base = exp_neg ? 0.1 : 10.0;
        int e = exp;
        while (e > 0) {
            if ((e & 1) != 0) scale *= base;
            base *= base;
            e >>= 1;
        }
        val *= scale;
    }
    if (neg) val = -val;
    if (!(val == val) || val > 1.0e300 || val < -1.0e300) {
        return false;
    }
    *out = val;
    return true;
}

static bool rvi_json_parse_menu_lock(const char *json, bool *out_open, int *out_menu_vk) {
    if (!json || !out_open) {
        return false;
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len == 0u || len > RVI_MAX_JSON_INPUT) {
        return false;
    }
    rvi_jcursor c = { json, len, 0u };
    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') return false;
    c.pos++;
    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') return false;

    bool has_open = false;
    bool open_val = false;
    int menu_vk = 0;

    for (;;) {
        char key[24];
        size_t klen = 0;
        rvi_j_skip_ws(&c);
        size_t kstart = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key, sizeof(key), &klen, true);
        if (kst == RVI_ERR_TOO_LARGE) {
            c.pos = kstart;
            if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
            key[0] = '\0';
            klen = 0;
        } else if (kst != RVI_OK) {
            return false;
        }
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        c.pos++;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;

        if (klen == 4u && memcmp(key, "open", 4u) == 0) {
            if (has_open) return false;
            if (rvi_j_match_lit(&c, "true", 4u)) {
                open_val = true;
            } else if (rvi_j_match_lit(&c, "false", 5u)) {
                open_val = false;
            } else {
                return false;
            }
            has_open = true;
        } else if (klen == 7u && memcmp(key, "menu_vk", 7u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            if (d >= 0.0 && d <= 255.0) {
                menu_vk = (int)d;
            } else {
                menu_vk = 0;
            }
        } else {
            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        c.pos++;
    }
    rvi_j_skip_ws(&c);
    if (c.pos != c.len || !has_open) return false;

    *out_open = open_val;
    if (out_menu_vk) *out_menu_vk = menu_vk;
    return true;
}

static bool rvi_json_parse_world_scan(const char *json, rvi_world_scan_req *out_req) {
    if (!json || !out_req) {
        return false;
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len == 0u || len > RVI_MAX_JSON_INPUT) {
        return false;
    }
    rvi_jcursor c = { json, len, 0u };
    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') return false;
    c.pos++;
    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') return false;

    rvi_world_scan_req req;
    memset(&req, 0, sizeof(req));
    req.max_veh = RVI_WORLD_TOP_CAP;
    req.max_ped = RVI_WORLD_TOP_CAP;
    bool has_px = false, has_py = false, has_pz = false, has_radius = false;

    for (;;) {
        char key[24];
        size_t klen = 0;
        rvi_j_skip_ws(&c);
        size_t kstart = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key, sizeof(key), &klen, true);
        if (kst == RVI_ERR_TOO_LARGE) {
            c.pos = kstart;
            if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
            key[0] = '\0';
            klen = 0;
        } else if (kst != RVI_OK) {
            return false;
        }
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        c.pos++;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;

        if (klen == 3u && memcmp(key, "seq", 3u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d) || d < 0.0 || d > 4294967295.0) return false;
            req.seq = (uint32_t)d;
        } else if (klen == 2u && memcmp(key, "px", 2u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            req.px = (float)d;
            if (!rvi_is_finite_coord(req.px)) return false;
            has_px = true;
        } else if (klen == 2u && memcmp(key, "py", 2u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            req.py = (float)d;
            if (!rvi_is_finite_coord(req.py)) return false;
            has_py = true;
        } else if (klen == 2u && memcmp(key, "pz", 2u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            req.pz = (float)d;
            if (!rvi_is_finite_coord(req.pz)) return false;
            has_pz = true;
        } else if (klen == 6u && memcmp(key, "radius", 6u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            float r = (float)d;
            if (!(r == r) || r < 0.0f) return false;
            if (r < RVI_WORLD_MIN_RADIUS) r = RVI_WORLD_MIN_RADIUS;
            if (r > RVI_WORLD_MAX_RADIUS) r = RVI_WORLD_MAX_RADIUS;
            req.radius = r;
            has_radius = true;
        } else if (klen == 7u && memcmp(key, "max_veh", 7u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            int mv = (int)d;
            if (mv < 0) mv = 0;
            if (mv > RVI_WORLD_TOP_CAP) mv = RVI_WORLD_TOP_CAP;
            req.max_veh = mv;
        } else if (klen == 7u && memcmp(key, "max_ped", 7u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            int mp = (int)d;
            if (mp < 0) mp = 0;
            if (mp > RVI_WORLD_TOP_CAP) mp = RVI_WORLD_TOP_CAP;
            req.max_ped = mp;
        } else if (klen == 7u && memcmp(key, "max_obj", 7u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            int mo = (int)d;
            if (mo < 0) mo = 0;
            if (mo > RVI_WORLD_TOP_CAP) mo = RVI_WORLD_TOP_CAP;
            req.max_obj = mo;
        } else {
            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        c.pos++;
    }
    rvi_j_skip_ws(&c);
    if (c.pos != c.len || !has_px || !has_py || !has_pz || !has_radius) return false;

    *out_req = req;
    return true;
}

static bool rvi_should_block_vk(int vk, int menu_vk) {
    (void)menu_vk;
    if (vk < 0x08 || vk > 0xFE) {
        return false;
    }
    /* Never block walking keys (WASD). */
    if (vk == 0x57 || vk == 0x41 || vk == 0x53 || vk == 0x44) {
        return false;
    }
    /* Never block ViceHook / layer / OS modifier keys (Insert, `, F1-F12, Ctrl, Alt, Win, locks). */
    if (vk == 0x11 || vk == 0xA2 || vk == 0xA3 || /* Ctrl */
        vk == 0x12 || vk == 0xA4 || vk == 0xA5 || /* Alt */
        vk == 0x5B || vk == 0x5C || vk == 0x5D || /* Win / Apps */
        vk == 0x13 || vk == 0x14 || vk == 0x2C || /* Pause / Caps / PrintScreen */
        vk == 0x90 || vk == 0x91 ||               /* NumLock / ScrollLock */
        vk == 0x2D || vk == 0xC0) {               /* Insert (reload) / ` (console) */
        return false;
    }
    if (vk >= 0x70 && vk <= 0x7B) { /* F1..F12 (Kerosene F4, layer/mod hotkeys) */
        return false;
    }
    /* Block everything else (Arrows 0x25..0x28, Enter, Esc, Backspace, Delete, Space, Shift, 0-9, non-WASD letters, OEM). */
    return true;
}

static bool rvi_is_menu_lock_active(LONG active, uint64_t last_hb_ms, uint64_t now_ms, uint64_t timeout_ms) {
    if (active == 0) {
        return false;
    }
    if (now_ms < last_hb_ms) {
        return false;
    }
    return (now_ms - last_hb_ms) <= timeout_ms;
}

static void rvi_encode_entity_hex(const uint8_t bytes[16], char out[33]) {
    static const char HEX[] = "0123456789abcdef";
    for (int i = 0; i < 16; ++i) {
        out[i * 2]     = HEX[(bytes[i] >> 4u) & 0x0Fu];
        out[i * 2 + 1] = HEX[bytes[i] & 0x0Fu];
    }
    out[32] = '\0';
}

static bool rvi_decode_entity_hex(const char *s, size_t len, uint64_t *out_a, uint64_t *out_b) {
    if (!out_a || !out_b) {
        return false;
    }
    *out_a = 0u;
    *out_b = 0u;
    if (!s || len == 0u) {
        return true;
    }
    if (len != 32u) {
        return false;
    }
    uint8_t raw[16];
    for (int i = 0; i < 16; ++i) {
        uint32_t hi = 0u, lo = 0u;
        if (!rvi_hex_digit(s[i * 2], &hi) || !rvi_hex_digit(s[i * 2 + 1], &lo)) {
            return false;
        }
        raw[i] = (uint8_t)((hi << 4u) | lo);
    }
    memcpy(out_a, raw, 8u);
    memcpy(out_b, raw + 8u, 8u);
    return true;
}

static void rvi_topk_insert(rvi_world_cand *arr, int *io_count, int cap, const uint8_t bytes[16], float d2) {
    if (!arr || !io_count || cap <= 0) {
        return;
    }
    int count = *io_count;
    if (count >= cap && d2 >= arr[count - 1].d2) {
        return;
    }
    int pos = (count < cap) ? count : (cap - 1);
    while (pos > 0 && d2 < arr[pos - 1].d2) {
        arr[pos] = arr[pos - 1];
        pos--;
    }
    memcpy(arr[pos].bytes, bytes, 16u);
    arr[pos].d2 = d2;
    if (count < cap) {
        *io_count = count + 1;
    }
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

/* ---- ui_mode INI parser & ViceMenu plugin page ABI (sdk/inc/main.h v0.31.0, since v0.12.0) ---- */

#define VH_ITEM_ACTION 0
#define VH_ITEM_TOGGLE 1
#define VH_ITEM_CHOICE 2
#define VH_ITEM_SLIDER 3
#define VH_ITEM_LINK   4
#define VH_ITEM_INFO   5

typedef void (*VhMenuCallback)(int page, int item, int value, void *ctx);
typedef struct VhMenuItem {
    uint32_t       size;     /* sizeof(VhMenuItem) */
    int            kind;     /* VH_ITEM_* */
    const char    *label;
    const char    *options;
    int            value, min, max, step;
    int            link;
    VhMenuCallback callback;
    void          *ctx;
} VhMenuItem;

#if defined(_WIN64)
_Static_assert(sizeof(VhMenuItem) == 64u, "VhMenuItem x64 ABI size mismatch");
#endif

typedef int  (*PFN_menuPageAdd)(HMODULE module, const char *title);
typedef int  (*PFN_menuItemAdd)(int page, const VhMenuItem *item);
typedef BOOL (*PFN_menuItemSet)(int page, int item, int value);
typedef BOOL (*PFN_menuPageOpen)(int page);
typedef BOOL (*PFN_eventEmit)(const char *name, const char *json);

typedef enum rvi_ui_mode {
    RVI_UI_MODE_VICEMENU = 0,
    RVI_UI_MODE_NATIVE   = 1
} rvi_ui_mode;

static unsigned char rvi_ascii_lower(unsigned char c) {
    if (c >= (unsigned char)'A' && c <= (unsigned char)'Z') {
        return (unsigned char)(c + ((unsigned char)'a' - (unsigned char)'A'));
    }
    return c;
}

static bool rvi_ascii_ieq_span(const char *s, size_t len, const char *lit) {
    size_t i = 0;
    while (i < len && lit[i] != '\0') {
        if (rvi_ascii_lower((unsigned char)s[i]) != rvi_ascii_lower((unsigned char)lit[i])) {
            return false;
        }
        ++i;
    }
    return (i == len) && (lit[i] == '\0');
}

static void rvi_trim_span(const char *s, size_t *io_start, size_t *io_end) {
    size_t a = *io_start;
    size_t b = *io_end;
    while (a < b && (s[a] == ' ' || s[a] == '\t')) {
        ++a;
    }
    while (b > a && (s[b - 1u] == ' ' || s[b - 1u] == '\t')) {
        --b;
    }
    *io_start = a;
    *io_end = b;
}

/*
 * Parse [General].ui_mode from RewindVI.ini UTF-8 bytes.
 * Returns RVI_UI_MODE_NATIVE only for a valid "native" value under [General];
 * missing, empty, commented-out, or invalid entries safely default to RVI_UI_MODE_VICEMENU.
 * Handles UTF-8 BOM, CRLF/LF/CR, whitespace, ';'/'#' full-line and inline comments, and quotes.
 */
static rvi_ui_mode rvi_parse_ui_mode(const char *ini_text, size_t ini_len) {
    rvi_ui_mode mode = RVI_UI_MODE_VICEMENU;
    if (!ini_text || ini_len == 0u) {
        return mode;
    }

    size_t pos = 0u;
    if (ini_len >= 3u &&
        (unsigned char)ini_text[0] == 0xEFu &&
        (unsigned char)ini_text[1] == 0xBBu &&
        (unsigned char)ini_text[2] == 0xBFu) {
        pos = 3u;
    }

    bool in_general = false;
    while (pos < ini_len) {
        size_t line_start = pos;
        size_t line_end = pos;
        while (line_end < ini_len && ini_text[line_end] != '\n' && ini_text[line_end] != '\r') {
            ++line_end;
        }
        pos = line_end;
        if (pos < ini_len) {
            if (ini_text[pos] == '\r' && pos + 1u < ini_len && ini_text[pos + 1u] == '\n') {
                pos += 2u;
            } else {
                pos += 1u;
            }
        }

        size_t s = line_start;
        size_t e = line_end;
        rvi_trim_span(ini_text, &s, &e);
        if (s >= e || ini_text[s] == ';' || ini_text[s] == '#') {
            continue;
        }

        if (ini_text[s] == '[') {
            size_t close = s + 1u;
            while (close < e && ini_text[close] != ']') {
                ++close;
            }
            if (close >= e) {
                in_general = false;
                continue;
            }
            size_t ns = s + 1u;
            size_t ne = close;
            rvi_trim_span(ini_text, &ns, &ne);
            size_t rs = close + 1u;
            size_t re = e;
            rvi_trim_span(ini_text, &rs, &re);
            if (ns >= ne || (rs < re && ini_text[rs] != ';' && ini_text[rs] != '#')) {
                in_general = false;
                continue;
            }
            in_general = rvi_ascii_ieq_span(ini_text + ns, ne - ns, "general");
            continue;
        }

        if (!in_general) {
            continue;
        }

        size_t eq = s;
        while (eq < e && ini_text[eq] != '=') {
            ++eq;
        }
        if (eq >= e) {
            continue;
        }

        size_t ks = s;
        size_t ke = eq;
        rvi_trim_span(ini_text, &ks, &ke);
        if (!rvi_ascii_ieq_span(ini_text + ks, ke - ks, "ui_mode")) {
            continue;
        }

        size_t vs = eq + 1u;
        size_t ve = e;
        rvi_trim_span(ini_text, &vs, &ve);
        if (vs >= ve || ini_text[vs] == ';' || ini_text[vs] == '#') {
            continue;
        }

        /* Unwrap matching quotes or strip inline comment preceded by whitespace. */
        size_t val_start = vs;
        size_t val_end = ve;
        if (ini_text[vs] == '"' || ini_text[vs] == '\'') {
            char q = ini_text[vs];
            size_t qc = vs + 1u;
            while (qc < ve && ini_text[qc] != q) {
                ++qc;
            }
            if (qc >= ve) {
                continue;
            }
            size_t rs = qc + 1u;
            size_t re = ve;
            rvi_trim_span(ini_text, &rs, &re);
            if (rs < re && ini_text[rs] != ';' && ini_text[rs] != '#') {
                continue;
            }
            val_start = vs + 1u;
            val_end = qc;
            rvi_trim_span(ini_text, &val_start, &val_end);
        } else {
            bool prev_ws = false;
            for (size_t i = vs; i < ve; ++i) {
                char ch = ini_text[i];
                if ((ch == ';' || ch == '#') && prev_ws) {
                    val_end = i;
                    break;
                }
                prev_ws = (ch == ' ' || ch == '\t');
            }
            rvi_trim_span(ini_text, &val_start, &val_end);
        }

        if (rvi_ascii_ieq_span(ini_text + val_start, val_end - val_start, "native")) {
            mode = RVI_UI_MODE_NATIVE;
        } else if (rvi_ascii_ieq_span(ini_text + val_start, val_end - val_start, "vicemenu") ||
                   rvi_ascii_ieq_span(ini_text + val_start, val_end - val_start, "vice")) {
            mode = RVI_UI_MODE_VICEMENU;
        }
        /* Unknown/invalid values keep prior/default mode (matching rewindvi_ini.luau). */
    }

    return mode;
}

typedef enum rvi_vm_vtype {
    RVI_VM_NONE = 0,
    RVI_VM_BOOL,          /* VH_ITEM_TOGGLE <-> JSON bool */
    RVI_VM_BOOL_CHOICE,   /* VH_ITEM_CHOICE (0=false, 1=true) <-> JSON bool */
    RVI_VM_SPEED_PCT,     /* VH_ITEM_SLIDER (5..100 step 5) <-> JSON float 0.05..1.00 */
    RVI_VM_IDX1_CHOICE,   /* VH_ITEM_CHOICE (0..N-1) <-> JSON 1-based int 1..N */
    RVI_VM_INT,           /* VH_ITEM_SLIDER (min..max step 1) <-> JSON int */
    RVI_VM_STR_CHOICE,    /* VH_ITEM_CHOICE <-> JSON string from opt_vals[] */
    RVI_VM_ACTION,        /* VH_ITEM_ACTION -> {"kind":"action","id":"<key>"} */
    RVI_VM_OPEN_KB_PAGE,  /* VH_ITEM_LINK -> opens Keyboard Binds subpage */
    RVI_VM_OPEN_GP_PAGE   /* VH_ITEM_LINK -> opens Gamepad Binds subpage */
} rvi_vm_vtype;

typedef struct rvi_vm_item_def {
    const char        *key;       /* cfg key or action id; NULL for VH_ITEM_INFO */
    const char        *label;
    const char        *options;   /* '\n'-delimited for VH_ITEM_CHOICE */
    int                kind;      /* VH_ITEM_* */
    rvi_vm_vtype       vtype;
    int                def_val;
    int                min_val;
    int                max_val;
    int                step_val;
    const char *const *opt_vals;
    int                opt_count;
} rvi_vm_item_def;

typedef struct rvi_vm_bind_def {
    const char *action;
    const char *cfg_key;
    const char *ini_key;
    const char *alias_key;
    const char *label;
    const char *def_text;
} rvi_vm_bind_def;

#define RVI_VM_BIND_VAL_CAP    40u
#define RVI_VM_BIND_LABEL_CAP  64u
#define RVI_VM_TAG_KB_BASE     0x100u
#define RVI_VM_TAG_KB_BACK     0x100u
#define RVI_VM_TAG_KB_FIRST    0x101u
#define RVI_VM_TAG_KB_VAL0     0x140u
#define RVI_VM_TAG_KB_TARGET   0x180u
#define RVI_VM_TAG_KB_CLEAR    0x181u
#define RVI_VM_TAG_GP_BASE     0x200u
#define RVI_VM_TAG_GP_BACK     0x200u
#define RVI_VM_TAG_GP_FIRST    0x201u
#define RVI_VM_TAG_GP_VAL0     0x240u
#define RVI_VM_TAG_GP_TARGET   0x280u
#define RVI_VM_TAG_GP_CLEAR    0x281u

static const char *const RVI_VM_OPTS_BACKEND[]    = { "timescale", "focus" };
static const char *const RVI_VM_OPTS_TS_MODE[]    = { "all", "world_only" };
static const char *const RVI_VM_OPTS_VEH_POLICY[] = { "teleport_vehicle", "exit_vehicle" };

/* Canonical 105 keyboard choices matching Keys.VICEMENU_KEY_CHOICES (0..104) + 5 live status sentinels. */
static const char *const RVI_VM_KB_KEY_NAMES[] = {
    "None",
    "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
    "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z",
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
    "F13", "F14", "F15", "F16", "F17", "F18", "F19", "F20", "F21", "F22", "F23", "F24",
    "Left", "Up", "Right", "Down",
    "PageUp", "PageDown", "Home", "End",
    "Delete", "Tab", "Space", "Enter", "Backspace", "Shift", "Ctrl", "Alt",
    "Pause", "CapsLock", "ScrollLock", "PrintScreen",
    "LBracket", "Backslash", "RBracket", "Semicolon", "Apostrophe",
    "Comma", "Period", "Slash", "Minus", "Equals",
    "Numpad0", "Numpad1", "Numpad2", "Numpad3", "Numpad4",
    "Numpad5", "Numpad6", "Numpad7", "Numpad8", "Numpad9",
    "NumpadMul", "NumpadAdd", "NumpadSub", "NumpadDiv"
};
#define RVI_VM_KB_KEY_COUNT       (sizeof(RVI_VM_KB_KEY_NAMES) / sizeof(RVI_VM_KB_KEY_NAMES[0]))
#define RVI_VM_KB_IDX_CTRL_COMBO  ((int)RVI_VM_KB_KEY_COUNT + 0)
#define RVI_VM_KB_IDX_SHIFT_COMBO ((int)RVI_VM_KB_KEY_COUNT + 1)
#define RVI_VM_KB_IDX_ALT_COMBO   ((int)RVI_VM_KB_KEY_COUNT + 2)
#define RVI_VM_KB_IDX_COMBO       ((int)RVI_VM_KB_KEY_COUNT + 3)
#define RVI_VM_KB_IDX_CAPTURING   ((int)RVI_VM_KB_KEY_COUNT + 4)
#define RVI_VM_KB_OPT_MAX         ((int)RVI_VM_KB_KEY_COUNT + 4)

static const char RVI_VM_KB_KEY_OPTIONS[] =
    "None\n"
    "A\nB\nC\nD\nE\nF\nG\nH\nI\nJ\nK\nL\nM\n"
    "N\nO\nP\nQ\nR\nS\nT\nU\nV\nW\nX\nY\nZ\n"
    "0\n1\n2\n3\n4\n5\n6\n7\n8\n9\n"
    "F1\nF2\nF3\nF4\nF5\nF6\nF7\nF8\nF9\nF10\nF11\nF12\n"
    "F13\nF14\nF15\nF16\nF17\nF18\nF19\nF20\nF21\nF22\nF23\nF24\n"
    "Left\nUp\nRight\nDown\n"
    "PageUp\nPageDown\nHome\nEnd\n"
    "Delete\nTab\nSpace\nEnter\nBackspace\nShift\nCtrl\nAlt\n"
    "Pause\nCapsLock\nScrollLock\nPrintScreen\n"
    "LBracket\nBackslash\nRBracket\nSemicolon\nApostrophe\n"
    "Comma\nPeriod\nSlash\nMinus\nEquals\n"
    "Numpad0\nNumpad1\nNumpad2\nNumpad3\nNumpad4\n"
    "Numpad5\nNumpad6\nNumpad7\nNumpad8\nNumpad9\n"
    "NumpadMul\nNumpadAdd\nNumpadSub\nNumpadDiv\n"
    "Ctrl+Key\nShift+Key\nAlt+Key\nCombo\nPress key...";

/* Exact 16 gamepad button names matching Keys.PAD_BUTTONS (bit index = 0..15). */
static const char *const RVI_VM_GP_BTN_NAMES[] = {
    "A", "B", "X", "Y",
    "LB", "RB", "LT", "RT",
    "LS", "RS", "BACK", "START",
    "UP", "DOWN", "LEFT", "RIGHT"
};
#define RVI_VM_GP_BTN_COUNT (sizeof(RVI_VM_GP_BTN_NAMES) / sizeof(RVI_VM_GP_BTN_NAMES[0]))

/* Common gamepad binds shown live via menuItemSet (+ Custom Combo + Press buttons...). */
static const char *const RVI_VM_GP_PRESETS[] = {
    "None",
    "A", "B", "X", "Y", "LB", "RB", "LT", "RT",
    "LS", "RS", "BACK", "START", "UP", "DOWN", "LEFT", "RIGHT",
    "LB+A", "LB+B", "LB+X", "LB+Y", "LB+LS", "LB+RS", "LB+BACK", "LB+START",
    "LB+UP", "LB+DOWN", "LB+LEFT", "LB+RIGHT", "LB+LT", "LB+RT", "LB+RB",
    "RB+A", "RB+B", "RB+X", "RB+Y", "RB+LS", "RB+RS", "RB+BACK", "RB+START",
    "RB+UP", "RB+DOWN", "RB+LEFT", "RB+RIGHT", "RB+LT", "RB+RT",
    "LT+A", "LT+B", "LT+X", "LT+Y", "LT+LS", "LT+RS", "LT+UP", "LT+DOWN", "LT+LEFT", "LT+RIGHT", "LT+RT",
    "RT+A", "RT+B", "RT+X", "RT+Y", "RT+LS", "RT+RS", "RT+UP", "RT+DOWN", "RT+LEFT", "RT+RIGHT",
    "RB+LB+BACK", "LB+RB+START", "RB+LB+A", "RB+LB+B", "RB+LB+X", "RB+LB+Y"
};
#define RVI_VM_GP_PRESET_COUNT  (sizeof(RVI_VM_GP_PRESETS) / sizeof(RVI_VM_GP_PRESETS[0]))
#define RVI_VM_GP_IDX_CUSTOM    ((int)RVI_VM_GP_PRESET_COUNT + 0)
#define RVI_VM_GP_IDX_CAPTURING ((int)RVI_VM_GP_PRESET_COUNT + 1)
#define RVI_VM_GP_OPT_MAX       ((int)RVI_VM_GP_PRESET_COUNT + 1)

static const char RVI_VM_GP_PRESET_OPTIONS[] =
    "None\n"
    "A\nB\nX\nY\nLB\nRB\nLT\nRT\n"
    "LS\nRS\nBACK\nSTART\nUP\nDOWN\nLEFT\nRIGHT\n"
    "LB+A\nLB+B\nLB+X\nLB+Y\nLB+LS\nLB+RS\nLB+BACK\nLB+START\n"
    "LB+UP\nLB+DOWN\nLB+LEFT\nLB+RIGHT\nLB+LT\nLB+RT\nLB+RB\n"
    "RB+A\nRB+B\nRB+X\nRB+Y\nRB+LS\nRB+RS\nRB+BACK\nRB+START\n"
    "RB+UP\nRB+DOWN\nRB+LEFT\nRB+RIGHT\nRB+LT\nRB+RT\n"
    "LT+A\nLT+B\nLT+X\nLT+Y\nLT+LS\nLT+RS\nLT+UP\nLT+DOWN\nLT+LEFT\nLT+RIGHT\nLT+RT\n"
    "RT+A\nRT+B\nRT+X\nRT+Y\nRT+LS\nRT+RS\nRT+UP\nRT+DOWN\nRT+LEFT\nRT+RIGHT\n"
    "RB+LB+BACK\nLB+RB+START\nRB+LB+A\nRB+LB+B\nRB+LB+X\nRB+LB+Y\n"
    "Custom Combo\nPress buttons...";

/* Exact 14 keyboard actions matching Keys.KEY_ACTIONS and RewindVI.ini [Keybinds]. */
static const rvi_vm_bind_def RVI_VM_KB_BINDS[] = {
    { "menu",        "key_menu",        "menu",        NULL,         "Menu",             "Backslash" },
    { "freeze",      "key_freeze",      "freeze",      NULL,         "Time Stop",        "Z" },
    { "slowmo",      "key_slowmo",      "slowmo",      NULL,         "Slow-Mo",          "Alt" },
    { "slowmo_down", "key_slowmo_down", "slowmo_down", NULL,         "Slow-Mo Slower",   "Left" },
    { "slowmo_up",   "key_slowmo_up",   "slowmo_up",   NULL,         "Slow-Mo Faster",   "Right" },
    { "rewind",      "key_rewind",      "rewind",      NULL,         "Rewind",           "T" },
    { "rewind_down", "key_speed_down",  "rewind_down", "speed_down", "Rewind -",         "Minus" },
    { "rewind_up",   "key_speed_up",    "rewind_up",   "speed_up",   "Rewind +",         "Equals" },
    { "bm_save",     "key_bm_save",     "bm_save",     NULL,         "Bookmark Save",    "Home" },
    { "bm_restore",  "key_bm_restore",  "bm_restore",  NULL,         "Bookmark Restore", "End" },
    { "vel_toggle",  "key_vel_toggle",  "vel_toggle",  NULL,         "Velocity Toggle",  "None" },
    { "dev_hud",     "key_dev_hud",     "dev_hud",     NULL,         "Dev HUD Toggle",   "None" },
    { "panic",       "key_panic",       "panic",       NULL,         "Panic Reset",      "Delete" },
    { "shift",       "key_shift",       "shift",       NULL,         "Shift Modifier",   "Shift" }
};
#define RVI_VM_KB_COUNT (sizeof(RVI_VM_KB_BINDS) / sizeof(RVI_VM_KB_BINDS[0]))

static const char RVI_VM_KB_TARGET_OPTIONS[] =
    "Menu\nTime Stop\nSlow-Mo\nSlow-Mo Slower\nSlow-Mo Faster\n"
    "Rewind\nRewind -\nRewind +\nBookmark Save\nBookmark Restore\n"
    "Velocity Toggle\nDev HUD Toggle\nPanic Reset\nShift Modifier";

/* Exact 13 gamepad actions matching Keys.PAD_ACTIONS and RewindVI.ini [Gamepad]. */
static const rvi_vm_bind_def RVI_VM_GP_BINDS[] = {
    { "menu",        "pad_menu",        "menu",        NULL,         "Menu",             "LB+RS" },
    { "freeze",      "pad_freeze",      "freeze",      NULL,         "Time Stop",        "RB+Y" },
    { "slowmo",      "pad_slowmo",      "slowmo",      NULL,         "Slow-Mo",          "RB+X" },
    { "slowmo_down", "pad_slowmo_down", "slowmo_down", NULL,         "Slow-Mo Slower",   "DOWN" },
    { "slowmo_up",   "pad_slowmo_up",   "slowmo_up",   NULL,         "Slow-Mo Faster",   "UP" },
    { "rewind",      "pad_rewind",      "rewind",      NULL,         "Rewind",           "RB+A" },
    { "rewind_down", "pad_speed_down",  "rewind_down", "speed_down", "Rewind -",         "DOWN" },
    { "rewind_up",   "pad_speed_up",    "rewind_up",   "speed_up",   "Rewind +",         "UP" },
    { "bm_save",     "pad_bm_save",     "bm_save",     NULL,         "Bookmark Save",    "RB+LS" },
    { "bm_restore",  "pad_bm_restore",  "bm_restore",  NULL,         "Bookmark Restore", "RB+RS" },
    { "vel_toggle",  "pad_vel_toggle",  "vel_toggle",  NULL,         "Velocity Toggle",  "RB+B" },
    { "dev_hud",     "pad_dev_hud",     "dev_hud",     NULL,         "Dev HUD Toggle",   "LB+LS" },
    { "panic",       "pad_panic",       "panic",       NULL,         "Panic Reset",      "RB+LB+BACK" }
};
#define RVI_VM_GP_COUNT (sizeof(RVI_VM_GP_BINDS) / sizeof(RVI_VM_GP_BINDS[0]))

static const char RVI_VM_GP_TARGET_OPTIONS[] =
    "Menu\nTime Stop\nSlow-Mo\nSlow-Mo Slower\nSlow-Mo Faster\n"
    "Rewind\nRewind -\nRewind +\nBookmark Save\nBookmark Restore\n"
    "Velocity Toggle\nDev HUD Toggle\nPanic Reset";

/* Authoritative main ViceMenu page definition (NO ui_mode toggle: config-only!). */
static const rvi_vm_item_def RVI_VM_ITEMS[] = {
    { "dev_hud_visible",        "Dev HUD",                  NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         1, 0, 1, 1, NULL, 0 },
    { "slowmo_speed",           "Slow-Mo Speed",            NULL,                             VH_ITEM_SLIDER, RVI_VM_SPEED_PCT,   30, 5, 100, 5, NULL, 0 },
    { "slowmo_backend",         "Slow-Mo Backend",          "timescale\nfocus",               VH_ITEM_CHOICE, RVI_VM_STR_CHOICE,   0, 0, 1, 1, RVI_VM_OPTS_BACKEND, 2 },
    { "slowmo_keep_on_action",  "Keep Slow-Mo On Action",   NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         1, 0, 1, 1, NULL, 0 },
    { "preserve_velocity",      "Return Velocity",          "ZERO\nKEEP",                     VH_ITEM_CHOICE, RVI_VM_BOOL_CHOICE,  1, 0, 1, 1, NULL, 2 },
    { "rewind_speed_idx",       "Rewind Speed",             "0.5x\n1.0x\n2.0x\n4.0x",         VH_ITEM_CHOICE, RVI_VM_IDX1_CHOICE,  1, 0, 3, 1, NULL, 4 },
    { "rewind_enabled",         "Rewind Enabled",           NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         1, 0, 1, 1, NULL, 0 },
    { "time_stop_freeze_world", "Freeze World On Stop",     NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         1, 0, 1, 1, NULL, 0 },
    { "time_stop_mode",         "Time Stop (world=dev)",  "all\nworld_only",                VH_ITEM_CHOICE, RVI_VM_STR_CHOICE,   0, 0, 1, 1, RVI_VM_OPTS_TS_MODE, 2 },
    { "bookmark_slot",          "Bookmark Slot",            NULL,                             VH_ITEM_SLIDER, RVI_VM_INT,          0, 0, 9, 1, NULL, 0 },
    { "bookmark_in_veh_policy", "Bookmark Veh Policy",      "teleport_vehicle\nexit_vehicle", VH_ITEM_CHOICE, RVI_VM_STR_CHOICE,   0, 0, 1, 1, RVI_VM_OPTS_VEH_POLICY, 2 },
    { NULL,                     "Post-Restore Actions",     NULL,                             VH_ITEM_INFO,   RVI_VM_NONE,         0, 0, 0, 0, NULL, 0 },
    { "bm_post_repair_vehicle", "Repair Vehicle Fully",     NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         1, 0, 1, 1, NULL, 0 },
    { "bm_post_heal_player",    "Restore Player Health",    NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         1, 0, 1, 1, NULL, 0 },
    { "bm_post_clear_wanted",   "Clear Wanted Level",       NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         0, 0, 1, 1, NULL, 0 },
    { "bm_post_refill_stamina", "Refill Stamina",           NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         0, 0, 1, 1, NULL, 0 },
    { "bm_post_refill_focus",   "Refill Focus",             NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         0, 0, 1, 1, NULL, 0 },
    { "bm_post_extinguish_fire","Extinguish Fire",          NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         0, 0, 1, 1, NULL, 0 },
    { "bm_post_flip_upright",   "Flip Vehicle Upright",     NULL,                             VH_ITEM_TOGGLE, RVI_VM_BOOL,         0, 0, 1, 1, NULL, 0 },
    { NULL,                     "Keybinds",                 NULL,                             VH_ITEM_INFO,   RVI_VM_NONE,         0, 0, 0, 0, NULL, 0 },
    { "open_kb_binds",          "Keyboard Binds",           NULL,                             VH_ITEM_LINK,   RVI_VM_OPEN_KB_PAGE, 0, 0, 0, 0, NULL, 0 },
    { "open_gp_binds",          "Gamepad Binds",            NULL,                             VH_ITEM_LINK,   RVI_VM_OPEN_GP_PAGE, 0, 0, 0, 0, NULL, 0 },
    { NULL,                     "Config",                   NULL,                             VH_ITEM_INFO,   RVI_VM_NONE,         0, 0, 0, 0, NULL, 0 },
    { "save",                   "Save Config",              NULL,                             VH_ITEM_ACTION, RVI_VM_ACTION,       0, 0, 0, 0, NULL, 0 },
    { "reload",                 "Reload Config",            NULL,                             VH_ITEM_ACTION, RVI_VM_ACTION,       0, 0, 0, 0, NULL, 0 },
    { "reset",                  "Reset Defaults",           NULL,                             VH_ITEM_ACTION, RVI_VM_ACTION,       0, 0, 0, 0, NULL, 0 }
};

#define RVI_VM_ITEM_COUNT (sizeof(RVI_VM_ITEMS) / sizeof(RVI_VM_ITEMS[0]))

typedef struct rvi_vm_seed {
    int  vals[RVI_VM_ITEM_COUNT];
    char kb_vals[RVI_VM_KB_COUNT][RVI_VM_BIND_VAL_CAP];
    char gp_vals[RVI_VM_GP_COUNT][RVI_VM_BIND_VAL_CAP];
} rvi_vm_seed;

typedef struct rvi_vm_ops {
    PFN_menuPageAdd  menuPageAdd;
    PFN_menuItemAdd  menuItemAdd;
    PFN_menuItemSet  menuItemSet;
    PFN_menuPageOpen menuPageOpen;
    PFN_eventEmit    eventEmit;
} rvi_vm_ops;

typedef struct rvi_vm_state {
    int      page_id;
    int      kb_page_id;
    int      gp_page_id;
    int      item_ids[RVI_VM_ITEM_COUNT];
    int      cur_vals[RVI_VM_ITEM_COUNT];
    bool     has_val[RVI_VM_ITEM_COUNT];
    int      kb_back_item_id;
    int      kb_item_ids[RVI_VM_KB_COUNT];
    int      kb_val_ids[RVI_VM_KB_COUNT];
    int      kb_cur_vals[RVI_VM_KB_COUNT];
    bool     kb_has_val[RVI_VM_KB_COUNT];
    int      kb_clear_target_item_id;
    int      kb_clear_btn_item_id;
    int      kb_clear_target_idx;
    char     kb_labels[RVI_VM_KB_COUNT][RVI_VM_BIND_LABEL_CAP];
    char     kb_act_labels[RVI_VM_KB_COUNT][RVI_VM_BIND_LABEL_CAP];
    int      gp_back_item_id;
    int      gp_item_ids[RVI_VM_GP_COUNT];
    int      gp_val_ids[RVI_VM_GP_COUNT];
    int      gp_cur_vals[RVI_VM_GP_COUNT];
    bool     gp_has_val[RVI_VM_GP_COUNT];
    int      gp_clear_target_item_id;
    int      gp_clear_btn_item_id;
    int      gp_clear_target_idx;
    char     gp_labels[RVI_VM_GP_COUNT][RVI_VM_BIND_LABEL_CAP];
    char     gp_act_labels[RVI_VM_GP_COUNT][RVI_VM_BIND_LABEL_CAP];
    uint64_t reset_armed_ms;
    LONG     syncing;
} rvi_vm_state;

static void rvi_vm_format_set_label(char dst[RVI_VM_BIND_LABEL_CAP], const char *base_label) {
    size_t pos = 0u;
    dst[0] = '\0';
    (void)rvi_buf_append_cstr(dst, RVI_VM_BIND_LABEL_CAP, &pos, "  Set ");
    (void)rvi_buf_append_cstr(dst, RVI_VM_BIND_LABEL_CAP, &pos, base_label ? base_label : "");
}

static int rvi_vm_kb_str_to_idx(const char *s, size_t len) {
    size_t a = 0u, b = len;
    if (!s) return 0;
    rvi_trim_span(s, &a, &b);
    if (a >= b) return 0;
    const char *p = s + a;
    size_t n = b - a;
    if (rvi_ascii_ieq_span(p, n, "none") || rvi_ascii_ieq_span(p, n, "unbound")) return 0;
    if (rvi_ascii_ieq_span(p, n, "press key...")) return RVI_VM_KB_IDX_CAPTURING;
    if (n >= 3u && p[n - 3u] == '.' && p[n - 2u] == '.' && p[n - 1u] == '.') return RVI_VM_KB_IDX_CAPTURING;

    /* Detect modifier combos (e.g. "Shift+Home", "Ctrl+T", "Alt+Z", "Ctrl+Shift+T"). */
    bool has_plus = false;
    for (size_t i = 0u; i < n; ++i) {
        if (p[i] == '+') { has_plus = true; break; }
    }
    if (has_plus) {
        bool has_ctrl = false, has_shift = false, has_alt = false;
        size_t pos = 0u;
        while (pos < n) {
            size_t tok_s = pos, tok_e = pos;
            while (tok_e < n && p[tok_e] != '+') tok_e++;
            rvi_trim_span(p, &tok_s, &tok_e);
            if (tok_e < n) { /* modifier prefix token */
                const char *tp = p + tok_s;
                size_t tn = tok_e - tok_s;
                if (rvi_ascii_ieq_span(tp, tn, "ctrl") || rvi_ascii_ieq_span(tp, tn, "lctrl") || rvi_ascii_ieq_span(tp, tn, "rctrl") || rvi_ascii_ieq_span(tp, tn, "control")) has_ctrl = true;
                else if (rvi_ascii_ieq_span(tp, tn, "shift") || rvi_ascii_ieq_span(tp, tn, "lshift") || rvi_ascii_ieq_span(tp, tn, "rshift")) has_shift = true;
                else if (rvi_ascii_ieq_span(tp, tn, "alt") || rvi_ascii_ieq_span(tp, tn, "lalt") || rvi_ascii_ieq_span(tp, tn, "ralt") || rvi_ascii_ieq_span(tp, tn, "menu")) has_alt = true;
            }
            pos = (tok_e < n) ? (tok_e + 1u) : n;
        }
        int mod_n = (has_ctrl ? 1 : 0) + (has_shift ? 1 : 0) + (has_alt ? 1 : 0);
        if (mod_n == 1) {
            if (has_ctrl) return RVI_VM_KB_IDX_CTRL_COMBO;
            if (has_shift) return RVI_VM_KB_IDX_SHIFT_COMBO;
            return RVI_VM_KB_IDX_ALT_COMBO;
        }
        return RVI_VM_KB_IDX_COMBO;
    }

    for (size_t i = 0u; i < RVI_VM_KB_KEY_COUNT; ++i) {
        if (rvi_ascii_ieq_span(p, n, RVI_VM_KB_KEY_NAMES[i])) {
            return (int)i;
        }
    }
    /* Common INI aliases */
    if (rvi_ascii_ieq_span(p, n, "return")) return rvi_vm_kb_str_to_idx("Enter", 5u);
    if (rvi_ascii_ieq_span(p, n, "del"))    return rvi_vm_kb_str_to_idx("Delete", 6u);
    if (rvi_ascii_ieq_span(p, n, "bs") || rvi_ascii_ieq_span(p, n, "back")) return rvi_vm_kb_str_to_idx("Backspace", 9u);
    if (rvi_ascii_ieq_span(p, n, "\\"))     return rvi_vm_kb_str_to_idx("Backslash", 9u);
    if (rvi_ascii_ieq_span(p, n, "/"))      return rvi_vm_kb_str_to_idx("Slash", 5u);
    if (rvi_ascii_ieq_span(p, n, "-"))      return rvi_vm_kb_str_to_idx("Minus", 5u);
    if (rvi_ascii_ieq_span(p, n, "="))      return rvi_vm_kb_str_to_idx("Equals", 6u);
    if (rvi_ascii_ieq_span(p, n, "lshift") || rvi_ascii_ieq_span(p, n, "rshift")) return rvi_vm_kb_str_to_idx("Shift", 5u);
    if (rvi_ascii_ieq_span(p, n, "lctrl") || rvi_ascii_ieq_span(p, n, "rctrl") || rvi_ascii_ieq_span(p, n, "control")) return rvi_vm_kb_str_to_idx("Ctrl", 4u);
    if (rvi_ascii_ieq_span(p, n, "lalt") || rvi_ascii_ieq_span(p, n, "ralt") || rvi_ascii_ieq_span(p, n, "menu")) return rvi_vm_kb_str_to_idx("Alt", 3u);
    return RVI_VM_KB_IDX_COMBO;
}

static uint32_t rvi_vm_gp_combo_mask(const char *s, size_t len) {
    uint32_t mask = 0u;
    size_t pos = 0u;
    while (pos < len) {
        size_t a = pos, b = pos;
        while (b < len && s[b] != '+') b++;
        rvi_trim_span(s, &a, &b);
        if (a >= b) return 0u;
        const char *tp = s + a;
        size_t tn = b - a;
        bool matched = false;
        for (size_t i = 0u; i < RVI_VM_GP_BTN_COUNT; ++i) {
            if (rvi_ascii_ieq_span(tp, tn, RVI_VM_GP_BTN_NAMES[i])) {
                mask |= (1u << (uint32_t)i);
                matched = true;
                break;
            }
        }
        if (!matched) {
            if (rvi_ascii_ieq_span(tp, tn, "l1") || rvi_ascii_ieq_span(tp, tn, "lbumper")) mask |= (1u << 4u);
            else if (rvi_ascii_ieq_span(tp, tn, "r1") || rvi_ascii_ieq_span(tp, tn, "rbumper")) mask |= (1u << 5u);
            else if (rvi_ascii_ieq_span(tp, tn, "l2")) mask |= (1u << 6u);
            else if (rvi_ascii_ieq_span(tp, tn, "r2")) mask |= (1u << 7u);
            else if (rvi_ascii_ieq_span(tp, tn, "l3")) mask |= (1u << 8u);
            else if (rvi_ascii_ieq_span(tp, tn, "r3")) mask |= (1u << 9u);
            else if (rvi_ascii_ieq_span(tp, tn, "select") || rvi_ascii_ieq_span(tp, tn, "view")) mask |= (1u << 10u);
            else if (rvi_ascii_ieq_span(tp, tn, "options") || rvi_ascii_ieq_span(tp, tn, "menu")) mask |= (1u << 11u);
            else if (rvi_ascii_ieq_span(tp, tn, "dpad_up")) mask |= (1u << 12u);
            else if (rvi_ascii_ieq_span(tp, tn, "dpad_down")) mask |= (1u << 13u);
            else if (rvi_ascii_ieq_span(tp, tn, "dpad_left")) mask |= (1u << 14u);
            else if (rvi_ascii_ieq_span(tp, tn, "dpad_right")) mask |= (1u << 15u);
            else return 0u;
        }
        pos = (b < len) ? (b + 1u) : len;
    }
    return mask;
}

static int rvi_vm_gp_str_to_idx(const char *s, size_t len) {
    size_t a = 0u, b = len;
    if (!s) return 0;
    rvi_trim_span(s, &a, &b);
    if (a >= b) return 0;
    const char *p = s + a;
    size_t n = b - a;
    if (rvi_ascii_ieq_span(p, n, "none") || rvi_ascii_ieq_span(p, n, "unbound")) return 0;
    if (rvi_ascii_ieq_span(p, n, "press buttons...")) return RVI_VM_GP_IDX_CAPTURING;
    if (n >= 3u && p[n - 3u] == '.' && p[n - 2u] == '.' && p[n - 1u] == '.') return RVI_VM_GP_IDX_CAPTURING;

    uint32_t want = rvi_vm_gp_combo_mask(p, n);
    if (want == 0u) return RVI_VM_GP_IDX_CUSTOM;
    for (size_t i = 1u; i < RVI_VM_GP_PRESET_COUNT; ++i) {
        if (rvi_vm_gp_combo_mask(RVI_VM_GP_PRESETS[i], strlen(RVI_VM_GP_PRESETS[i])) == want) {
            return (int)i;
        }
    }
    return RVI_VM_GP_IDX_CUSTOM;
}

static void rvi_vm_format_bind_label(char dst[RVI_VM_BIND_LABEL_CAP], const char *base_label, const char *val_text, size_t val_len) {
    char tmp[RVI_VM_BIND_LABEL_CAP];
    size_t pos = 0u;
    tmp[0] = '\0';
    (void)rvi_buf_append_cstr(tmp, sizeof(tmp), &pos, base_label ? base_label : "");
    (void)rvi_buf_append_cstr(tmp, sizeof(tmp), &pos, ": ");
    if (!val_text || val_len == 0u) {
        (void)rvi_buf_append_cstr(tmp, sizeof(tmp), &pos, "None");
    } else {
        size_t avail = sizeof(tmp) - 1u - pos;
        size_t copy_n = (val_len < avail) ? val_len : avail;
        for (size_t i = 0u; i < copy_n; ++i) {
            unsigned char ch = (unsigned char)val_text[i];
            if (ch < 0x20u || ch == 0x7Fu) {
                copy_n = i;
                break;
            }
        }
        if (copy_n > 0u) {
            memcpy(tmp + pos, val_text, copy_n);
            pos += copy_n;
            tmp[pos] = '\0';
        } else {
            (void)rvi_buf_append_cstr(tmp, sizeof(tmp), &pos, "None");
        }
    }
    if (strcmp(dst, tmp) != 0) {
        memcpy(dst, tmp, pos + 1u);
    }
}

static void rvi_vm_copy_bind_val(char dst[RVI_VM_BIND_VAL_CAP], const char *src, size_t len) {
    size_t n = (len < RVI_VM_BIND_VAL_CAP - 1u) ? len : (RVI_VM_BIND_VAL_CAP - 1u);
    if (!src || n == 0u) {
        memcpy(dst, "None", 5u);
        return;
    }
    size_t out = 0u;
    for (size_t i = 0u; i < n; ++i) {
        unsigned char ch = (unsigned char)src[i];
        if (ch < 0x20u || ch == 0x7Fu) {
            break;
        }
        dst[out++] = (char)ch;
    }
    if (out == 0u) {
        memcpy(dst, "None", 5u);
    } else {
        dst[out] = '\0';
    }
}

static void rvi_vm_state_reset(rvi_vm_state *st) {
    if (!st) {
        return;
    }
    st->page_id = 0;
    st->kb_page_id = 0;
    st->gp_page_id = 0;
    for (size_t i = 0u; i < RVI_VM_ITEM_COUNT; ++i) {
        st->item_ids[i] = -1;
        st->cur_vals[i] = RVI_VM_ITEMS[i].def_val;
        st->has_val[i] = false;
    }
    st->kb_back_item_id = -1;
    st->kb_clear_target_item_id = -1;
    st->kb_clear_btn_item_id = -1;
    st->kb_clear_target_idx = 0;
    for (size_t i = 0u; i < RVI_VM_KB_COUNT; ++i) {
        st->kb_item_ids[i] = -1;
        st->kb_val_ids[i] = -1;
        st->kb_cur_vals[i] = rvi_vm_kb_str_to_idx(RVI_VM_KB_BINDS[i].def_text, strlen(RVI_VM_KB_BINDS[i].def_text));
        st->kb_has_val[i] = false;
        st->kb_labels[i][0] = '\0';
        st->kb_act_labels[i][0] = '\0';
        rvi_vm_format_bind_label(st->kb_labels[i], RVI_VM_KB_BINDS[i].label,
                                 RVI_VM_KB_BINDS[i].def_text, strlen(RVI_VM_KB_BINDS[i].def_text));
        rvi_vm_format_set_label(st->kb_act_labels[i], RVI_VM_KB_BINDS[i].label);
    }
    st->gp_back_item_id = -1;
    st->gp_clear_target_item_id = -1;
    st->gp_clear_btn_item_id = -1;
    st->gp_clear_target_idx = 0;
    for (size_t i = 0u; i < RVI_VM_GP_COUNT; ++i) {
        st->gp_item_ids[i] = -1;
        st->gp_val_ids[i] = -1;
        st->gp_cur_vals[i] = rvi_vm_gp_str_to_idx(RVI_VM_GP_BINDS[i].def_text, strlen(RVI_VM_GP_BINDS[i].def_text));
        st->gp_has_val[i] = false;
        st->gp_labels[i][0] = '\0';
        st->gp_act_labels[i][0] = '\0';
        rvi_vm_format_bind_label(st->gp_labels[i], RVI_VM_GP_BINDS[i].label,
                                 RVI_VM_GP_BINDS[i].def_text, strlen(RVI_VM_GP_BINDS[i].def_text));
        rvi_vm_format_set_label(st->gp_act_labels[i], RVI_VM_GP_BINDS[i].label);
    }
    st->reset_armed_ms = 0u;
    InterlockedExchange(&st->syncing, 0);
}

static size_t rvi_vm_find_def_by_key(const char *key, size_t klen);

static size_t rvi_vm_find_bind_by_ini_key(const rvi_vm_bind_def *defs, size_t count, const char *key, size_t klen) {
    for (size_t i = 0u; i < count; ++i) {
        if (rvi_ascii_ieq_span(key, klen, defs[i].ini_key)) {
            return i;
        }
        if (defs[i].alias_key && rvi_ascii_ieq_span(key, klen, defs[i].alias_key)) {
            return i;
        }
    }
    return count;
}

static size_t rvi_vm_find_bind_by_action(const rvi_vm_bind_def *defs, size_t count, const char *act, size_t alen) {
    for (size_t i = 0u; i < count; ++i) {
        if (strlen(defs[i].action) == alen && memcmp(defs[i].action, act, alen) == 0) {
            return i;
        }
    }
    return count;
}

static bool rvi_parse_span_bool(const char *s, size_t len, int *out) {
    if (rvi_ascii_ieq_span(s, len, "true") || rvi_ascii_ieq_span(s, len, "1") ||
        rvi_ascii_ieq_span(s, len, "yes") || rvi_ascii_ieq_span(s, len, "on")) {
        *out = 1;
        return true;
    }
    if (rvi_ascii_ieq_span(s, len, "false") || rvi_ascii_ieq_span(s, len, "0") ||
        rvi_ascii_ieq_span(s, len, "no") || rvi_ascii_ieq_span(s, len, "off")) {
        *out = 0;
        return true;
    }
    return false;
}

static bool rvi_parse_span_double(const char *s, size_t len, double *out) {
    rvi_jcursor c = { s, len, 0u };
    if (!rvi_j_parse_double(&c, out)) {
        return false;
    }
    return c.pos == c.len;
}

/*
 * Seed ViceMenu initial values & bind display labels from RewindVI.ini before menuItemAdd()
 * so UI matches disk config (including keyboard combos & gamepad combos) from frame 0.
 */
static void rvi_vm_seed_from_ini_full(const char *ini_text, size_t ini_len, rvi_vm_seed *out_seed) {
    for (size_t i = 0u; i < RVI_VM_ITEM_COUNT; ++i) {
        out_seed->vals[i] = RVI_VM_ITEMS[i].def_val;
    }
    for (size_t i = 0u; i < RVI_VM_KB_COUNT; ++i) {
        rvi_vm_copy_bind_val(out_seed->kb_vals[i], RVI_VM_KB_BINDS[i].def_text, strlen(RVI_VM_KB_BINDS[i].def_text));
    }
    for (size_t i = 0u; i < RVI_VM_GP_COUNT; ++i) {
        rvi_vm_copy_bind_val(out_seed->gp_vals[i], RVI_VM_GP_BINDS[i].def_text, strlen(RVI_VM_GP_BINDS[i].def_text));
    }
    if (!ini_text || ini_len == 0u) {
        return;
    }
    size_t pos = 0u;
    if (ini_len >= 3u && (unsigned char)ini_text[0] == 0xEFu &&
        (unsigned char)ini_text[1] == 0xBBu && (unsigned char)ini_text[2] == 0xBFu) {
        pos = 3u;
    }
    char section[24] = {0};
    size_t sec_len = 0u;

    while (pos < ini_len) {
        size_t ls = pos, le = pos;
        while (le < ini_len && ini_text[le] != '\n' && ini_text[le] != '\r') ++le;
        pos = le;
        if (pos < ini_len) {
            pos += (ini_text[pos] == '\r' && pos + 1u < ini_len && ini_text[pos + 1u] == '\n') ? 2u : 1u;
        }
        size_t s = ls, e = le;
        rvi_trim_span(ini_text, &s, &e);
        if (s >= e || ini_text[s] == ';' || ini_text[s] == '#') continue;

        if (ini_text[s] == '[') {
            size_t cl = s + 1u;
            while (cl < e && ini_text[cl] != ']') ++cl;
            sec_len = 0u;
            section[0] = '\0';
            if (cl < e) {
                size_t ns = s + 1u, ne = cl;
                rvi_trim_span(ini_text, &ns, &ne);
                size_t n = ne - ns;
                if (n > 0u && n < sizeof(section)) {
                    for (size_t k = 0u; k < n; ++k) {
                        section[k] = (char)rvi_ascii_lower((unsigned char)ini_text[ns + k]);
                    }
                    section[n] = '\0';
                    sec_len = n;
                }
            }
            continue;
        }
        if (sec_len == 0u) continue;

        size_t eq = s;
        while (eq < e && ini_text[eq] != '=') ++eq;
        if (eq >= e) continue;

        size_t ks = s, ke = eq, vs = eq + 1u, ve = e;
        rvi_trim_span(ini_text, &ks, &ke);
        rvi_trim_span(ini_text, &vs, &ve);
        if (ks >= ke || vs >= ve) continue;

        /* Strip matching quotes or whitespace-preceded inline comment. */
        if (ini_text[vs] == '"' || ini_text[vs] == '\'') {
            char q = ini_text[vs];
            size_t qc = vs + 1u;
            while (qc < ve && ini_text[qc] != q) ++qc;
            if (qc >= ve) continue;
            vs += 1u;
            ve = qc;
            rvi_trim_span(ini_text, &vs, &ve);
        } else {
            bool prev_ws = false;
            for (size_t i = vs; i < ve; ++i) {
                char ch = ini_text[i];
                if ((ch == ';' || ch == '#') && prev_ws) { ve = i; break; }
                prev_ws = (ch == ' ' || ch == '\t');
            }
            rvi_trim_span(ini_text, &vs, &ve);
        }
        if (vs >= ve) continue;

        const char *kptr = ini_text + ks;
        size_t klen = ke - ks;
        const char *vptr = ini_text + vs;
        size_t vlen = ve - vs;

        if (sec_len == 8u && memcmp(section, "keybinds", 8u) == 0) {
            size_t bi = rvi_vm_find_bind_by_ini_key(RVI_VM_KB_BINDS, RVI_VM_KB_COUNT, kptr, klen);
            if (bi < RVI_VM_KB_COUNT) {
                if (rvi_ascii_ieq_span(vptr, vlen, "unbound") || rvi_ascii_ieq_span(vptr, vlen, "none")) {
                    rvi_vm_copy_bind_val(out_seed->kb_vals[bi], "None", 4u);
                } else {
                    rvi_vm_copy_bind_val(out_seed->kb_vals[bi], vptr, vlen);
                }
            }
            continue;
        }
        if (sec_len == 7u && memcmp(section, "gamepad", 7u) == 0) {
            size_t bi = rvi_vm_find_bind_by_ini_key(RVI_VM_GP_BINDS, RVI_VM_GP_COUNT, kptr, klen);
            if (bi < RVI_VM_GP_COUNT) {
                if (rvi_ascii_ieq_span(vptr, vlen, "unbound") || rvi_ascii_ieq_span(vptr, vlen, "none")) {
                    rvi_vm_copy_bind_val(out_seed->gp_vals[bi], "None", 4u);
                } else {
                    rvi_vm_copy_bind_val(out_seed->gp_vals[bi], vptr, vlen);
                }
            }
            continue;
        }

        char cfg_key[40];
        size_t cklen = 0u;
        cfg_key[0] = '\0';
        if (sec_len == 7u && memcmp(section, "general", 7u) == 0) {
            if (rvi_ascii_ieq_span(kptr, klen, "dev_hud_visible") ||
                rvi_ascii_ieq_span(kptr, klen, "preserve_velocity") ||
                rvi_ascii_ieq_span(kptr, klen, "time_stop_freeze_world")) {
                if (klen < sizeof(cfg_key)) {
                    for (size_t i = 0u; i < klen; ++i) cfg_key[i] = (char)rvi_ascii_lower((unsigned char)kptr[i]);
                    cfg_key[klen] = '\0';
                    cklen = klen;
                }
            }
        } else if (sec_len == 8u && memcmp(section, "timestop", 8u) == 0 && rvi_ascii_ieq_span(kptr, klen, "mode")) {
            memcpy(cfg_key, "time_stop_mode", 15u); cklen = 14u;
        } else if (sec_len == 6u && memcmp(section, "slowmo", 6u) == 0) {
            if (rvi_ascii_ieq_span(kptr, klen, "backend")) { memcpy(cfg_key, "slowmo_backend", 15u); cklen = 14u; }
            else if (rvi_ascii_ieq_span(kptr, klen, "speed")) { memcpy(cfg_key, "slowmo_speed", 13u); cklen = 12u; }
            else if (rvi_ascii_ieq_span(kptr, klen, "keep_on_action")) { memcpy(cfg_key, "slowmo_keep_on_action", 22u); cklen = 21u; }
        } else if (sec_len == 6u && memcmp(section, "rewind", 6u) == 0) {
            if (rvi_ascii_ieq_span(kptr, klen, "enabled") || rvi_ascii_ieq_span(kptr, klen, "rewind_enabled")) {
                memcpy(cfg_key, "rewind_enabled", 15u); cklen = 14u;
            } else if (rvi_ascii_ieq_span(kptr, klen, "speed_idx")) {
                memcpy(cfg_key, "rewind_speed_idx", 17u); cklen = 16u;
            } else if (rvi_ascii_ieq_span(kptr, klen, "anim_mode") || rvi_ascii_ieq_span(kptr, klen, "rewind_anim_mode")) {
                continue; /* legacy stub: silently ignored */
            }
        } else if (sec_len == 8u && memcmp(section, "bookmark", 8u) == 0) {
            if (rvi_ascii_ieq_span(kptr, klen, "slot")) { memcpy(cfg_key, "bookmark_slot", 14u); cklen = 13u; }
            else if (rvi_ascii_ieq_span(kptr, klen, "in_veh_policy")) { memcpy(cfg_key, "bookmark_in_veh_policy", 23u); cklen = 22u; }
            else if (klen + 3u < sizeof(cfg_key) && klen >= 5u &&
                     rvi_ascii_ieq_span(kptr, 5u, "post_")) {
                memcpy(cfg_key, "bm_", 3u);
                for (size_t i = 0u; i < klen; ++i) cfg_key[3u + i] = (char)rvi_ascii_lower((unsigned char)kptr[i]);
                cklen = 3u + klen;
                cfg_key[cklen] = '\0';
            }
        }
        if (cklen == 0u) continue;
        size_t idx = rvi_vm_find_def_by_key(cfg_key, cklen);
        if (idx >= RVI_VM_ITEM_COUNT) continue;
        const rvi_vm_item_def *def = &RVI_VM_ITEMS[idx];
        switch (def->vtype) {
            case RVI_VM_BOOL:
            case RVI_VM_BOOL_CHOICE: {
                int bv = 0;
                if (rvi_parse_span_bool(vptr, vlen, &bv)) out_seed->vals[idx] = bv;
                break;
            }
            case RVI_VM_SPEED_PCT: {
                double d = 0.0;
                if (rvi_parse_span_double(vptr, vlen, &d)) {
                    int pct = (d <= (double)def->min_val / 100.0) ? def->min_val :
                              (d >= (double)def->max_val / 100.0) ? def->max_val : (int)(d * 100.0 + 0.5);
                    if (pct < def->min_val) pct = def->min_val;
                    if (pct > def->max_val) pct = def->max_val;
                    out_seed->vals[idx] = pct;
                }
                break;
            }
            case RVI_VM_IDX1_CHOICE: {
                double d = 0.0;
                if (rvi_parse_span_double(vptr, vlen, &d) && d >= 1.0 && d <= (double)def->opt_count) {
                    out_seed->vals[idx] = (int)d - 1;
                }
                break;
            }
            case RVI_VM_INT: {
                double d = 0.0;
                if (rvi_parse_span_double(vptr, vlen, &d)) {
                    int iv = (d <= (double)def->min_val) ? def->min_val :
                             (d >= (double)def->max_val) ? def->max_val : (int)d;
                    out_seed->vals[idx] = iv;
                }
                break;
            }
            case RVI_VM_STR_CHOICE:
                if (def->opt_vals) {
                    for (int oi = 0; oi < def->opt_count; ++oi) {
                        if (rvi_ascii_ieq_span(vptr, vlen, def->opt_vals[oi])) {
                            out_seed->vals[idx] = oi;
                            break;
                        }
                    }
                }
                break;
            default:
                break;
        }
    }
}

static bool rvi_format_menu_lock_ready(
    bool has_fg,
    bool has_pad_nav,
    bool has_key_block,
    bool has_ws,
    bool has_vm_page,
    char *dst,
    size_t dst_cap
) {
    size_t pos = 0u;
    if (!dst || dst_cap == 0u) {
        return false;
    }
    dst[0] = '\0';
    return rvi_buf_append_cstr(dst, dst_cap, &pos, "{\"ok\":true,\"frame_guard\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, has_fg ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"pad_nav\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, has_pad_nav ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"key_block\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, has_key_block ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"world_scan\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, has_ws ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"world_freeze\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, has_ws ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"world_freeze_ver\":1,\"vm_page\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, has_vm_page ? "true}" : "false}");
}

static bool rvi_vm_should_subscribe_events(rvi_ui_mode ui_mode, const rvi_vm_state *st) {
    return (ui_mode == RVI_UI_MODE_VICEMENU) && (st != NULL) && (st->page_id > 0);
}

static bool rvi_vm_register_page_seeded(
    HMODULE mod,
    rvi_ui_mode ui_mode,
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    VhMenuCallback cb,
    const rvi_vm_seed *seed
) {
    if (!st) {
        return false;
    }
    rvi_vm_state_reset(st);
    if (ui_mode != RVI_UI_MODE_VICEMENU) {
        return false;
    }
    if (!ops || !ops->menuPageAdd || !ops->menuItemAdd) {
        return false;
    }

    int page_id = ops->menuPageAdd(mod, "RewindVI");
    if (page_id <= 0) {
        return false;
    }
    st->page_id = page_id;

    int kb_page_id = ops->menuPageAdd(mod, "RewindVI - Keyboard Binds");
    if (kb_page_id > 0) {
        st->kb_page_id = kb_page_id;
    }
    int gp_page_id = ops->menuPageAdd(mod, "RewindVI - Gamepad Binds");
    if (gp_page_id > 0) {
        st->gp_page_id = gp_page_id;
    }

    /* Populate main RewindVI page. */
    for (size_t i = 0u; i < RVI_VM_ITEM_COUNT; ++i) {
        const rvi_vm_item_def *def = &RVI_VM_ITEMS[i];
        int init_val = seed ? seed->vals[i] : def->def_val;
        VhMenuItem item;
        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = def->kind;
        item.label = def->label;
        item.options = def->options;
        item.value = init_val;
        item.min = def->min_val;
        item.max = def->max_val;
        item.step = def->step_val;
        if (def->vtype == RVI_VM_OPEN_KB_PAGE) {
            if (st->kb_page_id <= 0) {
                st->item_ids[i] = -1;
                continue;
            }
            item.link = st->kb_page_id;
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(i + 1u);
        } else if (def->vtype == RVI_VM_OPEN_GP_PAGE) {
            if (st->gp_page_id <= 0) {
                st->item_ids[i] = -1;
                continue;
            }
            item.link = st->gp_page_id;
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(i + 1u);
        } else if (def->kind != VH_ITEM_INFO && def->kind != VH_ITEM_LINK) {
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(i + 1u); /* 1-based def index */
        }
        int item_id = ops->menuItemAdd(page_id, &item);
        st->item_ids[i] = item_id;
        if (item_id >= 0) {
            st->cur_vals[i] = init_val;
            st->has_val[i] = true;
        }
    }

    /* Populate Keyboard Binds subpage (all 14 actions, live-capture buttons + Back + safe Clear). */
    if (st->kb_page_id > 0) {
        VhMenuItem item;
        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_ACTION;
        item.label = "Back";
        item.callback = cb;
        item.ctx = (void *)(uintptr_t)RVI_VM_TAG_KB_BACK;
        st->kb_back_item_id = ops->menuItemAdd(st->kb_page_id, &item);

        for (size_t i = 0u; i < RVI_VM_KB_COUNT; ++i) {
            const char *val = seed ? seed->kb_vals[i] : RVI_VM_KB_BINDS[i].def_text;
            size_t vlen = strlen(val);
            int choice_idx = rvi_vm_kb_str_to_idx(val, vlen);
            rvi_vm_format_bind_label(st->kb_labels[i], RVI_VM_KB_BINDS[i].label, val, vlen);
            rvi_vm_format_set_label(st->kb_act_labels[i], RVI_VM_KB_BINDS[i].label);

            /* Live-updating VH_ITEM_CHOICE readout (updated immediately via menuItemSet on ViceHook 0.28.1!). */
            memset(&item, 0, sizeof(item));
            item.size = (uint32_t)sizeof(item);
            item.kind = VH_ITEM_CHOICE;
            item.label = RVI_VM_KB_BINDS[i].label;
            item.options = RVI_VM_KB_KEY_OPTIONS;
            item.value = choice_idx;
            item.min = 0;
            item.max = RVI_VM_KB_OPT_MAX;
            item.step = 1;
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(RVI_VM_TAG_KB_VAL0 + i);
            st->kb_val_ids[i] = ops->menuItemAdd(st->kb_page_id, &item);
            if (st->kb_val_ids[i] >= 0) {
                st->kb_cur_vals[i] = choice_idx;
                st->kb_has_val[i] = true;
            }

            memset(&item, 0, sizeof(item));
            item.size = (uint32_t)sizeof(item);
            item.kind = VH_ITEM_ACTION;
            item.label = st->kb_act_labels[i];
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(RVI_VM_TAG_KB_FIRST + i);
            st->kb_item_ids[i] = ops->menuItemAdd(st->kb_page_id, &item);
        }

        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_INFO;
        item.label = "Unbind";
        (void)ops->menuItemAdd(st->kb_page_id, &item);

        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_CHOICE;
        item.label = "Clear Key Target";
        item.options = RVI_VM_KB_TARGET_OPTIONS;
        item.value = 0;
        item.min = 0;
        item.max = (int)(RVI_VM_KB_COUNT - 1u);
        item.step = 1;
        item.callback = cb;
        item.ctx = (void *)(uintptr_t)RVI_VM_TAG_KB_TARGET;
        st->kb_clear_target_item_id = ops->menuItemAdd(st->kb_page_id, &item);

        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_ACTION;
        item.label = "Clear Selected Key";
        item.callback = cb;
        item.ctx = (void *)(uintptr_t)RVI_VM_TAG_KB_CLEAR;
        st->kb_clear_btn_item_id = ops->menuItemAdd(st->kb_page_id, &item);
    }

    /* Populate Gamepad Binds subpage (all 13 actions, live-capture buttons + Back + safe Clear). */
    if (st->gp_page_id > 0) {
        VhMenuItem item;
        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_ACTION;
        item.label = "Back";
        item.callback = cb;
        item.ctx = (void *)(uintptr_t)RVI_VM_TAG_GP_BACK;
        st->gp_back_item_id = ops->menuItemAdd(st->gp_page_id, &item);

        for (size_t i = 0u; i < RVI_VM_GP_COUNT; ++i) {
            const char *val = seed ? seed->gp_vals[i] : RVI_VM_GP_BINDS[i].def_text;
            size_t vlen = strlen(val);
            int choice_idx = rvi_vm_gp_str_to_idx(val, vlen);
            rvi_vm_format_bind_label(st->gp_labels[i], RVI_VM_GP_BINDS[i].label, val, vlen);
            rvi_vm_format_set_label(st->gp_act_labels[i], RVI_VM_GP_BINDS[i].label);

            /* Live-updating VH_ITEM_CHOICE readout (updated immediately via menuItemSet on ViceHook 0.28.1!). */
            memset(&item, 0, sizeof(item));
            item.size = (uint32_t)sizeof(item);
            item.kind = VH_ITEM_CHOICE;
            item.label = RVI_VM_GP_BINDS[i].label;
            item.options = RVI_VM_GP_PRESET_OPTIONS;
            item.value = choice_idx;
            item.min = 0;
            item.max = RVI_VM_GP_OPT_MAX;
            item.step = 1;
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(RVI_VM_TAG_GP_VAL0 + i);
            st->gp_val_ids[i] = ops->menuItemAdd(st->gp_page_id, &item);
            if (st->gp_val_ids[i] >= 0) {
                st->gp_cur_vals[i] = choice_idx;
                st->gp_has_val[i] = true;
            }

            memset(&item, 0, sizeof(item));
            item.size = (uint32_t)sizeof(item);
            item.kind = VH_ITEM_ACTION;
            item.label = st->gp_act_labels[i];
            item.callback = cb;
            item.ctx = (void *)(uintptr_t)(RVI_VM_TAG_GP_FIRST + i);
            st->gp_item_ids[i] = ops->menuItemAdd(st->gp_page_id, &item);
        }

        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_INFO;
        item.label = "Unbind";
        (void)ops->menuItemAdd(st->gp_page_id, &item);

        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_CHOICE;
        item.label = "Clear Pad Target";
        item.options = RVI_VM_GP_TARGET_OPTIONS;
        item.value = 0;
        item.min = 0;
        item.max = (int)(RVI_VM_GP_COUNT - 1u);
        item.step = 1;
        item.callback = cb;
        item.ctx = (void *)(uintptr_t)RVI_VM_TAG_GP_TARGET;
        st->gp_clear_target_item_id = ops->menuItemAdd(st->gp_page_id, &item);

        memset(&item, 0, sizeof(item));
        item.size = (uint32_t)sizeof(item);
        item.kind = VH_ITEM_ACTION;
        item.label = "Clear Selected Pad";
        item.callback = cb;
        item.ctx = (void *)(uintptr_t)RVI_VM_TAG_GP_CLEAR;
        st->gp_clear_btn_item_id = ops->menuItemAdd(st->gp_page_id, &item);
    }

    return true;
}

#ifdef REWINDVI_BRIDGE_NO_DLLMAIN
static bool rvi_vm_register_page(
    HMODULE mod,
    rvi_ui_mode ui_mode,
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    VhMenuCallback cb
) {
    return rvi_vm_register_page_seeded(mod, ui_mode, ops, st, cb, NULL);
}
#endif

static bool rvi_vm_open_page(const rvi_vm_ops *ops, const rvi_vm_state *st) {
    if (!ops || !ops->menuPageOpen || !st || st->page_id <= 0) {
        return false;
    }
    return ops->menuPageOpen(st->page_id) != FALSE;
}

static bool rvi_vm_open_kb_page(const rvi_vm_ops *ops, const rvi_vm_state *st) {
    if (!ops || !ops->menuPageOpen || !st || st->kb_page_id <= 0) {
        return false;
    }
    return ops->menuPageOpen(st->kb_page_id) != FALSE;
}

static bool rvi_vm_open_gp_page(const rvi_vm_ops *ops, const rvi_vm_state *st) {
    if (!ops || !ops->menuPageOpen || !st || st->gp_page_id <= 0) {
        return false;
    }
    return ops->menuPageOpen(st->gp_page_id) != FALSE;
}

static bool rvi_vm_open_page_by_json(const rvi_vm_ops *ops, const rvi_vm_state *st, const char *json) {
    if (!json || json[0] == '\0') {
        return rvi_vm_open_page(ops, st);
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len == 0u || len > RVI_MAX_JSON_INPUT) {
        return rvi_vm_open_page(ops, st);
    }
    rvi_jcursor c = { json, len, 0u };
    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') {
        return rvi_vm_open_page(ops, st);
    }
    c.pos++;
    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') {
        return rvi_vm_open_page(ops, st);
    }
    for (;;) {
        char key[16];
        size_t klen = 0u;
        rvi_j_skip_ws(&c);
        size_t kstart = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key, sizeof(key), &klen, true);
        if (kst == RVI_ERR_TOO_LARGE) {
            c.pos = kstart;
            if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) break;
            klen = 0u;
        } else if (kst != RVI_OK) {
            break;
        }
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') break;
        c.pos++;
        rvi_j_skip_ws(&c);
        if (klen == 4u && memcmp(key, "page", 4u) == 0 && c.pos < c.len && c.s[c.pos] == '"') {
            char pval[24];
            size_t plen = 0u;
            if (rvi_j_decode_string(&c, pval, sizeof(pval), &plen, true) == RVI_OK) {
                if (plen == 8u && memcmp(pval, "keyboard", 8u) == 0) {
                    return rvi_vm_open_kb_page(ops, st);
                }
                if (plen == 7u && memcmp(pval, "gamepad", 7u) == 0) {
                    return rvi_vm_open_gp_page(ops, st);
                }
            }
            return rvi_vm_open_page(ops, st);
        }
        if (rvi_j_skip_value(&c, 1) != RVI_OK) break;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] == '}') break;
        if (c.s[c.pos] != ',') break;
        c.pos++;
    }
    return rvi_vm_open_page(ops, st);
}

static bool rvi_format_menu_action(size_t def_idx, int value, char *dst, size_t dst_cap) {
    if (!dst || dst_cap == 0u || def_idx >= RVI_VM_ITEM_COUNT) {
        return false;
    }
    const rvi_vm_item_def *def = &RVI_VM_ITEMS[def_idx];
    if (!def->key || def->vtype == RVI_VM_NONE) {
        return false;
    }

    size_t pos = 0u;
    dst[0] = '\0';
    if (def->vtype == RVI_VM_ACTION) {
        return rvi_buf_append_cstr(dst, dst_cap, &pos, "{\"kind\":\"action\",\"id\":\"") &&
               rvi_buf_append_cstr(dst, dst_cap, &pos, def->key) &&
               rvi_buf_append_bytes(dst, dst_cap, &pos, "\"}", 2u);
    }

    if (!rvi_buf_append_cstr(dst, dst_cap, &pos, "{\"kind\":\"set\",\"key\":\"") ||
        !rvi_buf_append_cstr(dst, dst_cap, &pos, def->key) ||
        !rvi_buf_append_cstr(dst, dst_cap, &pos, "\",\"value\":")) {
        dst[0] = '\0';
        return false;
    }

    switch (def->vtype) {
        case RVI_VM_BOOL:
        case RVI_VM_BOOL_CHOICE:
            if (!rvi_buf_append_cstr(dst, dst_cap, &pos, (value != 0) ? "true}" : "false}")) {
                dst[0] = '\0';
                return false;
            }
            return true;

        case RVI_VM_SPEED_PCT: {
            int pct = value;
            if (pct < def->min_val) pct = def->min_val;
            if (pct > def->max_val) pct = def->max_val;
            char num[5];
            num[0] = (char)('0' + (pct / 100));
            num[1] = '.';
            num[2] = (char)('0' + ((pct / 10) % 10));
            num[3] = (char)('0' + (pct % 10));
            num[4] = '}';
            if (!rvi_buf_append_bytes(dst, dst_cap, &pos, num, 5u)) {
                dst[0] = '\0';
                return false;
            }
            return true;
        }

        case RVI_VM_IDX1_CHOICE: {
            if (value < 0 || value >= def->opt_count) {
                dst[0] = '\0';
                return false;
            }
            if (!rvi_buf_append_u32_dec(dst, dst_cap, &pos, (uint32_t)(value + 1)) ||
                !rvi_buf_append_char(dst, dst_cap, &pos, '}')) {
                dst[0] = '\0';
                return false;
            }
            return true;
        }

        case RVI_VM_INT: {
            int v = value;
            if (v < def->min_val) v = def->min_val;
            if (v > def->max_val) v = def->max_val;
            if (v < 0) {
                dst[0] = '\0';
                return false;
            }
            if (!rvi_buf_append_u32_dec(dst, dst_cap, &pos, (uint32_t)v) ||
                !rvi_buf_append_char(dst, dst_cap, &pos, '}')) {
                dst[0] = '\0';
                return false;
            }
            return true;
        }

        case RVI_VM_STR_CHOICE: {
            if (!def->opt_vals || value < 0 || value >= def->opt_count) {
                dst[0] = '\0';
                return false;
            }
            if (!rvi_buf_append_char(dst, dst_cap, &pos, '"') ||
                !rvi_buf_append_cstr(dst, dst_cap, &pos, def->opt_vals[value]) ||
                !rvi_buf_append_bytes(dst, dst_cap, &pos, "\"}", 2u)) {
                dst[0] = '\0';
                return false;
            }
            return true;
        }

        default:
            dst[0] = '\0';
            return false;
    }
}

static size_t rvi_vm_find_def_by_key(const char *key, size_t klen) {
    for (size_t i = 0u; i < RVI_VM_ITEM_COUNT; ++i) {
        const rvi_vm_item_def *def = &RVI_VM_ITEMS[i];
        if (!def->key || def->vtype == RVI_VM_NONE || def->vtype == RVI_VM_ACTION ||
            def->vtype == RVI_VM_OPEN_KB_PAGE || def->vtype == RVI_VM_OPEN_GP_PAGE) {
            continue;
        }
        if (strlen(def->key) == klen && memcmp(def->key, key, klen) == 0) {
            return i;
        }
    }
    return RVI_VM_ITEM_COUNT;
}

static void rvi_vm_set_item_guarded(
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    size_t def_idx,
    int vm_val
) {
    if (!ops || !ops->menuItemSet || !st || st->page_id <= 0 || def_idx >= RVI_VM_ITEM_COUNT) {
        return;
    }
    int item_id = st->item_ids[def_idx];
    if (item_id < 0) {
        return;
    }
    if (st->has_val[def_idx] && st->cur_vals[def_idx] == vm_val) {
        return;
    }
    InterlockedIncrement(&st->syncing);
    (void)ops->menuItemSet(st->page_id, item_id, vm_val);
    InterlockedDecrement(&st->syncing);
    st->cur_vals[def_idx] = vm_val;
    st->has_val[def_idx] = true;
}

static void rvi_vm_set_kb_choice_guarded(
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    size_t bi,
    int vm_val
) {
    if (!ops || !ops->menuItemSet || !st || st->kb_page_id <= 0 || bi >= RVI_VM_KB_COUNT) {
        return;
    }
    int item_id = st->kb_val_ids[bi];
    if (item_id < 0) {
        return;
    }
    if (vm_val < 0 || vm_val > RVI_VM_KB_OPT_MAX) {
        return;
    }
    if (st->kb_has_val[bi] && st->kb_cur_vals[bi] == vm_val) {
        return;
    }
    InterlockedIncrement(&st->syncing);
    (void)ops->menuItemSet(st->kb_page_id, item_id, vm_val);
    InterlockedDecrement(&st->syncing);
    st->kb_cur_vals[bi] = vm_val;
    st->kb_has_val[bi] = true;
}

static void rvi_vm_set_gp_choice_guarded(
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    size_t bi,
    int vm_val
) {
    if (!ops || !ops->menuItemSet || !st || st->gp_page_id <= 0 || bi >= RVI_VM_GP_COUNT) {
        return;
    }
    int item_id = st->gp_val_ids[bi];
    if (item_id < 0) {
        return;
    }
    if (vm_val < 0 || vm_val > RVI_VM_GP_OPT_MAX) {
        return;
    }
    if (st->gp_has_val[bi] && st->gp_cur_vals[bi] == vm_val) {
        return;
    }
    InterlockedIncrement(&st->syncing);
    (void)ops->menuItemSet(st->gp_page_id, item_id, vm_val);
    InterlockedDecrement(&st->syncing);
    st->gp_cur_vals[bi] = vm_val;
    st->gp_has_val[bi] = true;
}

/*
 * Parse rewindvi:menu_sync JSON object and push validated updates via menuItemSet
 * (and update subpage live bind label buffers for "kb_<action>" / "gp_<action>" keys).
 * Never fires loopback rewindvi:menu_action events (menuItemSet is silent and guarded by st->syncing).
 * Unknown keys (including ui_mode) are safely skipped.
 */
static bool rvi_vm_apply_sync_json(
    const char *json,
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    int *out_updated
) {
    if (out_updated) *out_updated = 0;
    if (!json || !st || st->page_id <= 0) {
        return false;
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len == 0u || len > RVI_MAX_JSON_INPUT) {
        return false;
    }
    rvi_jcursor c = { json, len, 0u };
    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') {
        return false;
    }
    c.pos++;
    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') {
        c.pos++;
        rvi_j_skip_ws(&c);
        return c.pos == c.len;
    }

    int updated = 0;
    for (;;) {
        char key[40];
        size_t klen = 0u;
        rvi_j_skip_ws(&c);
        size_t kstart = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key, sizeof(key), &klen, true);
        if (kst == RVI_ERR_TOO_LARGE) {
            c.pos = kstart;
            if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
            key[0] = '\0';
            klen = 0u;
        } else if (kst != RVI_OK) {
            return false;
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        c.pos++;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;

        /* Subpage live bind labels: "kb_<action>" and "gp_<action>". */
        bool handled_bind_label = false;
        if (klen > 3u && memcmp(key, "kb_", 3u) == 0) {
            size_t bi = rvi_vm_find_bind_by_action(RVI_VM_KB_BINDS, RVI_VM_KB_COUNT, key + 3u, klen - 3u);
            if (bi < RVI_VM_KB_COUNT) {
                handled_bind_label = true;
                if (c.s[c.pos] == '"') {
                    char sval[RVI_VM_BIND_VAL_CAP];
                    size_t slen = 0u;
                    size_t vstart = c.pos;
                    rvi_status vst = rvi_j_decode_string(&c, sval, sizeof(sval), &slen, true);
                    if (vst == RVI_ERR_TOO_LARGE) {
                        c.pos = vstart;
                        if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
                    } else if (vst != RVI_OK) {
                        return false;
                    } else {
                        int cidx = rvi_vm_kb_str_to_idx(sval, slen);
                        rvi_vm_format_bind_label(st->kb_labels[bi], RVI_VM_KB_BINDS[bi].label, sval, slen);
                        rvi_vm_set_kb_choice_guarded(ops, st, bi, cidx);
                        updated++;
                    }
                } else {
                    if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                }
            }
        } else if (klen > 3u && memcmp(key, "gp_", 3u) == 0) {
            size_t bi = rvi_vm_find_bind_by_action(RVI_VM_GP_BINDS, RVI_VM_GP_COUNT, key + 3u, klen - 3u);
            if (bi < RVI_VM_GP_COUNT) {
                handled_bind_label = true;
                if (c.s[c.pos] == '"') {
                    char sval[RVI_VM_BIND_VAL_CAP];
                    size_t slen = 0u;
                    size_t vstart = c.pos;
                    rvi_status vst = rvi_j_decode_string(&c, sval, sizeof(sval), &slen, true);
                    if (vst == RVI_ERR_TOO_LARGE) {
                        c.pos = vstart;
                        if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
                    } else if (vst != RVI_OK) {
                        return false;
                    } else {
                        int cidx = rvi_vm_gp_str_to_idx(sval, slen);
                        rvi_vm_format_bind_label(st->gp_labels[bi], RVI_VM_GP_BINDS[bi].label, sval, slen);
                        rvi_vm_set_gp_choice_guarded(ops, st, bi, cidx);
                        updated++;
                    }
                } else {
                    if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                }
            }
        }

        if (!handled_bind_label) {
            size_t def_idx = (klen > 0u) ? rvi_vm_find_def_by_key(key, klen) : RVI_VM_ITEM_COUNT;
            if (def_idx >= RVI_VM_ITEM_COUNT) {
                if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
            } else {
                const rvi_vm_item_def *def = &RVI_VM_ITEMS[def_idx];
                bool ok_val = false;
                int vm_val = def->def_val;
                switch (def->vtype) {
                    case RVI_VM_BOOL:
                    case RVI_VM_BOOL_CHOICE:
                        if (rvi_j_match_lit(&c, "true", 4u)) {
                            vm_val = 1;
                            ok_val = true;
                        } else if (rvi_j_match_lit(&c, "false", 5u)) {
                            vm_val = 0;
                            ok_val = true;
                        } else {
                            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                        }
                        break;

                    case RVI_VM_SPEED_PCT:
                        if (c.s[c.pos] == '-' || (c.s[c.pos] >= '0' && c.s[c.pos] <= '9')) {
                            double d = 0.0;
                            if (!rvi_j_parse_double(&c, &d)) return false;
                            int pct;
                            if (d <= (double)def->min_val / 100.0) {
                                pct = def->min_val;
                            } else if (d >= (double)def->max_val / 100.0) {
                                pct = def->max_val;
                            } else {
                                pct = (int)(d * 100.0 + 0.5);
                                if (pct < def->min_val) pct = def->min_val;
                                if (pct > def->max_val) pct = def->max_val;
                            }
                            vm_val = pct;
                            ok_val = true;
                        } else {
                            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                        }
                        break;

                    case RVI_VM_IDX1_CHOICE:
                        if (c.s[c.pos] == '-' || (c.s[c.pos] >= '0' && c.s[c.pos] <= '9')) {
                            double d = 0.0;
                            if (!rvi_j_parse_double(&c, &d)) return false;
                            if (d >= 1.0 && d <= (double)def->opt_count) {
                                int idx1 = (int)d;
                                if (idx1 >= 1 && idx1 <= def->opt_count) {
                                    vm_val = idx1 - 1;
                                    ok_val = true;
                                }
                            }
                        } else {
                            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                        }
                        break;

                    case RVI_VM_INT:
                        if (c.s[c.pos] == '-' || (c.s[c.pos] >= '0' && c.s[c.pos] <= '9')) {
                            double d = 0.0;
                            if (!rvi_j_parse_double(&c, &d)) return false;
                            int iv;
                            if (d <= (double)def->min_val) {
                                iv = def->min_val;
                            } else if (d >= (double)def->max_val) {
                                iv = def->max_val;
                            } else {
                                iv = (int)d;
                            }
                            vm_val = iv;
                            ok_val = true;
                        } else {
                            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                        }
                        break;

                    case RVI_VM_STR_CHOICE:
                        if (c.s[c.pos] == '"') {
                            char sval[32];
                            size_t slen = 0u;
                            size_t vstart = c.pos;
                            rvi_status vst = rvi_j_decode_string(&c, sval, sizeof(sval), &slen, true);
                            if (vst == RVI_ERR_TOO_LARGE) {
                                c.pos = vstart;
                                if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
                            } else if (vst != RVI_OK) {
                                return false;
                            } else if (def->opt_vals) {
                                for (int oi = 0; oi < def->opt_count; ++oi) {
                                    if (strlen(def->opt_vals[oi]) == slen &&
                                        memcmp(def->opt_vals[oi], sval, slen) == 0) {
                                        vm_val = oi;
                                        ok_val = true;
                                        break;
                                    }
                                }
                            }
                        } else {
                            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                        }
                        break;

                    default:
                        if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
                        break;
                }
                if (ok_val) {
                    rvi_vm_set_item_guarded(ops, st, def_idx, vm_val);
                    updated++;
                }
            }
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        c.pos++;
    }

    rvi_j_skip_ws(&c);
    if (c.pos != c.len) {
        return false;
    }
    if (out_updated) *out_updated = updated;
    return true;
}

static bool rvi_vm_emit_bind_action(
    const rvi_vm_ops *ops,
    const char *action_id,
    const char *target,
    char *evt_buf,
    size_t evt_cap
) {
    if (!ops || !ops->eventEmit || !action_id || !target || !evt_buf || evt_cap == 0u) {
        return false;
    }
    size_t pos = 0u;
    evt_buf[0] = '\0';
    if (!rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "{\"kind\":\"action\",\"id\":\"") ||
        !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, action_id) ||
        !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "\",\"target\":\"") ||
        !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, target) ||
        !rvi_buf_append_bytes(evt_buf, evt_cap, &pos, "\"}", 2u)) {
        return false;
    }
    return ops->eventEmit("rewindvi:menu_action", evt_buf) != FALSE;
}

static bool rvi_vm_handle_callback_at(
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    int page,
    int value,
    void *ctx,
    uint64_t now_ms,
    char *evt_buf,
    size_t evt_cap
) {
    if (!ops || !st || st->page_id <= 0) {
        return false;
    }
    if (InterlockedCompareExchange(&st->syncing, 0, 0) != 0) {
        return false;
    }
    uintptr_t tag = (uintptr_t)ctx;

    /* Keyboard Binds subpage callbacks. */
    if (st->kb_page_id > 0 && page == st->kb_page_id) {
        if (tag == RVI_VM_TAG_KB_BACK) {
            return rvi_vm_open_page(ops, st);
        }
        if (tag >= RVI_VM_TAG_KB_FIRST && tag < RVI_VM_TAG_KB_FIRST + RVI_VM_KB_COUNT) {
            size_t bi = (size_t)(tag - RVI_VM_TAG_KB_FIRST);
            rvi_vm_format_bind_label(st->kb_labels[bi], RVI_VM_KB_BINDS[bi].label, "Press key...", 12u);
            rvi_vm_set_kb_choice_guarded(ops, st, bi, RVI_VM_KB_IDX_CAPTURING);
            return rvi_vm_emit_bind_action(ops, "capture_kb", RVI_VM_KB_BINDS[bi].action, evt_buf, evt_cap);
        }
        if (tag >= RVI_VM_TAG_KB_VAL0 && tag < RVI_VM_TAG_KB_VAL0 + RVI_VM_KB_COUNT) {
            size_t bi = (size_t)(tag - RVI_VM_TAG_KB_VAL0);
            if (!ops->eventEmit || value < 0 || value >= (int)RVI_VM_KB_KEY_COUNT) {
                return false;
            }
            size_t pos = 0u;
            evt_buf[0] = '\0';
            if (!rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "{\"kind\":\"set\",\"key\":\"") ||
                !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, RVI_VM_KB_BINDS[bi].cfg_key) ||
                !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "\",\"value\":") ||
                !rvi_buf_append_u32_dec(evt_buf, evt_cap, &pos, (uint32_t)value) ||
                !rvi_buf_append_char(evt_buf, evt_cap, &pos, '}')) {
                return false;
            }
            st->kb_cur_vals[bi] = value;
            st->kb_has_val[bi] = true;
            return ops->eventEmit("rewindvi:menu_action", evt_buf) != FALSE;
        }
        if (tag == RVI_VM_TAG_KB_TARGET) {
            int clamped = value;
            if (clamped < 0) clamped = 0;
            if (clamped >= (int)RVI_VM_KB_COUNT) clamped = (int)(RVI_VM_KB_COUNT - 1u);
            st->kb_clear_target_idx = clamped;
            return true;
        }
        if (tag == RVI_VM_TAG_KB_CLEAR) {
            int ti = st->kb_clear_target_idx;
            if (ti < 0 || ti >= (int)RVI_VM_KB_COUNT) ti = 0;
            return rvi_vm_emit_bind_action(ops, "clear_kb", RVI_VM_KB_BINDS[ti].action, evt_buf, evt_cap);
        }
        return false;
    }

    /* Gamepad Binds subpage callbacks. */
    if (st->gp_page_id > 0 && page == st->gp_page_id) {
        if (tag == RVI_VM_TAG_GP_BACK) {
            return rvi_vm_open_page(ops, st);
        }
        if (tag >= RVI_VM_TAG_GP_FIRST && tag < RVI_VM_TAG_GP_FIRST + RVI_VM_GP_COUNT) {
            size_t bi = (size_t)(tag - RVI_VM_TAG_GP_FIRST);
            rvi_vm_format_bind_label(st->gp_labels[bi], RVI_VM_GP_BINDS[bi].label, "Press buttons...", 16u);
            rvi_vm_set_gp_choice_guarded(ops, st, bi, RVI_VM_GP_IDX_CAPTURING);
            return rvi_vm_emit_bind_action(ops, "capture_pad", RVI_VM_GP_BINDS[bi].action, evt_buf, evt_cap);
        }
        if (tag >= RVI_VM_TAG_GP_VAL0 && tag < RVI_VM_TAG_GP_VAL0 + RVI_VM_GP_COUNT) {
            size_t bi = (size_t)(tag - RVI_VM_TAG_GP_VAL0);
            if (!ops->eventEmit || value < 0 || value >= (int)RVI_VM_GP_PRESET_COUNT) {
                return false;
            }
            size_t pos = 0u;
            evt_buf[0] = '\0';
            if (!rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "{\"kind\":\"set_pad\",\"target\":\"") ||
                !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, RVI_VM_GP_BINDS[bi].action) ||
                !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "\",\"value\":\"") ||
                !rvi_buf_append_cstr(evt_buf, evt_cap, &pos, RVI_VM_GP_PRESETS[value]) ||
                !rvi_buf_append_bytes(evt_buf, evt_cap, &pos, "\"}", 2u)) {
                return false;
            }
            st->gp_cur_vals[bi] = value;
            st->gp_has_val[bi] = true;
            return ops->eventEmit("rewindvi:menu_action", evt_buf) != FALSE;
        }
        if (tag == RVI_VM_TAG_GP_TARGET) {
            int clamped = value;
            if (clamped < 0) clamped = 0;
            if (clamped >= (int)RVI_VM_GP_COUNT) clamped = (int)(RVI_VM_GP_COUNT - 1u);
            st->gp_clear_target_idx = clamped;
            return true;
        }
        if (tag == RVI_VM_TAG_GP_CLEAR) {
            int ti = st->gp_clear_target_idx;
            if (ti < 0 || ti >= (int)RVI_VM_GP_COUNT) ti = 0;
            return rvi_vm_emit_bind_action(ops, "clear_pad", RVI_VM_GP_BINDS[ti].action, evt_buf, evt_cap);
        }
        return false;
    }

    /* Main RewindVI page callbacks. */
    if (page != st->page_id) {
        return false;
    }
    if (tag == 0u || tag > RVI_VM_ITEM_COUNT) {
        return false;
    }
    size_t def_idx = (size_t)(tag - 1u);
    const rvi_vm_item_def *def = &RVI_VM_ITEMS[def_idx];
    if (def->vtype == RVI_VM_OPEN_KB_PAGE) {
        return rvi_vm_open_kb_page(ops, st);
    }
    if (def->vtype == RVI_VM_OPEN_GP_PAGE) {
        return rvi_vm_open_gp_page(ops, st);
    }
    if (!ops->eventEmit) {
        return false;
    }
    if (def->vtype == RVI_VM_ACTION && def->key && strcmp(def->key, "reset") == 0) {
        size_t pos = 0u;
        evt_buf[0] = '\0';
        bool armed = (st->reset_armed_ms != 0u && now_ms >= st->reset_armed_ms &&
                      (now_ms - st->reset_armed_ms) <= RVI_RESET_CONFIRM_MS);
        if (!armed) {
            st->reset_armed_ms = now_ms ? now_ms : 1u;
            if (!rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "{\"kind\":\"action\",\"id\":\"reset_arm\"}")) {
                return false;
            }
            return ops->eventEmit("rewindvi:menu_action", evt_buf) != FALSE;
        }
        st->reset_armed_ms = 0u;
        if (!rvi_buf_append_cstr(evt_buf, evt_cap, &pos, "{\"kind\":\"action\",\"id\":\"reset\"}")) {
            return false;
        }
        return ops->eventEmit("rewindvi:menu_action", evt_buf) != FALSE;
    }
    if (!rvi_format_menu_action(def_idx, value, evt_buf, evt_cap)) {
        return false;
    }
    if (def->vtype != RVI_VM_ACTION) {
        st->cur_vals[def_idx] = value;
        st->has_val[def_idx] = true;
    }
    return ops->eventEmit("rewindvi:menu_action", evt_buf) != FALSE;
}

static bool rvi_vm_handle_callback(
    const rvi_vm_ops *ops,
    rvi_vm_state *st,
    int page,
    int value,
    void *ctx,
    char *evt_buf,
    size_t evt_cap
) {
    return rvi_vm_handle_callback_at(ops, st, page, value, ctx, (uint64_t)GetTickCount64(), evt_buf, evt_cap);
}

/* =========================================================================
 * RWVI_TELEM_V1 — 256-byte fixed LE seqlocked telemetry contract (#8)
 * Matches tools/stability_analyzer/telemetry.py byte-for-byte.
 * ========================================================================= */

#define RWVI_TELEM_MAGIC          0x49565752314D4C54ULL /* "TLM1RWVI" LE */
#define RWVI_TELEM_SCHEMA_VERSION 1u
#define RWVI_TELEM_STRUCT_SIZE    256u

#define RWVI_TF_LUAU_ATTACHED     (1u << 0)
#define RWVI_TF_BRIDGE_FRAME_LOCK (1u << 1)
#define RWVI_TF_WORLD_SCAN_OK     (1u << 2)
#define RWVI_TF_DEV_HUD_VISIBLE   (1u << 3)
#define RWVI_TF_UI_VICEMENU       (1u << 4)
#define RWVI_TF_PRESERVE_VEL      (1u << 5)
#define RWVI_TF_PROBE_RUNNING     (1u << 6)
#define RWVI_TF_ERROR_STATE       (1u << 7)
#define RWVI_TF_BRIDGE_MASK       (RWVI_TF_BRIDGE_FRAME_LOCK | RWVI_TF_WORLD_SCAN_OK | RWVI_TF_UI_VICEMENU)

typedef struct rwvi_telem_v1 {
    uint64_t magic;              /* 0x00 */
    uint32_t schema_version;     /* 0x08 */
    uint32_t struct_size;        /* 0x0C */
    uint32_t seq_gen;            /* 0x10 odd=writing, even=stable */
    uint32_t flags;              /* 0x14 */
    uint64_t session_start_ms;   /* 0x18 */
    uint64_t last_update_ms;     /* 0x20 */
    uint64_t session_uptime_ms;  /* 0x28 */
    uint64_t tick_count;         /* 0x30 */
    uint32_t game_build_id;      /* 0x38 */
    uint32_t fsm_state;          /* 0x3C */
    uint32_t mode_flags;         /* 0x40 */
    float    tick_hz;            /* 0x44 */
    uint32_t frame_us_min;       /* 0x48 */
    uint32_t frame_us_mean;      /* 0x4C */
    uint32_t frame_us_p95;       /* 0x50 */
    uint32_t frame_us_p99;       /* 0x54 */
    uint32_t frame_us_max;       /* 0x58 */
    uint32_t slowmo_speed_x1000; /* 0x5C */
    uint32_t luau_heap_kb;       /* 0x60 */
    uint32_t buffer_bytes;       /* 0x64 */
    uint32_t self_snapshots;     /* 0x68 */
    uint32_t world_snapshots;    /* 0x6C */
    uint32_t sparse_snapshots;   /* 0x70 */
    uint32_t active_entities;    /* 0x74 */
    uint32_t segment_id;         /* 0x78 */
    uint32_t pcall_error_count;  /* 0x7C */
    uint32_t native_fail_count;  /* 0x80 */
    uint32_t over5ms_count;      /* 0x84 */
    uint32_t asi_bridge_rss_kb;  /* 0x88 */
    uint32_t rewind_speed_x1000; /* 0x8C */
    float    focus_meter;        /* 0x90 */
    float    max_drift_m;        /* 0x94 */
    char     last_error[96];     /* 0x98 */
    uint32_t reserved0;          /* 0xF8 */
    uint32_t crc32;              /* 0xFC */
} rwvi_telem_v1;

_Static_assert(sizeof(rwvi_telem_v1) == 256u, "rwvi_telem_v1 must be 256 bytes");
_Static_assert(offsetof(rwvi_telem_v1, magic) == 0x00u, "offset magic");
_Static_assert(offsetof(rwvi_telem_v1, schema_version) == 0x08u, "offset schema_version");
_Static_assert(offsetof(rwvi_telem_v1, struct_size) == 0x0Cu, "offset struct_size");
_Static_assert(offsetof(rwvi_telem_v1, seq_gen) == 0x10u, "offset seq_gen");
_Static_assert(offsetof(rwvi_telem_v1, flags) == 0x14u, "offset flags");
_Static_assert(offsetof(rwvi_telem_v1, session_start_ms) == 0x18u, "offset session_start_ms");
_Static_assert(offsetof(rwvi_telem_v1, last_update_ms) == 0x20u, "offset last_update_ms");
_Static_assert(offsetof(rwvi_telem_v1, session_uptime_ms) == 0x28u, "offset session_uptime_ms");
_Static_assert(offsetof(rwvi_telem_v1, tick_count) == 0x30u, "offset tick_count");
_Static_assert(offsetof(rwvi_telem_v1, game_build_id) == 0x38u, "offset game_build_id");
_Static_assert(offsetof(rwvi_telem_v1, fsm_state) == 0x3Cu, "offset fsm_state");
_Static_assert(offsetof(rwvi_telem_v1, mode_flags) == 0x40u, "offset mode_flags");
_Static_assert(offsetof(rwvi_telem_v1, tick_hz) == 0x44u, "offset tick_hz");
_Static_assert(offsetof(rwvi_telem_v1, frame_us_min) == 0x48u, "offset frame_us_min");
_Static_assert(offsetof(rwvi_telem_v1, frame_us_mean) == 0x4Cu, "offset frame_us_mean");
_Static_assert(offsetof(rwvi_telem_v1, frame_us_p95) == 0x50u, "offset frame_us_p95");
_Static_assert(offsetof(rwvi_telem_v1, frame_us_p99) == 0x54u, "offset frame_us_p99");
_Static_assert(offsetof(rwvi_telem_v1, frame_us_max) == 0x58u, "offset frame_us_max");
_Static_assert(offsetof(rwvi_telem_v1, slowmo_speed_x1000) == 0x5Cu, "offset slowmo_speed_x1000");
_Static_assert(offsetof(rwvi_telem_v1, luau_heap_kb) == 0x60u, "offset luau_heap_kb");
_Static_assert(offsetof(rwvi_telem_v1, buffer_bytes) == 0x64u, "offset buffer_bytes");
_Static_assert(offsetof(rwvi_telem_v1, self_snapshots) == 0x68u, "offset self_snapshots");
_Static_assert(offsetof(rwvi_telem_v1, world_snapshots) == 0x6Cu, "offset world_snapshots");
_Static_assert(offsetof(rwvi_telem_v1, sparse_snapshots) == 0x70u, "offset sparse_snapshots");
_Static_assert(offsetof(rwvi_telem_v1, active_entities) == 0x74u, "offset active_entities");
_Static_assert(offsetof(rwvi_telem_v1, segment_id) == 0x78u, "offset segment_id");
_Static_assert(offsetof(rwvi_telem_v1, pcall_error_count) == 0x7Cu, "offset pcall_error_count");
_Static_assert(offsetof(rwvi_telem_v1, native_fail_count) == 0x80u, "offset native_fail_count");
_Static_assert(offsetof(rwvi_telem_v1, over5ms_count) == 0x84u, "offset over5ms_count");
_Static_assert(offsetof(rwvi_telem_v1, asi_bridge_rss_kb) == 0x88u, "offset asi_bridge_rss_kb");
_Static_assert(offsetof(rwvi_telem_v1, rewind_speed_x1000) == 0x8Cu, "offset rewind_speed_x1000");
_Static_assert(offsetof(rwvi_telem_v1, focus_meter) == 0x90u, "offset focus_meter");
_Static_assert(offsetof(rwvi_telem_v1, max_drift_m) == 0x94u, "offset max_drift_m");
_Static_assert(offsetof(rwvi_telem_v1, last_error) == 0x98u, "offset last_error");
_Static_assert(offsetof(rwvi_telem_v1, reserved0) == 0xF8u, "offset reserved0");
_Static_assert(offsetof(rwvi_telem_v1, crc32) == 0xFCu, "offset crc32");

static uint32_t rvi_crc32_feed(uint32_t crc, const uint8_t *data, size_t len) {
    for (size_t i = 0u; i < len; ++i) {
        crc ^= (uint32_t)data[i];
        for (int b = 0; b < 8; ++b) {
            uint32_t mask = (uint32_t)-(int32_t)(crc & 1u);
            crc = (crc >> 1u) ^ (0xEDB88320u & mask);
        }
    }
    return crc;
}

static uint32_t rvi_telem_compute_crc32(const rwvi_telem_v1 *t) {
    const uint8_t *raw = (const uint8_t *)t;
    uint32_t crc = 0xFFFFFFFFu;
    crc = rvi_crc32_feed(crc, raw + 0x00u, 0x10u);
    crc = rvi_crc32_feed(crc, raw + 0x14u, 0xFCu - 0x14u);
    return ~crc;
}

/* Copy UTF-8 string cleanly without splitting a multi-byte sequence, always NUL-terminated. */
static void rvi_utf8_trunc_copy(char *dst, size_t dst_cap, const char *src, size_t src_len) {
    if (!dst || dst_cap == 0u) {
        return;
    }
    if (!src || src_len == 0u) {
        dst[0] = '\0';
        return;
    }
    size_t max_copy = dst_cap - 1u;
    size_t pos = 0u;
    while (pos < src_len) {
        unsigned char c = (unsigned char)src[pos];
        if (c == 0u) {
            break;
        }
        size_t seq_len = 1u;
        if (c <= 0x7Fu) {
            seq_len = 1u;
        } else if (c >= 0xC2u && c <= 0xDFu) {
            seq_len = 2u;
        } else if (c >= 0xE0u && c <= 0xEFu) {
            seq_len = 3u;
        } else if (c >= 0xF0u && c <= 0xF4u) {
            seq_len = 4u;
        } else {
            break;
        }
        if (pos + seq_len > src_len || pos + seq_len > max_copy) {
            break;
        }
        if (!rvi_is_valid_utf8((const unsigned char *)(src + pos), seq_len)) {
            break;
        }
        memcpy(dst + pos, src + pos, seq_len);
        pos += seq_len;
    }
    dst[pos] = '\0';
}

static uint32_t rvi_clamp_u32_d(double d, uint32_t hi) {
    if (!(d == d) || d <= 0.0) return 0u;
    if (d >= (double)hi) return hi;
    return (uint32_t)d;
}

static uint64_t rvi_clamp_u64_d(double d) {
    if (!(d == d) || d <= 0.0) return 0u;
    if (d >= 1.844674407370955e19) return 0xFFFFFFFFFFFFFFFFULL;
    return (uint64_t)d;
}

static float rvi_clamp_f32_d(double d, float lo, float hi) {
    if (!(d == d)) return 0.0f;
    if (d < (double)lo) return lo;
    if (d > (double)hi) return hi;
    return (float)d;
}

static void rvi_telem_init(rwvi_telem_v1 *t, uint64_t now_ms, uint32_t bridge_flags, uint32_t rss_kb) {
    if (!t) {
        return;
    }
    InterlockedIncrement((volatile LONG *)&t->seq_gen);
    memset(t->last_error, 0, sizeof(t->last_error));
    t->magic = RWVI_TELEM_MAGIC;
    t->schema_version = RWVI_TELEM_SCHEMA_VERSION;
    t->struct_size = RWVI_TELEM_STRUCT_SIZE;
    t->flags = (bridge_flags & RWVI_TF_BRIDGE_MASK);
    t->session_start_ms = now_ms;
    t->last_update_ms = now_ms;
    t->session_uptime_ms = 0u;
    t->tick_count = 0u;
    t->game_build_id = 0u;
    t->fsm_state = 0u;
    t->mode_flags = 0u;
    t->tick_hz = 0.0f;
    t->frame_us_min = 0u;
    t->frame_us_mean = 0u;
    t->frame_us_p95 = 0u;
    t->frame_us_p99 = 0u;
    t->frame_us_max = 0u;
    t->slowmo_speed_x1000 = 0u;
    t->luau_heap_kb = 0u;
    t->buffer_bytes = 0u;
    t->self_snapshots = 0u;
    t->world_snapshots = 0u;
    t->sparse_snapshots = 0u;
    t->active_entities = 0u;
    t->segment_id = 0u;
    t->pcall_error_count = 0u;
    t->native_fail_count = 0u;
    t->over5ms_count = 0u;
    t->asi_bridge_rss_kb = rss_kb;
    t->rewind_speed_x1000 = 0u;
    t->focus_meter = 0.0f;
    t->max_drift_m = 0.0f;
    t->reserved0 = 0u;
    t->crc32 = rvi_telem_compute_crc32(t);
    InterlockedIncrement((volatile LONG *)&t->seq_gen);
}

typedef struct rvi_telem_packet {
    uint64_t uptime_ms, tick_count;
    uint32_t build_id, fsm, mode_flags, flags;
    float    tick_hz;
    uint32_t us_min, us_mean, us_p95, us_p99, us_max;
    uint32_t slowmo_x1000, rewind_x1000;
    uint32_t luau_kb, buf_bytes, self_n, world_n, sparse_n, entities, seg;
    uint32_t pcall_errs, native_fails, over5ms;
    float    focus, drift_m;
    char     last_err[96];
    uint32_t has_mask;
} rvi_telem_packet;

static bool rvi_json_parse_telemetry(const char *json, rvi_telem_packet *out) {
    if (!json || !out) {
        return false;
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len == 0u || len > RVI_MAX_JSON_INPUT) {
        return false;
    }
    memset(out, 0, sizeof(*out));
    rvi_jcursor c = { json, len, 0u };
    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') return false;
    c.pos++;
    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') {
        c.pos++;
        rvi_j_skip_ws(&c);
        return c.pos == c.len;
    }

    for (;;) {
        char key[24];
        size_t klen = 0u;
        rvi_j_skip_ws(&c);
        size_t kstart = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key, sizeof(key), &klen, true);
        if (kst == RVI_ERR_TOO_LARGE) {
            c.pos = kstart;
            if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
            key[0] = '\0';
            klen = 0u;
        } else if (kst != RVI_OK) {
            return false;
        }
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        c.pos++;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;

        if (klen == 8u && memcmp(key, "last_err", 8u) == 0) {
            if (c.s[c.pos] == '"') {
                char tmp[256];
                size_t slen = 0u;
                size_t vstart = c.pos;
                rvi_status vst = rvi_j_decode_string(&c, tmp, sizeof(tmp), &slen, true);
                if (vst == RVI_ERR_TOO_LARGE) {
                    c.pos = vstart;
                    if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
                    tmp[0] = '\0';
                    slen = 0u;
                } else if (vst != RVI_OK) {
                    return false;
                }
                rvi_utf8_trunc_copy(out->last_err, sizeof(out->last_err), tmp, slen);
                out->has_mask |= (1u << 26);
            } else {
                if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
            }
        } else if (klen > 0u && (c.s[c.pos] == '-' || (c.s[c.pos] >= '0' && c.s[c.pos] <= '9'))) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            if (klen == 9u && memcmp(key, "uptime_ms", 9u) == 0) { out->uptime_ms = rvi_clamp_u64_d(d); out->has_mask |= (1u << 0); }
            else if (klen == 10u && memcmp(key, "tick_count", 10u) == 0) { out->tick_count = rvi_clamp_u64_d(d); out->has_mask |= (1u << 1); }
            else if (klen == 8u && memcmp(key, "build_id", 8u) == 0) { out->build_id = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 2); }
            else if (klen == 3u && memcmp(key, "fsm", 3u) == 0) { out->fsm = rvi_clamp_u32_d(d, 5u); out->has_mask |= (1u << 3); }
            else if (klen == 10u && memcmp(key, "mode_flags", 10u) == 0) { out->mode_flags = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 4); }
            else if (klen == 5u && memcmp(key, "flags", 5u) == 0) { out->flags = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 5); }
            else if (klen == 7u && memcmp(key, "tick_hz", 7u) == 0) { out->tick_hz = rvi_clamp_f32_d(d, 0.0f, 1000.0f); out->has_mask |= (1u << 6); }
            else if (klen == 6u && memcmp(key, "us_min", 6u) == 0) { out->us_min = rvi_clamp_u32_d(d, 60000000u); out->has_mask |= (1u << 7); }
            else if (klen == 7u && memcmp(key, "us_mean", 7u) == 0) { out->us_mean = rvi_clamp_u32_d(d, 60000000u); out->has_mask |= (1u << 8); }
            else if (klen == 6u && memcmp(key, "us_p95", 6u) == 0) { out->us_p95 = rvi_clamp_u32_d(d, 60000000u); out->has_mask |= (1u << 9); }
            else if (klen == 6u && memcmp(key, "us_p99", 6u) == 0) { out->us_p99 = rvi_clamp_u32_d(d, 60000000u); out->has_mask |= (1u << 10); }
            else if (klen == 6u && memcmp(key, "us_max", 6u) == 0) { out->us_max = rvi_clamp_u32_d(d, 60000000u); out->has_mask |= (1u << 11); }
            else if (klen == 12u && memcmp(key, "slowmo_x1000", 12u) == 0) { out->slowmo_x1000 = rvi_clamp_u32_d(d, 10000u); out->has_mask |= (1u << 12); }
            else if (klen == 12u && memcmp(key, "rewind_x1000", 12u) == 0) { out->rewind_x1000 = rvi_clamp_u32_d(d, 100000u); out->has_mask |= (1u << 13); }
            else if (klen == 7u && memcmp(key, "luau_kb", 7u) == 0) { out->luau_kb = rvi_clamp_u32_d(d, 1048576u); out->has_mask |= (1u << 14); }
            else if (klen == 9u && memcmp(key, "buf_bytes", 9u) == 0) { out->buf_bytes = rvi_clamp_u32_d(d, 0x10000000u); out->has_mask |= (1u << 15); }
            else if (klen == 6u && memcmp(key, "self_n", 6u) == 0) { out->self_n = rvi_clamp_u32_d(d, 1000000u); out->has_mask |= (1u << 16); }
            else if (klen == 7u && memcmp(key, "world_n", 7u) == 0) { out->world_n = rvi_clamp_u32_d(d, 1000000u); out->has_mask |= (1u << 17); }
            else if (klen == 8u && memcmp(key, "sparse_n", 8u) == 0) { out->sparse_n = rvi_clamp_u32_d(d, 1000000u); out->has_mask |= (1u << 18); }
            else if (klen == 8u && memcmp(key, "entities", 8u) == 0) { out->entities = rvi_clamp_u32_d(d, 100000u); out->has_mask |= (1u << 19); }
            else if (klen == 3u && memcmp(key, "seg", 3u) == 0) { out->seg = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 20); }
            else if (klen == 10u && memcmp(key, "pcall_errs", 10u) == 0) { out->pcall_errs = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 21); }
            else if (klen == 12u && memcmp(key, "native_fails", 12u) == 0) { out->native_fails = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 22); }
            else if (klen == 7u && memcmp(key, "over5ms", 7u) == 0) { out->over5ms = rvi_clamp_u32_d(d, 0xFFFFFFFFu); out->has_mask |= (1u << 23); }
            else if (klen == 5u && memcmp(key, "focus", 5u) == 0) { out->focus = rvi_clamp_f32_d(d, 0.0f, 1000.0f); out->has_mask |= (1u << 24); }
            else if (klen == 7u && memcmp(key, "drift_m", 7u) == 0) { out->drift_m = rvi_clamp_f32_d(d, 0.0f, 1.0e6f); out->has_mask |= (1u << 25); }
        } else {
            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        c.pos++;
    }
    rvi_j_skip_ws(&c);
    return c.pos == c.len;
}

static void rvi_telem_apply_packet(
    rwvi_telem_v1 *t,
    const rvi_telem_packet *p,
    uint64_t now_ms,
    uint32_t bridge_flags,
    uint32_t rss_kb
) {
    if (!t || !p) {
        return;
    }
    InterlockedIncrement((volatile LONG *)&t->seq_gen);
    t->magic = RWVI_TELEM_MAGIC;
    t->schema_version = RWVI_TELEM_SCHEMA_VERSION;
    t->struct_size = RWVI_TELEM_STRUCT_SIZE;
    if (t->session_start_ms == 0u) {
        t->session_start_ms = now_ms;
    }
    t->last_update_ms = now_ms;
    uint32_t luau_flags = (p->has_mask & (1u << 5)) ? p->flags : (t->flags & ~RWVI_TF_BRIDGE_MASK);
    t->flags = (luau_flags & ~RWVI_TF_BRIDGE_MASK) | (bridge_flags & RWVI_TF_BRIDGE_MASK) | RWVI_TF_LUAU_ATTACHED;
    if (p->has_mask & (1u << 0)) t->session_uptime_ms = p->uptime_ms;
    if (p->has_mask & (1u << 1)) t->tick_count = p->tick_count;
    if (p->has_mask & (1u << 2)) t->game_build_id = p->build_id;
    if (p->has_mask & (1u << 3)) t->fsm_state = p->fsm;
    if (p->has_mask & (1u << 4)) t->mode_flags = p->mode_flags;
    if (p->has_mask & (1u << 6)) t->tick_hz = p->tick_hz;
    if (p->has_mask & (1u << 7)) t->frame_us_min = p->us_min;
    if (p->has_mask & (1u << 8)) t->frame_us_mean = p->us_mean;
    if (p->has_mask & (1u << 9)) t->frame_us_p95 = p->us_p95;
    if (p->has_mask & (1u << 10)) t->frame_us_p99 = p->us_p99;
    if (p->has_mask & (1u << 11)) t->frame_us_max = p->us_max;
    if (p->has_mask & (1u << 12)) t->slowmo_speed_x1000 = p->slowmo_x1000;
    if (p->has_mask & (1u << 13)) t->rewind_speed_x1000 = p->rewind_x1000;
    if (p->has_mask & (1u << 14)) t->luau_heap_kb = p->luau_kb;
    if (p->has_mask & (1u << 15)) t->buffer_bytes = p->buf_bytes;
    if (p->has_mask & (1u << 16)) t->self_snapshots = p->self_n;
    if (p->has_mask & (1u << 17)) t->world_snapshots = p->world_n;
    if (p->has_mask & (1u << 18)) t->sparse_snapshots = p->sparse_n;
    if (p->has_mask & (1u << 19)) t->active_entities = p->entities;
    if (p->has_mask & (1u << 20)) t->segment_id = p->seg;
    if (p->has_mask & (1u << 21)) t->pcall_error_count = p->pcall_errs;
    if (p->has_mask & (1u << 22)) t->native_fail_count = p->native_fails;
    if (p->has_mask & (1u << 23)) t->over5ms_count = p->over5ms;
    if (p->has_mask & (1u << 24)) t->focus_meter = p->focus;
    if (p->has_mask & (1u << 25)) t->max_drift_m = p->drift_m;
    if (p->has_mask & (1u << 26)) {
        memcpy(t->last_error, p->last_err, sizeof(t->last_error));
        t->last_error[sizeof(t->last_error) - 1u] = '\0';
    }
    t->asi_bridge_rss_kb = rss_kb;
    t->reserved0 = 0u;
    t->crc32 = rvi_telem_compute_crc32(t);
    InterlockedIncrement((volatile LONG *)&t->seq_gen);
}

/* =========================================================================
 * Option 1: 4-Pool 60 Hz Zero-Alloc World Freeze Engine (#11)
 * ========================================================================= */

#define RVI_WF_CAP_PED          1024
#define RVI_WF_CAP_VEH          1024
#define RVI_WF_CAP_OBJ          2048
#define RVI_WF_CAP_PKP          256
#define RVI_WF_TOTAL_CAP        (RVI_WF_CAP_PED + RVI_WF_CAP_VEH + RVI_WF_CAP_OBJ + RVI_WF_CAP_PKP)
#define RVI_WF_HASH_CAP         8192u
#define RVI_WF_HASH_EMPTY       0xFFFFu
#define RVI_WF_HASH_TOMB        0xFFFEu
#define RVI_WF_RAW_CAP          2048

#define RVI_WF_TIMEOUT_MS       500ull
#define RVI_WF_SCAN_INTERVAL_MS 100ull
#define RVI_WF_STATS_INTERVAL_MS 500ull
#define RVI_WF_MIN_RADIUS       5.0f
#define RVI_WF_MAX_RADIUS       1000.0f
#define RVI_WF_GRACE_MIN_MS     2500ull
#define RVI_WF_GRACE_MAX_MS     6000ull

#define RVI_WF_KIND_PED         0u
#define RVI_WF_KIND_VEH         1u
#define RVI_WF_KIND_OBJ         2u
#define RVI_WF_KIND_PKP         3u

#define RVI_WF_F_GRAV_OFF       (1u << 0)
#define RVI_WF_F_HB_ON          (1u << 1)
#define RVI_WF_F_MR_ZERO        (1u << 2)
#define RVI_WF_F_EV_BLOCK       (1u << 3)
#define RVI_WF_F_NO_RAGDOLL     (1u << 4)
#define RVI_WF_F_DYN_OFF        (1u << 5)
#define RVI_WF_F_HAS_VEL        (1u << 6)
#define RVI_WF_F_HAS_ANGVEL     (1u << 7)

typedef struct rvi_wf_handle {
    uint64_t a, b;
} rvi_wf_handle;

typedef struct rvi_wf_req {
    bool          active;
    uint32_t      seq;
    float         radius;
    bool          freeze_objects;
    bool          freeze_pickups;
    bool          freeze_weather;
    bool          freeze_density;
    bool          freeze_dynamic;
    bool          restore_vel;
    float         slowmo_scale;
    rvi_wf_handle player_ped;
    rvi_wf_handle player_veh;
} rvi_wf_req;

typedef struct rvi_wf_slot {
    uint64_t a, b;
    uint32_t model_u32;
    uint32_t seen_gen;
    float    vx, vy, vz;
    float    wx, wy, wz;
    uint8_t  kind;
    uint8_t  flags;
    uint8_t  active;
    uint8_t  pad;
} rvi_wf_slot;

typedef struct rvi_wf_ops {
    bool          (*has_pool_api)(void);
    int           (*world_get_all)(int kind, rvi_wf_handle *out, int cap);
    uint64_t      (*now_us)(void);
    void          (*emit_stats)(const char *json);
    void          (*log_line)(const char *msg);
    rvi_wf_handle (*get_player_ped)(void);
    bool          (*entity_exists)(rvi_wf_handle h);
    bool          (*get_model)(rvi_wf_handle h, uint32_t *out_model);
    bool          (*get_coords)(rvi_wf_handle h, float *ox, float *oy, float *oz);
    rvi_wf_handle (*get_veh_using)(rvi_wf_handle ped, bool include_last);
    rvi_wf_handle (*get_veh_entering)(rvi_wf_handle ped);
    rvi_wf_handle (*get_veh_alt)(rvi_wf_handle ped);
    bool          (*is_in_any_veh)(rvi_wf_handle ped);
    bool          (*is_exiting_trans)(rvi_wf_handle ped, rvi_wf_handle veh);
    bool          (*is_entering_trans)(rvi_wf_handle ped, rvi_wf_handle veh);
    bool          (*is_jumping_out)(rvi_wf_handle ped);
    bool          (*get_vel)(rvi_wf_handle h, float *ox, float *oy, float *oz);
    bool          (*get_rotvel)(rvi_wf_handle h, float *ox, float *oy, float *oz);
    void          (*set_freeze)(rvi_wf_handle h, bool freeze);
    void          (*set_vel)(rvi_wf_handle h, float vx, float vy, float vz);
    void          (*set_angvel)(rvi_wf_handle h, float wx, float wy, float wz);
    bool          (*set_entity_gravity)(rvi_wf_handle h, bool on);
    bool          (*set_entity_dynamic)(rvi_wf_handle h, bool on);
    bool          (*set_veh_handbrake)(rvi_wf_handle h, bool on);
    bool          (*set_veh_gravity)(rvi_wf_handle h, bool on);
    void          (*stop_veh_horn)(rvi_wf_handle h);
    bool          (*set_ped_can_ragdoll)(rvi_wf_handle h, bool on);
    bool          (*set_ped_block_events)(rvi_wf_handle h, bool on);
    bool          (*set_ped_move_rate)(rvi_wf_handle h, float rate);
    bool          (*clear_ped_move_rate)(rvi_wf_handle h);
    void          (*apply_density_frame)(void);
    void          (*set_density_toggles)(bool frozen);
    void          (*apply_ai_events_frame)(void);
    void          (*set_walla)(bool frozen);
    void          (*set_weather_frozen)(bool frozen);
    void          (*set_ptfx_disabled)(bool frozen);
    bool          (*save_clock)(int *hh, int *mm, int *ss, int *dd, int *mo, int *yy, int *ms_per_min);
    void          (*apply_clock_pause)(bool pause, int ms_per_min);
    void          (*pin_clock)(int hh, int mm, int ss, int dd, int mo, int yy);
    void          (*restore_ms_per_min)(int saved_ms_per_min);
} rvi_wf_ops;

typedef struct rvi_wf_state {
    bool          active;
    bool          need_scan;
    bool          need_globals;
    bool          applied_density_tog;
    bool          applied_walla;
    bool          applied_weather;
    bool          applied_clock;
    bool          applied_ptfx;
    bool          clock_pinned;
    int           pin_hh, pin_mm, pin_ss, pin_dd, pin_mo, pin_yy;
    int           saved_ms_per_min;
    uint32_t      seq;
    uint32_t      gen;
    uint32_t      last_scan_us;
    uint32_t      counts[4]; /* ped=0, veh=1, obj=2, pkp=3 */
    uint64_t      last_hb_ms;
    uint64_t      last_scan_ms;
    uint64_t      last_stats_ms;
    rvi_wf_handle last_active_veh;
    rvi_wf_handle grace_veh;
    uint64_t      grace_start_ms;
    uint64_t      grace_until_ms;
    rvi_wf_req    req;
    rvi_wf_slot   slots[RVI_WF_TOTAL_CAP];
    uint16_t      hash_tab[RVI_WF_HASH_CAP];
    rvi_wf_handle raw[RVI_WF_RAW_CAP];
} rvi_wf_state;

static bool rvi_wf_valid_h(rvi_wf_handle h) {
    return (h.a != 0u || h.b != 0u);
}

static bool rvi_wf_eq_h(rvi_wf_handle x, rvi_wf_handle y) {
    return (x.a == y.a && x.b == y.b);
}

static uint32_t rvi_wf_hash_h(rvi_wf_handle h) {
    uint64_t x = h.a ^ (h.b * 0x9E3779B97F4A7C15ULL);
    x ^= x >> 30;
    x *= 0xBF58476D1CE4E5B9ULL;
    x ^= x >> 27;
    return (uint32_t)x & (RVI_WF_HASH_CAP - 1u);
}

static void rvi_wf_hash_clear(rvi_wf_state *st) {
    for (size_t i = 0u; i < RVI_WF_HASH_CAP; ++i) {
        st->hash_tab[i] = RVI_WF_HASH_EMPTY;
    }
}

static void rvi_wf_hash_insert(rvi_wf_state *st, uint16_t slot_idx) {
    rvi_wf_handle h = { st->slots[slot_idx].a, st->slots[slot_idx].b };
    uint32_t pos = rvi_wf_hash_h(h);
    for (size_t step = 0u; step < RVI_WF_HASH_CAP; ++step) {
        uint16_t cur = st->hash_tab[pos];
        if (cur == RVI_WF_HASH_EMPTY || cur == RVI_WF_HASH_TOMB) {
            st->hash_tab[pos] = slot_idx;
            return;
        }
        pos = (pos + 1u) & (RVI_WF_HASH_CAP - 1u);
    }
}

static int rvi_wf_hash_find(const rvi_wf_state *st, rvi_wf_handle h) {
    uint32_t pos = rvi_wf_hash_h(h);
    for (size_t step = 0u; step < RVI_WF_HASH_CAP; ++step) {
        uint16_t cur = st->hash_tab[pos];
        if (cur == RVI_WF_HASH_EMPTY) {
            return -1;
        }
        if (cur != RVI_WF_HASH_TOMB && st->slots[cur].active &&
            st->slots[cur].a == h.a && st->slots[cur].b == h.b) {
            return (int)cur;
        }
        pos = (pos + 1u) & (RVI_WF_HASH_CAP - 1u);
    }
    return -1;
}

static void rvi_wf_hash_erase(rvi_wf_state *st, rvi_wf_handle h) {
    uint32_t pos = rvi_wf_hash_h(h);
    for (size_t step = 0u; step < RVI_WF_HASH_CAP; ++step) {
        uint16_t cur = st->hash_tab[pos];
        if (cur == RVI_WF_HASH_EMPTY) {
            return;
        }
        if (cur != RVI_WF_HASH_TOMB && st->slots[cur].a == h.a && st->slots[cur].b == h.b) {
            st->hash_tab[pos] = RVI_WF_HASH_TOMB;
            return;
        }
        pos = (pos + 1u) & (RVI_WF_HASH_CAP - 1u);
    }
}

static void rvi_wf_hash_rebuild(rvi_wf_state *st) {
    rvi_wf_hash_clear(st);
    for (uint16_t i = 0u; i < (uint16_t)RVI_WF_TOTAL_CAP; ++i) {
        if (st->slots[i].active) {
            rvi_wf_hash_insert(st, i);
        }
    }
}

static size_t rvi_wf_kind_base(uint8_t kind) {
    switch (kind) {
        case RVI_WF_KIND_PED: return 0u;
        case RVI_WF_KIND_VEH: return RVI_WF_CAP_PED;
        case RVI_WF_KIND_OBJ: return RVI_WF_CAP_PED + RVI_WF_CAP_VEH;
        case RVI_WF_KIND_PKP: return RVI_WF_CAP_PED + RVI_WF_CAP_VEH + RVI_WF_CAP_OBJ;
        default:              return RVI_WF_TOTAL_CAP;
    }
}

static size_t rvi_wf_kind_cap(uint8_t kind) {
    switch (kind) {
        case RVI_WF_KIND_PED: return RVI_WF_CAP_PED;
        case RVI_WF_KIND_VEH: return RVI_WF_CAP_VEH;
        case RVI_WF_KIND_OBJ: return RVI_WF_CAP_OBJ;
        case RVI_WF_KIND_PKP: return RVI_WF_CAP_PKP;
        default:              return 0u;
    }
}

static void rvi_wf_state_reset(rvi_wf_state *st) {
    if (!st) {
        return;
    }
    st->active = false;
    st->need_scan = false;
    st->need_globals = false;
    st->applied_density_tog = false;
    st->applied_walla = false;
    st->applied_weather = false;
    st->applied_clock = false;
    st->applied_ptfx = false;
    st->clock_pinned = false;
    st->pin_hh = st->pin_mm = st->pin_ss = 0;
    st->pin_dd = 1;
    st->pin_mo = 0;
    st->pin_yy = 2026;
    st->saved_ms_per_min = 0;
    st->seq = 0u;
    st->gen = 0u;
    st->last_scan_us = 0u;
    memset(st->counts, 0, sizeof(st->counts));
    st->last_hb_ms = 0u;
    st->last_scan_ms = 0u;
    st->last_stats_ms = 0u;
    st->last_active_veh.a = st->last_active_veh.b = 0u;
    st->grace_veh.a = st->grace_veh.b = 0u;
    st->grace_start_ms = 0u;
    st->grace_until_ms = 0u;
    memset(&st->req, 0, sizeof(st->req));
    st->req.freeze_objects = true;
    st->req.freeze_pickups = true;
    st->req.freeze_weather = true;
    st->req.freeze_density = true;
    st->req.restore_vel = true;
    st->req.slowmo_scale = 1.0f;
    memset(st->slots, 0, sizeof(st->slots));
    rvi_wf_hash_clear(st);
}

static bool rvi_json_parse_world_freeze(const char *json, rvi_wf_req *out) {
    if (!json || !out) {
        return false;
    }
    size_t len = rvi_strnlen(json, RVI_MAX_JSON_INPUT + 1u);
    if (len == 0u || len > RVI_MAX_JSON_INPUT) {
        return false;
    }
    rvi_wf_req req;
    memset(&req, 0, sizeof(req));
    req.freeze_objects = true;
    req.freeze_pickups = true;
    req.freeze_weather = true;
    req.freeze_density = true;
    req.freeze_dynamic = false;
    req.restore_vel = true;
    req.slowmo_scale = 1.0f;

    bool has_active = false;
    rvi_jcursor c = { json, len, 0u };
    rvi_j_skip_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') return false;
    c.pos++;
    rvi_j_skip_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') return false;

    for (;;) {
        char key[24];
        size_t klen = 0u;
        rvi_j_skip_ws(&c);
        size_t kstart = c.pos;
        rvi_status kst = rvi_j_decode_string(&c, key, sizeof(key), &klen, true);
        if (kst == RVI_ERR_TOO_LARGE) {
            c.pos = kstart;
            if (rvi_j_decode_string(&c, NULL, 0, NULL, false) != RVI_OK) return false;
            key[0] = '\0';
            klen = 0u;
        } else if (kst != RVI_OK) {
            return false;
        }
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        c.pos++;
        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;

        if (klen == 6u && memcmp(key, "active", 6u) == 0) {
            if (has_active) return false;
            if (rvi_j_match_lit(&c, "true", 4u)) req.active = true;
            else if (rvi_j_match_lit(&c, "false", 5u)) req.active = false;
            else return false;
            has_active = true;
        } else if (klen == 3u && memcmp(key, "seq", 3u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d) || d < 0.0 || d > 4294967295.0) return false;
            req.seq = (uint32_t)d;
        } else if (klen == 6u && memcmp(key, "radius", 6u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            float r = (float)d;
            if (!(r == r) || r < 0.0f) return false;
            if (r > 0.0f) {
                if (r < RVI_WF_MIN_RADIUS) r = RVI_WF_MIN_RADIUS;
                if (r > RVI_WF_MAX_RADIUS) r = RVI_WF_MAX_RADIUS;
            }
            req.radius = r;
        } else if (klen == 12u && memcmp(key, "slowmo_scale", 12u) == 0) {
            double d = 0.0;
            if (!rvi_j_parse_double(&c, &d)) return false;
            req.slowmo_scale = rvi_clamp_f32_d(d, 0.05f, 1.0f);
            if (req.slowmo_scale < 0.05f) req.slowmo_scale = 0.05f;
        } else if ((klen == 14u && memcmp(key, "freeze_objects", 14u) == 0) ||
                   (klen == 14u && memcmp(key, "freeze_pickups", 14u) == 0) ||
                   (klen == 14u && memcmp(key, "freeze_weather", 14u) == 0) ||
                   (klen == 14u && memcmp(key, "freeze_density", 14u) == 0) ||
                   (klen == 14u && memcmp(key, "freeze_dynamic", 14u) == 0) ||
                   (klen == 11u && memcmp(key, "restore_vel", 11u) == 0)) {
            bool bv = false;
            if (rvi_j_match_lit(&c, "true", 4u)) bv = true;
            else if (rvi_j_match_lit(&c, "false", 5u)) bv = false;
            else return false;
            if (klen == 11u) req.restore_vel = bv;
            else if (memcmp(key + 7, "objects", 7u) == 0) req.freeze_objects = bv;
            else if (memcmp(key + 7, "pickups", 7u) == 0) req.freeze_pickups = bv;
            else if (memcmp(key + 7, "weather", 7u) == 0) req.freeze_weather = bv;
            else if (memcmp(key + 7, "density", 7u) == 0) req.freeze_density = bv;
            else if (memcmp(key + 7, "dynamic", 7u) == 0) req.freeze_dynamic = bv;
        } else if ((klen == 10u && memcmp(key, "player_ped", 10u) == 0) ||
                   (klen == 10u && memcmp(key, "player_veh", 10u) == 0)) {
            rvi_wf_handle h = { 0u, 0u };
            if (rvi_j_match_lit(&c, "null", 4u)) {
                /* null -> zero handle */
            } else if (c.s[c.pos] == '"') {
                char hex[40];
                size_t hlen = 0u;
                rvi_status vst = rvi_j_decode_string(&c, hex, sizeof(hex), &hlen, true);
                if (vst != RVI_OK) return false;
                if (!rvi_decode_entity_hex(hex, hlen, &h.a, &h.b)) return false;
            } else {
                return false;
            }
            if (memcmp(key + 7, "ped", 3u) == 0) req.player_ped = h;
            else req.player_veh = h;
        } else {
            if (rvi_j_skip_value(&c, 1) != RVI_OK) return false;
        }

        rvi_j_skip_ws(&c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        c.pos++;
    }
    rvi_j_skip_ws(&c);
    if (c.pos != c.len || !has_active) return false;
    *out = req;
    return true;
}

static bool rvi_wf_format_stats(
    const rvi_wf_state *st,
    bool ok,
    bool watchdog,
    const char *err,
    char *dst,
    size_t dst_cap
) {
    size_t pos = 0u;
    if (!dst || dst_cap == 0u) return false;
    dst[0] = '\0';
    return rvi_buf_append_cstr(dst, dst_cap, &pos, "{\"ok\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ok ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"active\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, st->active ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"seq\":") &&
           rvi_buf_append_u32_dec(dst, dst_cap, &pos, st->seq) &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"veh\":") &&
           rvi_buf_append_u32_dec(dst, dst_cap, &pos, st->counts[RVI_WF_KIND_VEH]) &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"ped\":") &&
           rvi_buf_append_u32_dec(dst, dst_cap, &pos, st->counts[RVI_WF_KIND_PED]) &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"obj\":") &&
           rvi_buf_append_u32_dec(dst, dst_cap, &pos, st->counts[RVI_WF_KIND_OBJ]) &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"pkp\":") &&
           rvi_buf_append_u32_dec(dst, dst_cap, &pos, st->counts[RVI_WF_KIND_PKP]) &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"scan_us\":") &&
           rvi_buf_append_u32_dec(dst, dst_cap, &pos, st->last_scan_us) &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"watchdog\":") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, watchdog ? "true" : "false") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, ",\"err\":\"") &&
           rvi_buf_append_cstr(dst, dst_cap, &pos, err ? err : "") &&
           rvi_buf_append_bytes(dst, dst_cap, &pos, "\"}", 2u);
}

static void rvi_wf_emit_stats(const rvi_wf_ops *ops, const rvi_wf_state *st, bool ok, bool watchdog, const char *err) {
    if (!ops || !ops->emit_stats) {
        return;
    }
    char buf[256];
    if (rvi_wf_format_stats(st, ok, watchdog, err, buf, sizeof(buf))) {
        ops->emit_stats(buf);
    }
}

static bool rvi_wf_slot_alive_same_model(const rvi_wf_ops *ops, const rvi_wf_slot *slot) {
    rvi_wf_handle h = { slot->a, slot->b };
    if (!rvi_wf_valid_h(h) || !ops->entity_exists || !ops->entity_exists(h)) {
        return false;
    }
    if (ops->get_model) {
        uint32_t cur_model = 0u;
        if (!ops->get_model(h, &cur_model)) {
            return false;
        }
        if (cur_model != slot->model_u32) {
            return false;
        }
    }
    return true;
}

static void rvi_wf_restore_slot(
    const rvi_wf_ops *ops,
    rvi_wf_state *st,
    uint16_t slot_idx,
    bool restore_vel,
    bool zero_vel
) {
    rvi_wf_slot *slot = &st->slots[slot_idx];
    if (!slot->active) {
        return;
    }
    rvi_wf_handle h = { slot->a, slot->b };
    if (rvi_wf_slot_alive_same_model(ops, slot)) {
        if (ops->set_freeze) {
            ops->set_freeze(h, false);
        }
        if ((slot->flags & RVI_WF_F_DYN_OFF) && ops->set_entity_dynamic) {
            (void)ops->set_entity_dynamic(h, true);
        }
        if (slot->kind == RVI_WF_KIND_VEH) {
            if ((slot->flags & RVI_WF_F_GRAV_OFF) && ops->set_veh_gravity) {
                (void)ops->set_veh_gravity(h, true);
            }
            if ((slot->flags & RVI_WF_F_HB_ON) && ops->set_veh_handbrake) {
                (void)ops->set_veh_handbrake(h, false);
            }
        } else if (slot->kind == RVI_WF_KIND_PED) {
            if ((slot->flags & RVI_WF_F_NO_RAGDOLL) && ops->set_ped_can_ragdoll) {
                (void)ops->set_ped_can_ragdoll(h, true);
            }
            if ((slot->flags & RVI_WF_F_EV_BLOCK) && ops->set_ped_block_events) {
                (void)ops->set_ped_block_events(h, false);
            }
            if (slot->flags & RVI_WF_F_MR_ZERO) {
                if (ops->clear_ped_move_rate && ops->clear_ped_move_rate(h)) {
                    /* cleared */
                } else if (ops->set_ped_move_rate) {
                    (void)ops->set_ped_move_rate(h, 1.0f);
                }
            }
        } else {
            if ((slot->flags & RVI_WF_F_GRAV_OFF) && ops->set_entity_gravity) {
                (void)ops->set_entity_gravity(h, true);
            }
        }

        if (zero_vel || !restore_vel) {
            if (ops->set_vel) ops->set_vel(h, 0.0f, 0.0f, 0.0f);
            if ((slot->kind == RVI_WF_KIND_VEH || slot->kind == RVI_WF_KIND_OBJ) && ops->set_angvel) {
                ops->set_angvel(h, 0.0f, 0.0f, 0.0f);
            }
        } else {
            if ((slot->flags & RVI_WF_F_HAS_VEL) && ops->set_vel) {
                ops->set_vel(h, slot->vx, slot->vy, slot->vz);
            }
            if ((slot->flags & RVI_WF_F_HAS_ANGVEL) &&
                (slot->kind == RVI_WF_KIND_VEH || slot->kind == RVI_WF_KIND_OBJ) && ops->set_angvel) {
                ops->set_angvel(h, slot->wx, slot->wy, slot->wz);
            }
        }
    }

    rvi_wf_hash_erase(st, h);
    if (slot->kind < 4u && st->counts[slot->kind] > 0u) {
        st->counts[slot->kind]--;
    }
    slot->active = 0u;
    slot->flags = 0u;
    slot->a = 0u;
    slot->b = 0u;
}

static void rvi_wf_restore_kind(const rvi_wf_ops *ops, rvi_wf_state *st, uint8_t kind, bool restore_vel) {
    size_t base = rvi_wf_kind_base(kind);
    size_t cap = rvi_wf_kind_cap(kind);
    for (size_t i = 0u; i < cap; ++i) {
        uint16_t idx = (uint16_t)(base + i);
        if (st->slots[idx].active) {
            rvi_wf_restore_slot(ops, st, idx, restore_vel, false);
        }
    }
}

static void rvi_wf_restore_globals(const rvi_wf_ops *ops, rvi_wf_state *st, bool only_density, bool only_weather) {
    if (!ops) return;
    if ((!only_weather) && st->applied_density_tog) {
        if (ops->set_density_toggles) ops->set_density_toggles(false);
        st->applied_density_tog = false;
    }
    if ((!only_density && !only_weather) && st->applied_walla) {
        if (ops->set_walla) ops->set_walla(false);
        st->applied_walla = false;
    }
    if ((!only_density) && st->applied_weather) {
        if (ops->set_weather_frozen) ops->set_weather_frozen(false);
        st->applied_weather = false;
    }
    if ((!only_density) && st->applied_clock) {
        if (ops->apply_clock_pause) ops->apply_clock_pause(false, 0);
        if (ops->restore_ms_per_min) ops->restore_ms_per_min(st->saved_ms_per_min);
        st->applied_clock = false;
        st->clock_pinned = false;
        st->saved_ms_per_min = 0;
    }
    if ((!only_density) && st->applied_ptfx) {
        if (ops->set_ptfx_disabled) ops->set_ptfx_disabled(false);
        st->applied_ptfx = false;
    }
}

static void rvi_wf_release(
    const rvi_wf_ops *ops,
    rvi_wf_state *st,
    bool restore_vel,
    bool watchdog,
    const char *err,
    uint64_t now_ms
) {
    if (!st) return;
    if (ops) {
        for (uint16_t i = 0u; i < (uint16_t)RVI_WF_TOTAL_CAP; ++i) {
            if (st->slots[i].active) {
                rvi_wf_restore_slot(ops, st, i, restore_vel, false);
            }
        }
        rvi_wf_restore_globals(ops, st, false, false);
    }
    st->active = false;
    st->need_scan = false;
    st->need_globals = false;
    st->last_hb_ms = 0u;
    st->last_stats_ms = now_ms;
    st->last_active_veh.a = st->last_active_veh.b = 0u;
    st->grace_veh.a = st->grace_veh.b = 0u;
    st->grace_start_ms = 0u;
    st->grace_until_ms = 0u;
    memset(st->counts, 0, sizeof(st->counts));
    rvi_wf_hash_clear(st);
    if (watchdog && ops && ops->log_line) {
        ops->log_line("[RewindVI_INI] world_freeze watchdog expired -> released");
    }
    rvi_wf_emit_stats(ops, st, true, watchdog, err);
}

static uint64_t rvi_wf_grace_ms(float slowmo_scale) {
    float s = slowmo_scale;
    if (!(s == s) || s < 0.05f) s = 0.05f;
    if (s > 1.0f) s = 1.0f;
    float ms = 2500.0f / s;
    if (ms < (float)RVI_WF_GRACE_MIN_MS) return RVI_WF_GRACE_MIN_MS;
    if (ms > (float)RVI_WF_GRACE_MAX_MS) return RVI_WF_GRACE_MAX_MS;
    return (uint64_t)(ms + 0.5f);
}

static void rvi_wf_push_exempt(rvi_wf_handle arr[8], int *io_n, rvi_wf_handle h) {
    if (!rvi_wf_valid_h(h) || *io_n >= 8) return;
    for (int i = 0; i < *io_n; ++i) {
        if (rvi_wf_eq_h(arr[i], h)) return;
    }
    arr[(*io_n)++] = h;
}

static bool rvi_wf_is_exempt(const rvi_wf_handle arr[8], int n, rvi_wf_handle h) {
    for (int i = 0; i < n; ++i) {
        if (rvi_wf_eq_h(arr[i], h)) return true;
    }
    return false;
}

static int rvi_wf_collect_exempt(
    const rvi_wf_ops *ops,
    rvi_wf_state *st,
    uint64_t now_ms,
    rvi_wf_handle out_ex[8],
    rvi_wf_handle *out_ped
) {
    int n = 0;
    rvi_wf_handle ped_live = ops->get_player_ped ? ops->get_player_ped() : (rvi_wf_handle){ 0u, 0u };
    rvi_wf_push_exempt(out_ex, &n, ped_live);
    rvi_wf_push_exempt(out_ex, &n, st->req.player_ped);
    rvi_wf_push_exempt(out_ex, &n, st->req.player_veh);

    rvi_wf_handle ped = rvi_wf_valid_h(ped_live) ? ped_live : st->req.player_ped;
    if (out_ped) *out_ped = ped;

    rvi_wf_handle veh_cur = { 0u, 0u };
    rvi_wf_handle veh_ent = { 0u, 0u };
    rvi_wf_handle veh_alt = { 0u, 0u };
    rvi_wf_handle veh_last = { 0u, 0u };
    bool exiting = false, entering = false, jumping = false;

    if (rvi_wf_valid_h(ped)) {
        if (ops->get_veh_using) {
            veh_cur = ops->get_veh_using(ped, false);
            veh_last = ops->get_veh_using(ped, true);
        }
        if (ops->get_veh_entering) {
            veh_ent = ops->get_veh_entering(ped);
        }
        if (!rvi_wf_valid_h(veh_cur) && ops->is_in_any_veh && ops->is_in_any_veh(ped) && ops->get_veh_alt) {
            veh_alt = ops->get_veh_alt(ped);
        }
        rvi_wf_handle check_v = rvi_wf_valid_h(veh_last) ? veh_last :
                                (rvi_wf_valid_h(veh_ent) ? veh_ent : st->last_active_veh);
        if (ops->is_exiting_trans && rvi_wf_valid_h(check_v)) {
            exiting = ops->is_exiting_trans(ped, check_v);
        }
        if (ops->is_entering_trans && rvi_wf_valid_h(check_v)) {
            entering = ops->is_entering_trans(ped, check_v);
        }
        if (ops->is_jumping_out) {
            jumping = ops->is_jumping_out(ped);
        }
    }

    rvi_wf_push_exempt(out_ex, &n, veh_cur);
    rvi_wf_push_exempt(out_ex, &n, veh_ent);
    rvi_wf_push_exempt(out_ex, &n, veh_alt);

    rvi_wf_handle occ = rvi_wf_valid_h(veh_cur) ? veh_cur :
                        (rvi_wf_valid_h(veh_alt) ? veh_alt : veh_ent);
    uint64_t g_ms = rvi_wf_grace_ms(st->req.slowmo_scale);

    if (exiting || entering || jumping) {
        rvi_wf_handle gv = rvi_wf_valid_h(veh_last) ? veh_last :
                           (rvi_wf_valid_h(veh_ent) ? veh_ent : st->last_active_veh);
        rvi_wf_push_exempt(out_ex, &n, veh_last);
        if (rvi_wf_valid_h(gv)) {
            st->grace_veh = gv;
            st->grace_start_ms = now_ms;
            st->grace_until_ms = now_ms + g_ms;
        }
    }
    if (rvi_wf_valid_h(occ)) {
        st->last_active_veh = occ;
    } else if (rvi_wf_valid_h(st->last_active_veh)) {
        st->grace_veh = st->last_active_veh;
        st->grace_start_ms = now_ms;
        st->grace_until_ms = now_ms + g_ms;
        st->last_active_veh.a = st->last_active_veh.b = 0u;
    }

    if (rvi_wf_valid_h(st->grace_veh)) {
        if (now_ms >= st->grace_start_ms && now_ms < st->grace_until_ms) {
            rvi_wf_push_exempt(out_ex, &n, st->grace_veh);
        } else {
            st->grace_veh.a = st->grace_veh.b = 0u;
            st->grace_start_ms = 0u;
            st->grace_until_ms = 0u;
        }
    }
    return n;
}

static void rvi_wf_freeze_new_slot(
    const rvi_wf_ops *ops,
    rvi_wf_state *st,
    uint8_t kind,
    rvi_wf_handle h,
    uint32_t model_u32
) {
    size_t base = rvi_wf_kind_base(kind);
    size_t cap = rvi_wf_kind_cap(kind);
    uint16_t free_idx = RVI_WF_HASH_EMPTY;
    for (size_t i = 0u; i < cap; ++i) {
        uint16_t idx = (uint16_t)(base + i);
        if (!st->slots[idx].active) {
            free_idx = idx;
            break;
        }
    }
    if (free_idx == RVI_WF_HASH_EMPTY) {
        return;
    }

    rvi_wf_slot *slot = &st->slots[free_idx];
    memset(slot, 0, sizeof(*slot));
    slot->a = h.a;
    slot->b = h.b;
    slot->model_u32 = model_u32;
    slot->seen_gen = st->gen;
    slot->kind = kind;
    slot->active = 1u;

    if (ops->get_vel) {
        float vx = 0.0f, vy = 0.0f, vz = 0.0f;
        if (ops->get_vel(h, &vx, &vy, &vz) &&
            rvi_is_finite_coord(vx) && rvi_is_finite_coord(vy) && rvi_is_finite_coord(vz)) {
            slot->vx = vx; slot->vy = vy; slot->vz = vz;
            slot->flags |= RVI_WF_F_HAS_VEL;
        }
    }
    if ((kind == RVI_WF_KIND_VEH || kind == RVI_WF_KIND_OBJ) && ops->get_rotvel) {
        float wx = 0.0f, wy = 0.0f, wz = 0.0f;
        if (ops->get_rotvel(h, &wx, &wy, &wz) &&
            rvi_is_finite_coord(wx) && rvi_is_finite_coord(wy) && rvi_is_finite_coord(wz)) {
            slot->wx = wx; slot->wy = wy; slot->wz = wz;
            slot->flags |= RVI_WF_F_HAS_ANGVEL;
        }
    }

    if (ops->set_freeze) ops->set_freeze(h, true);
    if (ops->set_vel) ops->set_vel(h, 0.0f, 0.0f, 0.0f);

    if (kind == RVI_WF_KIND_VEH) {
        if (ops->set_angvel) ops->set_angvel(h, 0.0f, 0.0f, 0.0f);
        if (ops->set_veh_handbrake && ops->set_veh_handbrake(h, true)) slot->flags |= RVI_WF_F_HB_ON;
        if (ops->set_veh_gravity && ops->set_veh_gravity(h, false)) slot->flags |= RVI_WF_F_GRAV_OFF;
        if (ops->stop_veh_horn) ops->stop_veh_horn(h);
    } else if (kind == RVI_WF_KIND_PED) {
        if (ops->set_ped_can_ragdoll && ops->set_ped_can_ragdoll(h, false)) slot->flags |= RVI_WF_F_NO_RAGDOLL;
        if (ops->set_ped_block_events && ops->set_ped_block_events(h, true)) slot->flags |= RVI_WF_F_EV_BLOCK;
        if (ops->set_ped_move_rate && ops->set_ped_move_rate(h, 0.0f)) slot->flags |= RVI_WF_F_MR_ZERO;
    } else {
        if (kind == RVI_WF_KIND_OBJ && ops->set_angvel) ops->set_angvel(h, 0.0f, 0.0f, 0.0f);
        if (ops->set_entity_gravity && ops->set_entity_gravity(h, false)) slot->flags |= RVI_WF_F_GRAV_OFF;
    }

    if (st->req.freeze_dynamic && ops->set_entity_dynamic && ops->set_entity_dynamic(h, false)) {
        slot->flags |= RVI_WF_F_DYN_OFF;
    }

    st->counts[kind]++;
    rvi_wf_hash_insert(st, free_idx);
}

static void rvi_wf_apply_cmd(const rvi_wf_ops *ops, rvi_wf_state *st, const rvi_wf_req *req, uint64_t now_ms) {
    if (!st || !req) return;
    if (!req->active) {
        st->seq = req->seq;
        rvi_wf_release(ops, st, req->restore_vel, false, "", now_ms);
        return;
    }
    if (!ops || !ops->has_pool_api || !ops->has_pool_api()) {
        st->seq = req->seq;
        st->active = false;
        rvi_wf_emit_stats(ops, st, false, false, "no_world_api");
        return;
    }

    bool was_active = st->active;
    bool prev_obj = st->req.freeze_objects;
    bool prev_pkp = st->req.freeze_pickups;
    bool prev_weather = st->req.freeze_weather;
    bool prev_density = st->req.freeze_density;

    st->req = *req;
    st->seq = req->seq;
    st->last_hb_ms = now_ms;
    st->active = true;

    if (!was_active) {
        st->need_scan = true;
        st->need_globals = true;
        st->last_stats_ms = 0u; /* force stats emit on enter */
    } else {
        if (prev_obj && !req->freeze_objects) {
            rvi_wf_restore_kind(ops, st, RVI_WF_KIND_OBJ, req->restore_vel);
        } else if (!prev_obj && req->freeze_objects) {
            st->need_scan = true;
        }
        if (prev_pkp && !req->freeze_pickups) {
            rvi_wf_restore_kind(ops, st, RVI_WF_KIND_PKP, req->restore_vel);
        } else if (!prev_pkp && req->freeze_pickups) {
            st->need_scan = true;
        }
        if (prev_weather && !req->freeze_weather) {
            rvi_wf_restore_globals(ops, st, false, true);
        } else if (!prev_weather && req->freeze_weather) {
            st->need_globals = true;
        }
        if (prev_density && !req->freeze_density) {
            rvi_wf_restore_globals(ops, st, true, false);
        } else if (!prev_density && req->freeze_density) {
            st->need_globals = true;
        }
    }
}

static void rvi_wf_scan_pool(
    const rvi_wf_ops *ops,
    rvi_wf_state *st,
    uint8_t kind,
    const rvi_wf_handle exempt[8],
    int exempt_n,
    bool has_px,
    float px, float py, float pz
) {
    if (!ops->world_get_all) return;
    int n = ops->world_get_all((int)kind, st->raw, RVI_WF_RAW_CAP);
    if (n <= 0) return;
    if (n > RVI_WF_RAW_CAP) n = RVI_WF_RAW_CAP;

    bool use_radius = (st->req.radius > 0.0f && has_px && ops->get_coords != NULL);
    float r2 = st->req.radius * st->req.radius;

    for (int i = 0; i < n; ++i) {
        rvi_wf_handle h = st->raw[i];
        if (!rvi_wf_valid_h(h) || rvi_wf_is_exempt(exempt, exempt_n, h)) {
            continue;
        }
        int existing = rvi_wf_hash_find(st, h);
        if (existing >= 0) {
            if (use_radius) {
                float ex = 0.0f, ey = 0.0f, ez = 0.0f;
                if (ops->get_coords(h, &ex, &ey, &ez) &&
                    rvi_is_finite_coord(ex) && rvi_is_finite_coord(ey) && rvi_is_finite_coord(ez)) {
                    float dx = ex - px, dy = ey - py, dz = ez - pz;
                    if (dx * dx + dy * dy + dz * dz > r2) {
                        rvi_wf_restore_slot(ops, st, (uint16_t)existing, st->req.restore_vel, false);
                        continue;
                    }
                }
            }
            if (rvi_wf_slot_alive_same_model(ops, &st->slots[existing])) {
                st->slots[existing].seen_gen = st->gen;
            } else {
                rvi_wf_restore_slot(ops, st, (uint16_t)existing, false, false);
            }
            continue;
        }

        if (!ops->entity_exists || !ops->entity_exists(h)) continue;
        uint32_t model_u32 = 0u;
        if (ops->get_model && !ops->get_model(h, &model_u32)) continue;
        if (use_radius) {
            float ex = 0.0f, ey = 0.0f, ez = 0.0f;
            if (!ops->get_coords(h, &ex, &ey, &ez) ||
                !rvi_is_finite_coord(ex) || !rvi_is_finite_coord(ey) || !rvi_is_finite_coord(ez)) {
                continue;
            }
            float dx = ex - px, dy = ey - py, dz = ez - pz;
            if (dx * dx + dy * dy + dz * dz > r2) {
                continue;
            }
        }
        rvi_wf_freeze_new_slot(ops, st, kind, h, model_u32);
    }
}

static void rvi_wf_tick(const rvi_wf_ops *ops, rvi_wf_state *st, uint64_t now_ms) {
    if (!ops || !st || !st->active) {
        return;
    }

    if (!rvi_is_menu_lock_active(1, st->last_hb_ms, now_ms, RVI_WF_TIMEOUT_MS)) {
        rvi_wf_release(ops, st, false, true, "watchdog_timeout", now_ms);
        return;
    }

    rvi_wf_handle exempt[8];
    rvi_wf_handle ped = { 0u, 0u };
    int exempt_n = rvi_wf_collect_exempt(ops, st, now_ms, exempt, &ped);

    /* Immediately unfreeze (with zero velocity) any tracked entity the player entered/exempted. */
    for (int k = 0; k < exempt_n; ++k) {
        int idx = rvi_wf_hash_find(st, exempt[k]);
        if (idx >= 0) {
            rvi_wf_restore_slot(ops, st, (uint16_t)idx, false, true);
        }
    }

    /* One-shot toggle globals on enter or mode toggle-on. */
    if (st->need_globals) {
        st->need_globals = false;
        if (st->req.freeze_density && !st->applied_density_tog && ops->set_density_toggles) {
            ops->set_density_toggles(true);
            st->applied_density_tog = true;
        }
        if (!st->applied_walla && ops->set_walla) {
            ops->set_walla(true);
            st->applied_walla = true;
        }
        if (st->req.freeze_weather) {
            if (!st->applied_weather && ops->set_weather_frozen) {
                ops->set_weather_frozen(true);
                st->applied_weather = true;
            }
            if (!st->applied_clock && ops->apply_clock_pause) {
                if (ops->save_clock &&
                    ops->save_clock(&st->pin_hh, &st->pin_mm, &st->pin_ss,
                                    &st->pin_dd, &st->pin_mo, &st->pin_yy, &st->saved_ms_per_min)) {
                    st->clock_pinned = true;
                }
                ops->apply_clock_pause(true, 0x7FFFFFFF);
                st->applied_clock = true;
            }
            if (!st->applied_ptfx && ops->set_ptfx_disabled) {
                ops->set_ptfx_disabled(true);
                st->applied_ptfx = true;
            }
        }
    }

    /* Per-frame global suppression (60 Hz). */
    if (st->req.freeze_density && ops->apply_density_frame) {
        ops->apply_density_frame();
    }
    if (ops->apply_ai_events_frame) {
        ops->apply_ai_events_frame();
    }
    if (st->req.freeze_weather && st->clock_pinned && ops->pin_clock) {
        ops->pin_clock(st->pin_hh, st->pin_mm, st->pin_ss, st->pin_dd, st->pin_mo, st->pin_yy);
    }

    /* Throttled 10 Hz full 4-pool discovery sweep (+ immediate on enter). */
    if (st->need_scan || now_ms < st->last_scan_ms || (now_ms - st->last_scan_ms) >= RVI_WF_SCAN_INTERVAL_MS) {
        uint64_t t0 = ops->now_us ? ops->now_us() : 0u;
        st->need_scan = false;
        st->last_scan_ms = now_ms;
        st->gen++;
        rvi_wf_hash_rebuild(st);

        float px = 0.0f, py = 0.0f, pz = 0.0f;
        bool has_px = (st->req.radius > 0.0f && rvi_wf_valid_h(ped) && ops->get_coords &&
                       ops->get_coords(ped, &px, &py, &pz) &&
                       rvi_is_finite_coord(px) && rvi_is_finite_coord(py) && rvi_is_finite_coord(pz));

        rvi_wf_scan_pool(ops, st, RVI_WF_KIND_VEH, exempt, exempt_n, has_px, px, py, pz);
        rvi_wf_scan_pool(ops, st, RVI_WF_KIND_PED, exempt, exempt_n, has_px, px, py, pz);
        if (st->req.freeze_objects) {
            rvi_wf_scan_pool(ops, st, RVI_WF_KIND_OBJ, exempt, exempt_n, has_px, px, py, pz);
        }
        if (st->req.freeze_pickups) {
            rvi_wf_scan_pool(ops, st, RVI_WF_KIND_PKP, exempt, exempt_n, has_px, px, py, pz);
        }
        if (ops->now_us) {
            uint64_t t1 = ops->now_us();
            uint64_t dt = (t1 >= t0) ? (t1 - t0) : 0u;
            st->last_scan_us = (dt > 0xFFFFFFFFULL) ? 0xFFFFFFFFu : (uint32_t)dt;
        }
    }

    /* 60 Hz freeze re-assert with strict DOES_ENTITY_EXIST + model_u32 guard. */
    for (uint16_t i = 0u; i < (uint16_t)RVI_WF_TOTAL_CAP; ++i) {
        rvi_wf_slot *slot = &st->slots[i];
        if (!slot->active) continue;
        rvi_wf_handle h = { slot->a, slot->b };
        if (rvi_wf_is_exempt(exempt, exempt_n, h)) {
            rvi_wf_restore_slot(ops, st, i, false, true);
            continue;
        }
        if (!rvi_wf_slot_alive_same_model(ops, slot)) {
            rvi_wf_hash_erase(st, h);
            if (slot->kind < 4u && st->counts[slot->kind] > 0u) st->counts[slot->kind]--;
            slot->active = 0u;
            slot->flags = 0u;
            continue;
        }
        if (ops->set_freeze) {
            ops->set_freeze(h, true);
        }
    }

    if (st->last_stats_ms == 0u || now_ms < st->last_stats_ms || (now_ms - st->last_stats_ms) >= RVI_WF_STATS_INTERVAL_MS) {
        st->last_stats_ms = now_ms;
        rvi_wf_emit_stats(ops, st, true, false, "");
    }
}

#ifndef REWINDVI_BRIDGE_NO_DLLMAIN

/* ---- ViceHook C11 ABI (sdk/inc/main.h) ---- */
typedef struct VhEntity { uint64_t a, b; } VhEntity;

typedef void (*VhEventHandler)(const char *name, const char *json, void *ctx);
typedef int  (*PFN_eventSubscribe)(HMODULE module, const char *name, VhEventHandler handler, void *ctx);
typedef BOOL (*PFN_eventUnsubscribe)(int id);
typedef void (*PFN_scriptRegister)(HMODULE module, void (*main)(void));
typedef void (*PFN_scriptUnregister)(HMODULE module);
typedef void (*PFN_scriptWait)(DWORD ms);
typedef void (*PFN_unloadHandlerRegister)(HMODULE module, void (*handler)(void));
typedef void (*PFN_logLine)(const char *utf8);
typedef void (*PFN_blockGameInput)(uint32_t what);
typedef void (*PFN_blockGameKey)(int vk);
typedef BOOL (*PFN_nativeExists)(uint64_t id);
typedef void (*PFN_nativeInit)(uint64_t id);
typedef void (*PFN_nativePush64)(uint64_t cell);
typedef uint64_t *(*PFN_nativeCall)(void);
typedef int  (*PFN_worldGetAll)(int kind, VhEntity *out, int cap);

typedef struct vh_api {
    PFN_scriptRegister        scriptRegister;
    PFN_scriptUnregister      scriptUnregister;
    PFN_scriptWait            scriptWait;
    PFN_unloadHandlerRegister unloadHandlerRegister;
    PFN_eventSubscribe        eventSubscribe;
    PFN_eventUnsubscribe      eventUnsubscribe;
    PFN_eventEmit             eventEmit;
    PFN_logLine               logLine;
    PFN_blockGameInput        blockGameInput;
    PFN_blockGameKey          blockGameKey;
    PFN_nativeExists          nativeExists;
    PFN_nativeInit            nativeInit;
    PFN_nativePush64          nativePush64;
    PFN_nativeCall            nativeCall;
    PFN_worldGetAll           worldGetAll;
    PFN_menuPageAdd           menuPageAdd;
    PFN_menuItemAdd           menuItemAdd;
    PFN_menuItemSet           menuItemSet;
    PFN_menuPageOpen          menuPageOpen;
} vh_api;

static HMODULE g_hMod = NULL;
static vh_api  g_vh = {0};

static wchar_t g_scripts_dir[RVI_PATH_CAP];
static wchar_t g_ini_path[RVI_PATH_CAP];
static wchar_t g_tmp_path[RVI_PATH_CAP];
static wchar_t g_vh_path[RVI_PATH_CAP];

static volatile LONG g_stopping = 0;
static volatile LONG g_registered = 0;
static volatile LONG g_inflight = 0;
static volatile LONG g_sub_load = 0;
static volatile LONG g_sub_save = 0;
static volatile LONG g_sub_menu_lock = 0;
static volatile LONG g_sub_world_scan = 0;
static volatile LONG g_sub_menu_sync = 0;
static volatile LONG g_sub_menu_open = 0;
static volatile LONG g_sub_telem = 0;
static volatile LONG g_sub_wf = 0;

static rvi_vm_state g_vm_state = {0};
static char         g_vm_evt[256];
static rvi_ui_mode  g_ui_mode = RVI_UI_MODE_VICEMENU;

/* rwvi_telem_v1 placed in writable .data (aligned 16); magic is written at runtime only. */
_Alignas(16) static rwvi_telem_v1 g_rwvi_telem = {
    .schema_version = RWVI_TELEM_SCHEMA_VERSION,
    .struct_size = RWVI_TELEM_STRUCT_SIZE
};

/* Menu lock state guarded by g_io_cs for atomic snapshot updates + watchdog auto-release. */
static volatile LONG g_menu_lock_on = 0;
static uint64_t      g_menu_lock_hb_ms = 0u;
static int           g_menu_lock_vk = 0;
static bool          g_lock_natives_probed = false;
static bool          g_has_disable_all = false;
static bool          g_has_disable_ctrl = false;
static bool          g_has_enable_ctrl = false;

/* Read-only world scan request/scratch buffers (zero malloc). */
static volatile LONG      g_world_scan_pending = 0;
static rvi_world_scan_req g_world_req = {0};
static VhEntity           g_world_raw[RVI_WORLD_RAW_CAP];
static rvi_world_cand     g_world_top_veh[RVI_WORLD_TOP_CAP];
static rvi_world_cand     g_world_top_ped[RVI_WORLD_TOP_CAP];
static rvi_world_cand     g_world_top_obj[RVI_WORLD_TOP_CAP];
static char               g_world_evt[RVI_MAX_EVENT_BYTES + 1u];

/* Option 1: 4-Pool World Freeze Engine state (zero malloc, static BSS). */
static volatile LONG g_wf_cmd_pending = 0;
static rvi_wf_req    g_wf_pending_req = {0};
static uint64_t      g_wf_live_hb_ms = 0u;
static rvi_wf_state  g_wf_state = {0};
static bool          g_wf_natives_probed = false;
static bool          g_wf_has_nat_call = false;
static bool          g_wf_nat_player_ped = false;
static bool          g_wf_nat_exists = false;
static bool          g_wf_nat_model = false;
static bool          g_wf_nat_coords = false;
static bool          g_wf_nat_veh_using = false;
static bool          g_wf_nat_veh_entering = false;
static bool          g_wf_nat_veh_alt = false;
static bool          g_wf_nat_in_any_veh = false;
static bool          g_wf_nat_exiting_trans = false;
static bool          g_wf_nat_entering_trans = false;
static bool          g_wf_nat_jumping_out = false;
static bool          g_wf_nat_freeze = false;
static bool          g_wf_nat_get_vel = false;
static bool          g_wf_nat_get_rotvel = false;
static bool          g_wf_nat_set_vel = false;
static bool          g_wf_nat_set_angvel = false;
static bool          g_wf_nat_ent_grav = false;
static bool          g_wf_nat_ent_dyn = false;
static bool          g_wf_nat_veh_hb = false;
static bool          g_wf_nat_veh_grav = false;
static bool          g_wf_nat_stop_horn = false;
static bool          g_wf_nat_can_ragdoll = false;
static bool          g_wf_nat_block_events = false;
static bool          g_wf_nat_move_rate = false;
static bool          g_wf_nat_clear_move_rate = false;
static bool          g_wf_nat_dens_veh = false;
static bool          g_wf_nat_dens_rveh = false;
static bool          g_wf_nat_dens_park = false;
static bool          g_wf_nat_dens_ped = false;
static bool          g_wf_nat_dens_scn = false;
static bool          g_wf_nat_no_trains = false;
static bool          g_wf_nat_rnd_boats = false;
static bool          g_wf_nat_rnd_cops = false;
static bool          g_wf_nat_block_amb = false;
static bool          g_wf_nat_sup_shock = false;
static bool          g_wf_nat_sup_agit = false;
static bool          g_wf_nat_weather_frz = false;
static bool          g_wf_nat_pause_clk = false;
static bool          g_wf_nat_get_mspm = false;
static bool          g_wf_nat_set_mspm = false;
static bool          g_wf_nat_rst_mspm = false;
static bool          g_wf_nat_clk_hh = false;
static bool          g_wf_nat_clk_mm = false;
static bool          g_wf_nat_clk_ss = false;
static bool          g_wf_nat_clk_dd = false;
static bool          g_wf_nat_clk_mo = false;
static bool          g_wf_nat_clk_yy = false;
static bool          g_wf_nat_set_clk_t = false;
static bool          g_wf_nat_set_clk_d = false;
static bool          g_wf_nat_water_ptfx = false;
static bool          g_wf_nat_down_ptfx = false;
static bool          g_wf_nat_set_walla = false;
static bool          g_wf_nat_rst_walla = false;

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

static uint32_t rvi_bridge_static_rss_kb(void) {
    size_t bytes = sizeof(g_ini_buf) + sizeof(g_evt_buf) + sizeof(g_world_evt) +
                   sizeof(g_world_raw) + sizeof(g_world_top_veh) + sizeof(g_world_top_ped) +
                   sizeof(g_world_top_obj) + sizeof(g_wf_state) + sizeof(g_rwvi_telem) +
                   sizeof(g_vm_state) + sizeof(g_vm_evt);
    return (uint32_t)((bytes + 1023u) / 1024u);
}

static uint32_t rvi_current_bridge_flags(void) {
    uint32_t f = 0u;
    bool has_fg = (g_vh.blockGameInput != NULL) || (g_vh.blockGameKey != NULL) ||
                  (g_vh.nativeInit != NULL && g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
    bool has_ws = (g_vh.worldGetAll != NULL && g_vh.nativeInit != NULL &&
                   g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
    if (has_fg) f |= RWVI_TF_BRIDGE_FRAME_LOCK;
    if (has_ws) f |= RWVI_TF_WORLD_SCAN_OK;
    if (g_ui_mode == RVI_UI_MODE_VICEMENU && g_vm_state.page_id > 0) f |= RWVI_TF_UI_VICEMENU;
    return f;
}

__declspec(dllexport) const void *rwvi_get_telem_ptr(void) {
    return &g_rwvi_telem;
}

static uint64_t rvi_f32_cell(float f) {
    uint32_t bits = 0u;
    memcpy(&bits, &f, 4u);
    return (uint64_t)bits;
}

static bool rvi_nat_has(uint64_t hash) {
    if (!g_wf_has_nat_call) return false;
    return g_vh.nativeExists ? (g_vh.nativeExists(hash) != FALSE) : true;
}

static void rvi_probe_wf_natives_once(void) {
    if (g_wf_natives_probed) return;
    g_wf_natives_probed = true;
    g_wf_has_nat_call = (g_vh.nativeInit != NULL && g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
    g_wf_nat_player_ped      = rvi_nat_has(RVI_NAT_PLAYER_PED_ID);
    g_wf_nat_exists          = rvi_nat_has(RVI_NAT_DOES_ENTITY_EXIST);
    g_wf_nat_model           = rvi_nat_has(RVI_NAT_GET_ENTITY_MODEL);
    g_wf_nat_coords          = rvi_nat_has(RVI_NAT_GET_ENTITY_COORDS);
    g_wf_nat_veh_using       = rvi_nat_has(RVI_NAT_GET_VEH_PED_IS_USING);
    g_wf_nat_veh_entering    = rvi_nat_has(RVI_NAT_GET_VEH_PED_ENTERING);
    g_wf_nat_veh_alt         = rvi_nat_has(RVI_NAT_GET_VEH_PED_ALT);
    g_wf_nat_in_any_veh      = rvi_nat_has(RVI_NAT_IS_PED_IN_ANY_VEH);
    g_wf_nat_exiting_trans   = rvi_nat_has(RVI_NAT_IS_PED_EXITING_TRANS);
    g_wf_nat_entering_trans  = rvi_nat_has(RVI_NAT_IS_PED_ENTERING_TRANS);
    g_wf_nat_jumping_out     = rvi_nat_has(RVI_NAT_IS_PED_JUMPING_OUT_VEH);
    g_wf_nat_freeze          = rvi_nat_has(RVI_NAT_FREEZE_ENTITY_POS);
    g_wf_nat_get_vel         = rvi_nat_has(RVI_NAT_GET_ENTITY_SPEED_VEC);
    g_wf_nat_get_rotvel      = rvi_nat_has(RVI_NAT_GET_ENTITY_ROTVEL);
    g_wf_nat_set_vel         = rvi_nat_has(RVI_NAT_SET_ENTITY_VELOCITY);
    g_wf_nat_set_angvel      = rvi_nat_has(RVI_NAT_SET_ENTITY_ANGVEL);
    g_wf_nat_ent_grav        = rvi_nat_has(RVI_NAT_SET_ENTITY_HAS_GRAVITY);
    g_wf_nat_ent_dyn         = rvi_nat_has(RVI_NAT_SET_ENTITY_DYNAMIC);
    g_wf_nat_veh_hb          = rvi_nat_has(RVI_NAT_SET_VEH_HANDBRAKE);
    g_wf_nat_veh_grav        = rvi_nat_has(RVI_NAT_SET_VEH_GRAVITY);
    g_wf_nat_stop_horn       = rvi_nat_has(RVI_NAT_STOP_VEH_HORN);
    g_wf_nat_can_ragdoll     = rvi_nat_has(RVI_NAT_SET_PED_CAN_RAGDOLL);
    g_wf_nat_block_events    = rvi_nat_has(RVI_NAT_SET_PED_BLOCK_EVENTS);
    g_wf_nat_move_rate       = rvi_nat_has(RVI_NAT_SET_PED_MOVE_RATE);
    g_wf_nat_clear_move_rate = rvi_nat_has(RVI_NAT_CLEAR_PED_MOVE_RATE);
    g_wf_nat_dens_veh        = rvi_nat_has(RVI_NAT_SET_VEH_DENS_FRAME);
    g_wf_nat_dens_rveh       = rvi_nat_has(RVI_NAT_SET_RND_VEH_DENS_FRAME);
    g_wf_nat_dens_park       = rvi_nat_has(RVI_NAT_SET_PRK_VEH_DENS_FRAME);
    g_wf_nat_dens_ped        = rvi_nat_has(RVI_NAT_SET_PED_DENS_FRAME);
    g_wf_nat_dens_scn        = rvi_nat_has(RVI_NAT_SET_SCN_PED_DENS_FRAME);
    g_wf_nat_no_trains       = rvi_nat_has(RVI_NAT_DISABLE_TRAINS_FRAME);
    g_wf_nat_rnd_boats       = rvi_nat_has(RVI_NAT_SET_RANDOM_BOATS);
    g_wf_nat_rnd_cops        = rvi_nat_has(RVI_NAT_SET_RANDOM_COPS);
    g_wf_nat_block_amb       = rvi_nat_has(RVI_NAT_BLOCK_AMB_PEDS_FRAME);
    g_wf_nat_sup_shock       = rvi_nat_has(RVI_NAT_SUPPRESS_SHOCKING);
    g_wf_nat_sup_agit        = rvi_nat_has(RVI_NAT_SUPPRESS_AGITATION);
    g_wf_nat_weather_frz     = rvi_nat_has(RVI_NAT_SET_WEATHER_FROZEN);
    g_wf_nat_pause_clk       = rvi_nat_has(RVI_NAT_PAUSE_CLOCK);
    g_wf_nat_get_mspm        = rvi_nat_has(RVI_NAT_GET_MS_PER_GAME_MIN);
    g_wf_nat_set_mspm        = rvi_nat_has(RVI_NAT_SET_MS_PER_GAME_MIN);
    g_wf_nat_rst_mspm        = rvi_nat_has(RVI_NAT_RESET_MS_PER_GAME_MIN);
    g_wf_nat_clk_hh          = rvi_nat_has(RVI_NAT_GET_CLOCK_HOURS);
    g_wf_nat_clk_mm          = rvi_nat_has(RVI_NAT_GET_CLOCK_MINUTES);
    g_wf_nat_clk_ss          = rvi_nat_has(RVI_NAT_GET_CLOCK_SECONDS);
    g_wf_nat_clk_dd          = rvi_nat_has(RVI_NAT_GET_CLOCK_DAY);
    g_wf_nat_clk_mo          = rvi_nat_has(RVI_NAT_GET_CLOCK_MONTH);
    g_wf_nat_clk_yy          = rvi_nat_has(RVI_NAT_GET_CLOCK_YEAR);
    g_wf_nat_set_clk_t       = rvi_nat_has(RVI_NAT_SET_CLOCK_TIME);
    g_wf_nat_set_clk_d       = rvi_nat_has(RVI_NAT_SET_CLOCK_DATE);
    g_wf_nat_water_ptfx      = rvi_nat_has(RVI_NAT_DISABLE_WATER_PTFX);
    g_wf_nat_down_ptfx       = rvi_nat_has(RVI_NAT_DISABLE_DOWNWASH_PTFX);
    g_wf_nat_set_walla       = rvi_nat_has(RVI_NAT_SET_PED_WALLA_DENSITY);
    g_wf_nat_rst_walla       = rvi_nat_has(RVI_NAT_RESET_PED_WALLA_DENS);
}

static bool rvi_wf_vh_has_pool_api(void) {
    return (g_vh.worldGetAll != NULL && g_vh.nativeInit != NULL &&
            g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
}

static int rvi_wf_vh_world_get_all(int kind, rvi_wf_handle *out, int cap) {
    if (!g_vh.worldGetAll || !out || cap <= 0) return 0;
    return g_vh.worldGetAll(kind, (VhEntity *)out, cap);
}

static uint64_t rvi_wf_vh_now_us(void) {
    LARGE_INTEGER freq, cnt;
    if (!QueryPerformanceFrequency(&freq) || freq.QuadPart <= 0 || !QueryPerformanceCounter(&cnt)) {
        return 0u;
    }
    return (uint64_t)((cnt.QuadPart * 1000000LL) / freq.QuadPart);
}

static void rvi_wf_vh_emit_stats(const char *json) {
    if (g_vh.eventEmit && json) {
        (void)g_vh.eventEmit("rewindvi:world_freeze_stats", json);
    }
}

static void rvi_wf_vh_log_line(const char *msg) {
    if (g_vh.logLine && msg) g_vh.logLine(msg);
}

static rvi_wf_handle rvi_wf_vh_get_player_ped(void) {
    rvi_wf_handle z = { 0u, 0u };
    if (!g_wf_nat_player_ped) return z;
    g_vh.nativeInit(RVI_NAT_PLAYER_PED_ID);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return z;
    rvi_wf_handle out = { res[0], res[1] };
    return out;
}

static bool rvi_wf_vh_entity_exists(rvi_wf_handle h) {
    if (!g_wf_nat_exists || !rvi_wf_valid_h(h)) return false;
    g_vh.nativeInit(RVI_NAT_DOES_ENTITY_EXIST);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    uint64_t *res = g_vh.nativeCall();
    return res && ((int32_t)res[0] != 0);
}

static bool rvi_wf_vh_get_model(rvi_wf_handle h, uint32_t *out_model) {
    if (!g_wf_nat_model || !out_model) return false;
    g_vh.nativeInit(RVI_NAT_GET_ENTITY_MODEL);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return false;
    *out_model = (uint32_t)res[0];
    return true;
}

static bool rvi_wf_vh_get_coords(rvi_wf_handle h, float *ox, float *oy, float *oz) {
    if (!g_wf_nat_coords) return false;
    g_vh.nativeInit(RVI_NAT_GET_ENTITY_COORDS);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    g_vh.nativePush64(1u);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return false;
    float f[4];
    memcpy(f, res, 16u);
    *ox = f[0]; *oy = f[1]; *oz = f[2];
    return true;
}

static rvi_wf_handle rvi_wf_vh_get_veh_using(rvi_wf_handle ped, bool include_last) {
    rvi_wf_handle z = { 0u, 0u };
    if (!g_wf_nat_veh_using) return z;
    g_vh.nativeInit(RVI_NAT_GET_VEH_PED_IS_USING);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    g_vh.nativePush64(include_last ? 1u : 0u);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return z;
    return (rvi_wf_handle){ res[0], res[1] };
}

static rvi_wf_handle rvi_wf_vh_get_veh_entering(rvi_wf_handle ped) {
    rvi_wf_handle z = { 0u, 0u };
    if (!g_wf_nat_veh_entering) return z;
    g_vh.nativeInit(RVI_NAT_GET_VEH_PED_ENTERING);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    g_vh.nativePush64(0u);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return z;
    return (rvi_wf_handle){ res[0], res[1] };
}

static rvi_wf_handle rvi_wf_vh_get_veh_alt(rvi_wf_handle ped) {
    rvi_wf_handle z = { 0u, 0u };
    if (!g_wf_nat_veh_alt) return z;
    g_vh.nativeInit(RVI_NAT_GET_VEH_PED_ALT);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return z;
    return (rvi_wf_handle){ res[0], res[1] };
}

static bool rvi_wf_vh_is_in_any_veh(rvi_wf_handle ped) {
    if (!g_wf_nat_in_any_veh) return false;
    g_vh.nativeInit(RVI_NAT_IS_PED_IN_ANY_VEH);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    g_vh.nativePush64(0u);
    g_vh.nativePush64(0u);
    g_vh.nativePush64(0u);
    uint64_t *res = g_vh.nativeCall();
    return res && ((int32_t)res[0] != 0);
}

static bool rvi_wf_vh_is_exiting_trans(rvi_wf_handle ped, rvi_wf_handle veh) {
    if (!g_wf_nat_exiting_trans) return false;
    g_vh.nativeInit(RVI_NAT_IS_PED_EXITING_TRANS);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    g_vh.nativePush64(veh.a);
    g_vh.nativePush64(veh.b);
    uint64_t *res = g_vh.nativeCall();
    return res && ((int32_t)res[0] != 0);
}

static bool rvi_wf_vh_is_entering_trans(rvi_wf_handle ped, rvi_wf_handle veh) {
    if (!g_wf_nat_entering_trans) return false;
    g_vh.nativeInit(RVI_NAT_IS_PED_ENTERING_TRANS);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    g_vh.nativePush64(veh.a);
    g_vh.nativePush64(veh.b);
    g_vh.nativePush64(0u);
    uint64_t *res = g_vh.nativeCall();
    return res && ((int32_t)res[0] != 0);
}

static bool rvi_wf_vh_is_jumping_out(rvi_wf_handle ped) {
    if (!g_wf_nat_jumping_out) return false;
    g_vh.nativeInit(RVI_NAT_IS_PED_JUMPING_OUT_VEH);
    g_vh.nativePush64(ped.a);
    g_vh.nativePush64(ped.b);
    uint64_t *res = g_vh.nativeCall();
    return res && ((int32_t)res[0] != 0);
}

static bool rvi_wf_vh_get_vel(rvi_wf_handle h, float *ox, float *oy, float *oz) {
    if (!g_wf_nat_get_vel) return false;
    g_vh.nativeInit(RVI_NAT_GET_ENTITY_SPEED_VEC);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    g_vh.nativePush64(0u);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return false;
    float f[4];
    memcpy(f, res, 16u);
    *ox = f[0]; *oy = f[1]; *oz = f[2];
    return true;
}

static bool rvi_wf_vh_get_rotvel(rvi_wf_handle h, float *ox, float *oy, float *oz) {
    if (!g_wf_nat_get_rotvel) return false;
    g_vh.nativeInit(RVI_NAT_GET_ENTITY_ROTVEL);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    uint64_t *res = g_vh.nativeCall();
    if (!res) return false;
    float f[4];
    memcpy(f, res, 16u);
    *ox = f[0]; *oy = f[1]; *oz = f[2];
    return true;
}

static void rvi_wf_vh_set_freeze(rvi_wf_handle h, bool freeze) {
    if (!g_wf_nat_freeze) return;
    g_vh.nativeInit(RVI_NAT_FREEZE_ENTITY_POS);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    g_vh.nativePush64(freeze ? 1u : 0u);
    (void)g_vh.nativeCall();
}

static void rvi_wf_vh_push_v3(float x, float y, float z) {
    float four[4] = { x, y, z, 0.0f };
    uint64_t two[2];
    memcpy(two, four, 16u);
    g_vh.nativePush64(two[0]);
    g_vh.nativePush64(two[1]);
}

static void rvi_wf_vh_set_vel(rvi_wf_handle h, float vx, float vy, float vz) {
    if (!g_wf_nat_set_vel) return;
    g_vh.nativeInit(RVI_NAT_SET_ENTITY_VELOCITY);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    rvi_wf_vh_push_v3(vx, vy, vz);
    (void)g_vh.nativeCall();
}

static void rvi_wf_vh_set_angvel(rvi_wf_handle h, float wx, float wy, float wz) {
    if (!g_wf_nat_set_angvel) return;
    g_vh.nativeInit(RVI_NAT_SET_ENTITY_ANGVEL);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    rvi_wf_vh_push_v3(wx, wy, wz);
    (void)g_vh.nativeCall();
}

static bool rvi_wf_vh_set_hb_bool(bool avail, uint64_t nat, rvi_wf_handle h, bool on) {
    if (!avail) return false;
    g_vh.nativeInit(nat);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    g_vh.nativePush64(on ? 1u : 0u);
    (void)g_vh.nativeCall();
    return true;
}

static bool rvi_wf_vh_set_ent_grav(rvi_wf_handle h, bool on) {
    return rvi_wf_vh_set_hb_bool(g_wf_nat_ent_grav, RVI_NAT_SET_ENTITY_HAS_GRAVITY, h, on);
}

static bool rvi_wf_vh_set_ent_dyn(rvi_wf_handle h, bool on) {
    return rvi_wf_vh_set_hb_bool(g_wf_nat_ent_dyn, RVI_NAT_SET_ENTITY_DYNAMIC, h, on);
}

static bool rvi_wf_vh_set_veh_hb(rvi_wf_handle h, bool on) {
    return rvi_wf_vh_set_hb_bool(g_wf_nat_veh_hb, RVI_NAT_SET_VEH_HANDBRAKE, h, on);
}

static bool rvi_wf_vh_set_veh_grav(rvi_wf_handle h, bool on) {
    return rvi_wf_vh_set_hb_bool(g_wf_nat_veh_grav, RVI_NAT_SET_VEH_GRAVITY, h, on);
}

static void rvi_wf_vh_stop_horn(rvi_wf_handle h) {
    if (!g_wf_nat_stop_horn) return;
    g_vh.nativeInit(RVI_NAT_STOP_VEH_HORN);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    (void)g_vh.nativeCall();
}

static bool rvi_wf_vh_set_ped_ragdoll(rvi_wf_handle h, bool on) {
    return rvi_wf_vh_set_hb_bool(g_wf_nat_can_ragdoll, RVI_NAT_SET_PED_CAN_RAGDOLL, h, on);
}

static bool rvi_wf_vh_set_ped_block_ev(rvi_wf_handle h, bool on) {
    return rvi_wf_vh_set_hb_bool(g_wf_nat_block_events, RVI_NAT_SET_PED_BLOCK_EVENTS, h, on);
}

static bool rvi_wf_vh_set_ped_move_rate(rvi_wf_handle h, float rate) {
    if (!g_wf_nat_move_rate) return false;
    g_vh.nativeInit(RVI_NAT_SET_PED_MOVE_RATE);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    g_vh.nativePush64(rvi_f32_cell(rate));
    (void)g_vh.nativeCall();
    return true;
}

static bool rvi_wf_vh_clear_ped_move_rate(rvi_wf_handle h) {
    if (!g_wf_nat_clear_move_rate) return false;
    g_vh.nativeInit(RVI_NAT_CLEAR_PED_MOVE_RATE);
    g_vh.nativePush64(h.a);
    g_vh.nativePush64(h.b);
    (void)g_vh.nativeCall();
    return true;
}

static void rvi_wf_vh_call_f32(bool avail, uint64_t nat, float v) {
    if (!avail) return;
    g_vh.nativeInit(nat);
    g_vh.nativePush64(rvi_f32_cell(v));
    (void)g_vh.nativeCall();
}

static void rvi_wf_vh_call_bool(bool avail, uint64_t nat, bool v) {
    if (!avail) return;
    g_vh.nativeInit(nat);
    g_vh.nativePush64(v ? 1u : 0u);
    (void)g_vh.nativeCall();
}

static void rvi_wf_vh_call_void(bool avail, uint64_t nat) {
    if (!avail) return;
    g_vh.nativeInit(nat);
    (void)g_vh.nativeCall();
}

static void rvi_wf_vh_apply_density_frame(void) {
    rvi_wf_vh_call_f32(g_wf_nat_dens_veh, RVI_NAT_SET_VEH_DENS_FRAME, 0.0f);
    rvi_wf_vh_call_f32(g_wf_nat_dens_rveh, RVI_NAT_SET_RND_VEH_DENS_FRAME, 0.0f);
    rvi_wf_vh_call_f32(g_wf_nat_dens_park, RVI_NAT_SET_PRK_VEH_DENS_FRAME, 0.0f);
    rvi_wf_vh_call_f32(g_wf_nat_dens_ped, RVI_NAT_SET_PED_DENS_FRAME, 0.0f);
    rvi_wf_vh_call_f32(g_wf_nat_dens_scn, RVI_NAT_SET_SCN_PED_DENS_FRAME, 0.0f);
    rvi_wf_vh_call_bool(g_wf_nat_no_trains, RVI_NAT_DISABLE_TRAINS_FRAME, true);
}

static void rvi_wf_vh_set_density_toggles(bool frozen) {
    rvi_wf_vh_call_bool(g_wf_nat_rnd_boats, RVI_NAT_SET_RANDOM_BOATS, !frozen);
    rvi_wf_vh_call_bool(g_wf_nat_rnd_cops, RVI_NAT_SET_RANDOM_COPS, !frozen);
}

static void rvi_wf_vh_apply_ai_events_frame(void) {
    rvi_wf_vh_call_bool(g_wf_nat_block_amb, RVI_NAT_BLOCK_AMB_PEDS_FRAME, true);
    rvi_wf_vh_call_void(g_wf_nat_sup_shock, RVI_NAT_SUPPRESS_SHOCKING);
    rvi_wf_vh_call_void(g_wf_nat_sup_agit, RVI_NAT_SUPPRESS_AGITATION);
}

static void rvi_wf_vh_set_walla(bool frozen) {
    if (frozen) {
        if (!g_wf_nat_set_walla) return;
        g_vh.nativeInit(RVI_NAT_SET_PED_WALLA_DENSITY);
        g_vh.nativePush64(rvi_f32_cell(0.0f));
        g_vh.nativePush64(rvi_f32_cell(0.0f));
        (void)g_vh.nativeCall();
    } else if (g_wf_nat_rst_walla) {
        rvi_wf_vh_call_void(true, RVI_NAT_RESET_PED_WALLA_DENS);
    } else if (g_wf_nat_set_walla) {
        g_vh.nativeInit(RVI_NAT_SET_PED_WALLA_DENSITY);
        g_vh.nativePush64(rvi_f32_cell(1.0f));
        g_vh.nativePush64(rvi_f32_cell(1.0f));
        (void)g_vh.nativeCall();
    }
}

static void rvi_wf_vh_set_weather_frozen(bool frozen) {
    rvi_wf_vh_call_bool(g_wf_nat_weather_frz, RVI_NAT_SET_WEATHER_FROZEN, frozen);
}

static void rvi_wf_vh_set_ptfx_disabled(bool frozen) {
    rvi_wf_vh_call_bool(g_wf_nat_water_ptfx, RVI_NAT_DISABLE_WATER_PTFX, frozen);
    rvi_wf_vh_call_bool(g_wf_nat_down_ptfx, RVI_NAT_DISABLE_DOWNWASH_PTFX, frozen);
}

static int rvi_wf_vh_get_i32(uint64_t nat, bool *ok) {
    g_vh.nativeInit(nat);
    uint64_t *res = g_vh.nativeCall();
    if (!res) { *ok = false; return 0; }
    *ok = true;
    return (int)(int32_t)res[0];
}

static bool rvi_wf_vh_save_clock(int *hh, int *mm, int *ss, int *dd, int *mo, int *yy, int *ms_per_min) {
    if (!g_wf_nat_clk_hh || !g_wf_nat_clk_mm || !g_wf_nat_clk_ss) return false;
    bool ok1 = false, ok2 = false, ok3 = false;
    *hh = rvi_wf_vh_get_i32(RVI_NAT_GET_CLOCK_HOURS, &ok1);
    *mm = rvi_wf_vh_get_i32(RVI_NAT_GET_CLOCK_MINUTES, &ok2);
    *ss = rvi_wf_vh_get_i32(RVI_NAT_GET_CLOCK_SECONDS, &ok3);
    if (!ok1 || !ok2 || !ok3) return false;
    *dd = 1; *mo = 0; *yy = 2026; *ms_per_min = 0;
    if (g_wf_nat_clk_dd && g_wf_nat_clk_mo && g_wf_nat_clk_yy) {
        bool d1 = false, d2 = false, d3 = false;
        int d = rvi_wf_vh_get_i32(RVI_NAT_GET_CLOCK_DAY, &d1);
        int m = rvi_wf_vh_get_i32(RVI_NAT_GET_CLOCK_MONTH, &d2);
        int y = rvi_wf_vh_get_i32(RVI_NAT_GET_CLOCK_YEAR, &d3);
        if (d1 && d2 && d3) { *dd = d; *mo = m; *yy = y; }
    }
    if (g_wf_nat_get_mspm) {
        bool mok = false;
        int ms = rvi_wf_vh_get_i32(RVI_NAT_GET_MS_PER_GAME_MIN, &mok);
        if (mok && ms > 0) *ms_per_min = ms;
    }
    return true;
}

static void rvi_wf_vh_apply_clock_pause(bool pause, int ms_per_min) {
    if (g_wf_nat_pause_clk) {
        g_vh.nativeInit(RVI_NAT_PAUSE_CLOCK);
        g_vh.nativePush64(pause ? 1u : 0u);
        g_vh.nativePush64(0u);
        (void)g_vh.nativeCall();
    }
    if (pause && g_wf_nat_set_mspm && ms_per_min > 0) {
        g_vh.nativeInit(RVI_NAT_SET_MS_PER_GAME_MIN);
        g_vh.nativePush64((uint64_t)(uint32_t)ms_per_min);
        (void)g_vh.nativeCall();
    }
}

static void rvi_wf_vh_pin_clock(int hh, int mm, int ss, int dd, int mo, int yy) {
    if (g_wf_nat_set_clk_t) {
        g_vh.nativeInit(RVI_NAT_SET_CLOCK_TIME);
        g_vh.nativePush64((uint64_t)(uint32_t)hh);
        g_vh.nativePush64((uint64_t)(uint32_t)mm);
        g_vh.nativePush64((uint64_t)(uint32_t)ss);
        g_vh.nativePush64(0u);
        (void)g_vh.nativeCall();
    }
    if (g_wf_nat_set_clk_d) {
        g_vh.nativeInit(RVI_NAT_SET_CLOCK_DATE);
        g_vh.nativePush64((uint64_t)(uint32_t)dd);
        g_vh.nativePush64((uint64_t)(uint32_t)mo);
        g_vh.nativePush64((uint64_t)(uint32_t)yy);
        (void)g_vh.nativeCall();
    }
}

static void rvi_wf_vh_restore_ms_per_min(int saved_ms_per_min) {
    if (saved_ms_per_min > 0 && g_wf_nat_set_mspm) {
        g_vh.nativeInit(RVI_NAT_SET_MS_PER_GAME_MIN);
        g_vh.nativePush64((uint64_t)(uint32_t)saved_ms_per_min);
        (void)g_vh.nativeCall();
    } else if (g_wf_nat_rst_mspm) {
        rvi_wf_vh_call_void(true, RVI_NAT_RESET_MS_PER_GAME_MIN);
    }
}

static const rvi_wf_ops RVI_WF_VH_OPS = {
    rvi_wf_vh_has_pool_api,
    rvi_wf_vh_world_get_all,
    rvi_wf_vh_now_us,
    rvi_wf_vh_emit_stats,
    rvi_wf_vh_log_line,
    rvi_wf_vh_get_player_ped,
    rvi_wf_vh_entity_exists,
    rvi_wf_vh_get_model,
    rvi_wf_vh_get_coords,
    rvi_wf_vh_get_veh_using,
    rvi_wf_vh_get_veh_entering,
    rvi_wf_vh_get_veh_alt,
    rvi_wf_vh_is_in_any_veh,
    rvi_wf_vh_is_exiting_trans,
    rvi_wf_vh_is_entering_trans,
    rvi_wf_vh_is_jumping_out,
    rvi_wf_vh_get_vel,
    rvi_wf_vh_get_rotvel,
    rvi_wf_vh_set_freeze,
    rvi_wf_vh_set_vel,
    rvi_wf_vh_set_angvel,
    rvi_wf_vh_set_ent_grav,
    rvi_wf_vh_set_ent_dyn,
    rvi_wf_vh_set_veh_hb,
    rvi_wf_vh_set_veh_grav,
    rvi_wf_vh_stop_horn,
    rvi_wf_vh_set_ped_ragdoll,
    rvi_wf_vh_set_ped_block_ev,
    rvi_wf_vh_set_ped_move_rate,
    rvi_wf_vh_clear_ped_move_rate,
    rvi_wf_vh_apply_density_frame,
    rvi_wf_vh_set_density_toggles,
    rvi_wf_vh_apply_ai_events_frame,
    rvi_wf_vh_set_walla,
    rvi_wf_vh_set_weather_frozen,
    rvi_wf_vh_set_ptfx_disabled,
    rvi_wf_vh_save_clock,
    rvi_wf_vh_apply_clock_pause,
    rvi_wf_vh_pin_clock,
    rvi_wf_vh_restore_ms_per_min
};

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
    (void)rvi_load_proc(vh, "blockGameInput", &api.blockGameInput);
    (void)rvi_load_proc(vh, "blockGameKey", &api.blockGameKey);
    (void)rvi_load_proc(vh, "nativeExists", &api.nativeExists);
    (void)rvi_load_proc(vh, "nativeInit", &api.nativeInit);
    (void)rvi_load_proc(vh, "nativePush64", &api.nativePush64);
    (void)rvi_load_proc(vh, "nativeCall", &api.nativeCall);
    (void)rvi_load_proc(vh, "worldGetAll", &api.worldGetAll);
    (void)rvi_load_proc(vh, "menuPageAdd", &api.menuPageAdd);
    (void)rvi_load_proc(vh, "menuItemAdd", &api.menuItemAdd);
    (void)rvi_load_proc(vh, "menuItemSet", &api.menuItemSet);
    (void)rvi_load_proc(vh, "menuPageOpen", &api.menuPageOpen);
    g_vh = api;
    return true;
}

static void rvi_get_vm_ops(rvi_vm_ops *out) {
    out->menuPageAdd  = g_vh.menuPageAdd;
    out->menuItemAdd  = g_vh.menuItemAdd;
    out->menuItemSet  = g_vh.menuItemSet;
    out->menuPageOpen = g_vh.menuPageOpen;
    out->eventEmit    = g_vh.eventEmit;
}

static void rvi_on_vm_item_cb(int page, int item, int value, void *ctx) {
    (void)item;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0) {
        rvi_vm_ops ops;
        rvi_get_vm_ops(&ops);
        rvi_lock_io();
        (void)rvi_vm_handle_callback(&ops, &g_vm_state, page, value, ctx, g_vm_evt, sizeof(g_vm_evt));
        rvi_unlock_io();
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_on_menu_sync(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0 && json) {
        rvi_vm_ops ops;
        rvi_get_vm_ops(&ops);
        rvi_lock_io();
        (void)rvi_vm_apply_sync_json(json, &ops, &g_vm_state, NULL);
        rvi_unlock_io();
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_on_menu_open(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0) {
        rvi_vm_ops ops;
        rvi_get_vm_ops(&ops);
        rvi_lock_io();
        (void)rvi_vm_open_page_by_json(&ops, &g_vm_state, json);
        rvi_unlock_io();
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_on_telemetry(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0 && json) {
        rvi_telem_packet pkt;
        if (rvi_json_parse_telemetry(json, &pkt)) {
            uint64_t now_ms = (uint64_t)GetTickCount64();
            rvi_lock_io();
            rvi_telem_apply_packet(&g_rwvi_telem, &pkt, now_ms, rvi_current_bridge_flags(), rvi_bridge_static_rss_kb());
            rvi_unlock_io();
        }
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_on_world_freeze(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0 && json) {
        rvi_wf_req req;
        if (rvi_json_parse_world_freeze(json, &req)) {
            uint64_t now_ms = (uint64_t)GetTickCount64();
            rvi_lock_io();
            g_wf_pending_req = req;
            g_wf_live_hb_ms = req.active ? now_ms : 0u;
            if (req.active && g_wf_state.active) {
                g_wf_state.last_hb_ms = now_ms;
            }
            InterlockedExchange(&g_wf_cmd_pending, 1);
            rvi_unlock_io();
        }
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_unsubscribe_all(void) {
    if (!g_vh.eventUnsubscribe) {
        return;
    }
    LONG id;
    if ((id = InterlockedExchange(&g_sub_load, 0)) > 0)       (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_save, 0)) > 0)       (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_menu_lock, 0)) > 0)  (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_world_scan, 0)) > 0) (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_menu_sync, 0)) > 0)  (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_menu_open, 0)) > 0)  (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_telem, 0)) > 0)      (void)g_vh.eventUnsubscribe((int)id);
    if ((id = InterlockedExchange(&g_sub_wf, 0)) > 0)         (void)g_vh.eventUnsubscribe((int)id);
}

static void rvi_emit_menu_lock_ready(void) {
    if (!g_vh.eventEmit) {
        return;
    }
    bool has_fg = (g_vh.blockGameInput != NULL) || (g_vh.blockGameKey != NULL) ||
                  (g_vh.nativeInit != NULL && g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
    bool has_ws = (g_vh.worldGetAll != NULL && g_vh.nativeInit != NULL &&
                   g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
    bool has_vm_page = (g_ui_mode == RVI_UI_MODE_VICEMENU) && (g_vm_state.page_id > 0);
    char msg[240];
    if (!rvi_format_menu_lock_ready(has_fg, g_vh.blockGameInput != NULL, g_vh.blockGameKey != NULL,
                                    has_ws, has_vm_page, msg, sizeof(msg))) {
        return;
    }
    (void)g_vh.eventEmit("rewindvi:menu_lock_ready", msg);
}

static void rvi_on_menu_lock(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0 && json) {
        bool open_val = false;
        int menu_vk = 0;
        if (rvi_json_parse_menu_lock(json, &open_val, &menu_vk)) {
            uint64_t now_ms = (uint64_t)GetTickCount64();
            rvi_lock_io();
            if (open_val) {
                g_menu_lock_hb_ms = now_ms;
                g_menu_lock_vk = menu_vk;
                InterlockedExchange(&g_menu_lock_on, 1);
            } else {
                g_menu_lock_hb_ms = 0u;
                g_menu_lock_vk = 0;
                InterlockedExchange(&g_menu_lock_on, 0);
            }
            rvi_unlock_io();
        }
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_on_world_scan(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;
    InterlockedIncrement(&g_inflight);
    if (InterlockedCompareExchange(&g_stopping, 0, 0) == 0 && json) {
        rvi_world_scan_req req;
        if (rvi_json_parse_world_scan(json, &req)) {
            rvi_lock_io();
            g_world_req = req;
            InterlockedExchange(&g_world_scan_pending, 1);
            rvi_unlock_io();
        }
    }
    InterlockedDecrement(&g_inflight);
}

static void rvi_probe_lock_natives_once(void) {
    if (g_lock_natives_probed) {
        return;
    }
    g_lock_natives_probed = true;
    bool have_call = (g_vh.nativeInit != NULL && g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL);
    if (have_call && g_vh.nativeExists) {
        g_has_disable_all  = (g_vh.nativeExists(RVI_NAT_DISABLE_ALL_CTRL) != FALSE);
        g_has_disable_ctrl = (g_vh.nativeExists(RVI_NAT_DISABLE_CTRL) != FALSE);
        g_has_enable_ctrl  = (g_vh.nativeExists(RVI_NAT_ENABLE_CTRL) != FALSE);
    } else if (have_call) {
        g_has_disable_all  = true;
        g_has_disable_ctrl = true;
        g_has_enable_ctrl  = true;
    }
    if (g_vh.logLine) {
        char msg[160];
        size_t pos = 0u;
        msg[0] = '\0';
        if (rvi_buf_append_cstr(msg, sizeof(msg), &pos, "[RewindVI_INI] menu lock ready (bg_in=") &&
            rvi_buf_append_char(msg, sizeof(msg), &pos, g_vh.blockGameInput ? '1' : '0') &&
            rvi_buf_append_cstr(msg, sizeof(msg), &pos, " bg_key=") &&
            rvi_buf_append_char(msg, sizeof(msg), &pos, g_vh.blockGameKey ? '1' : '0') &&
            rvi_buf_append_cstr(msg, sizeof(msg), &pos, " all=") &&
            rvi_buf_append_char(msg, sizeof(msg), &pos, g_has_disable_all ? '1' : '0') &&
            rvi_buf_append_cstr(msg, sizeof(msg), &pos, " dis=") &&
            rvi_buf_append_char(msg, sizeof(msg), &pos, g_has_disable_ctrl ? '1' : '0') &&
            rvi_buf_append_cstr(msg, sizeof(msg), &pos, " en=") &&
            rvi_buf_append_char(msg, sizeof(msg), &pos, g_has_enable_ctrl ? '1' : '0') &&
            rvi_buf_append_char(msg, sizeof(msg), &pos, ')')) {
            g_vh.logLine(msg);
        }
    }
}

static void rvi_menu_lock_tick(void) {
    if (InterlockedCompareExchange(&g_menu_lock_on, 0, 0) == 0) {
        return;
    }
    uint64_t now_ms = (uint64_t)GetTickCount64();
    bool active = false;
    bool expired = false;
    int menu_vk = 0;

    rvi_lock_io();
    LONG flag = InterlockedCompareExchange(&g_menu_lock_on, 0, 0);
    if (flag != 0) {
        if (rvi_is_menu_lock_active(flag, g_menu_lock_hb_ms, now_ms, RVI_MENU_LOCK_TIMEOUT_MS)) {
            active = true;
            menu_vk = g_menu_lock_vk;
        } else {
            g_menu_lock_hb_ms = 0u;
            g_menu_lock_vk = 0;
            InterlockedExchange(&g_menu_lock_on, 0);
            expired = true;
        }
    }
    rvi_unlock_io();

    if (expired) {
        if (g_vh.logLine) {
            g_vh.logLine("[RewindVI_INI] menu lock watchdog expired -> released");
        }
        return;
    }
    if (!active) {
        return;
    }

    rvi_probe_lock_natives_once();

    /* Layer 1: ViceHook frame input blocking (deterministic on 100% of frames, independent of natives). */
    if (g_vh.blockGameInput) {
        g_vh.blockGameInput(RVI_VH_BLOCK_PAD_NAV | RVI_VH_BLOCK_MOUSE);
    }
    if (g_vh.blockGameKey) {
        for (int vk = 0x08; vk <= 0xFE; ++vk) {
            if (rvi_should_block_vk(vk, menu_vk)) {
                g_vh.blockGameKey(vk);
            }
        }
    }

    /* Layer 2: PAD:: natives on the exact game script frame (belt-and-suspenders). */
    if (g_has_disable_all) {
        g_vh.nativeInit(RVI_NAT_DISABLE_ALL_CTRL);
        g_vh.nativePush64(0u);
        (void)g_vh.nativeCall();
        g_vh.nativeInit(RVI_NAT_DISABLE_ALL_CTRL);
        g_vh.nativePush64(2u);
        (void)g_vh.nativeCall();
    }
    if (g_has_disable_ctrl) {
        int lim = (g_has_disable_all && g_vh.blockGameInput != NULL) ? RVI_MENU_BLOCKED_FE_COUNT : RVI_MENU_BLOCKED_PLAYER_COUNT;
        for (int i = 0; i < lim; ++i) {
            g_vh.nativeInit(RVI_NAT_DISABLE_CTRL);
            g_vh.nativePush64(0u);
            g_vh.nativePush64((uint64_t)RVI_MENU_BLOCKED_PLAYER_CTRL[i].hash);
            g_vh.nativePush64((uint64_t)RVI_MENU_BLOCKED_PLAYER_CTRL[i].disable_related);
            (void)g_vh.nativeCall();
        }
        for (int i = 0; i < RVI_MENU_BLOCKED_FE_COUNT; ++i) {
            g_vh.nativeInit(RVI_NAT_DISABLE_CTRL);
            g_vh.nativePush64(2u);
            g_vh.nativePush64((uint64_t)RVI_MENU_BLOCKED_PLAYER_CTRL[i].hash);
            g_vh.nativePush64(1u);
            (void)g_vh.nativeCall();
        }
    }
    if (g_has_enable_ctrl) {
        for (int i = 0; i < RVI_MENU_ALLOWED_COUNT; ++i) {
            g_vh.nativeInit(RVI_NAT_ENABLE_CTRL);
            g_vh.nativePush64(0u);
            g_vh.nativePush64((uint64_t)RVI_MENU_ALLOWED_CTRL[i]);
            g_vh.nativePush64(1u);
            (void)g_vh.nativeCall();
        }
    }
}

static bool rvi_append_cand_array(char *dst, size_t dst_cap, size_t *io_pos, const rvi_world_cand *arr, int count) {
    if (!rvi_buf_append_char(dst, dst_cap, io_pos, '[')) return false;
    for (int i = 0; i < count; ++i) {
        if (i > 0 && !rvi_buf_append_char(dst, dst_cap, io_pos, ',')) return false;
        char hex[33];
        rvi_encode_entity_hex(arr[i].bytes, hex);
        if (!rvi_buf_append_char(dst, dst_cap, io_pos, '"')) return false;
        if (!rvi_buf_append_bytes(dst, dst_cap, io_pos, hex, 32u)) return false;
        if (!rvi_buf_append_char(dst, dst_cap, io_pos, '"')) return false;
    }
    return rvi_buf_append_char(dst, dst_cap, io_pos, ']');
}

static int rvi_scan_pool_kind(int kind, const rvi_world_scan_req *req, int max_out, rvi_world_cand *out_arr) {
    if (max_out <= 0) {
        return 0;
    }
    int n = g_vh.worldGetAll(kind, g_world_raw, RVI_WORLD_RAW_CAP);
    if (n <= 0) {
        return 0;
    }
    if (n > RVI_WORLD_RAW_CAP) {
        n = RVI_WORLD_RAW_CAP;
    }
    float r2 = req->radius * req->radius;
    int top_count = 0;
    for (int i = 0; i < n; ++i) {
        VhEntity e = g_world_raw[i];
        if (e.a == 0u && e.b == 0u) {
            continue;
        }
        g_vh.nativeInit(RVI_NAT_GET_ENTITY_COORDS);
        g_vh.nativePush64(e.a);
        g_vh.nativePush64(e.b);
        g_vh.nativePush64(1u);
        uint64_t *res = g_vh.nativeCall();
        if (!res) {
            continue;
        }
        float xy[2];
        float z = 0.0f;
        memcpy(xy, &res[0], sizeof(xy));
        memcpy(&z, &res[1], sizeof(z));
        if (!rvi_is_finite_coord(xy[0]) || !rvi_is_finite_coord(xy[1]) || !rvi_is_finite_coord(z)) {
            continue;
        }
        float dx = xy[0] - req->px;
        float dy = xy[1] - req->py;
        float dz = z - req->pz;
        float d2 = dx * dx + dy * dy + dz * dz;
        if (d2 == d2 && d2 <= r2) {
            uint8_t raw[16];
            memcpy(raw, &e, 16u);
            rvi_topk_insert(out_arr, &top_count, max_out, raw, d2);
        }
    }
    return top_count;
}

static void rvi_process_world_scan_if_pending(void) {
    if (InterlockedExchange(&g_world_scan_pending, 0) == 0 || !g_vh.eventEmit) {
        return;
    }
    rvi_world_scan_req req;
    rvi_lock_io();
    req = g_world_req;
    rvi_unlock_io();

    bool have_api = (g_vh.worldGetAll != NULL && g_vh.nativeInit != NULL &&
                     g_vh.nativePush64 != NULL && g_vh.nativeCall != NULL &&
                     (!g_vh.nativeExists || g_vh.nativeExists(RVI_NAT_GET_ENTITY_COORDS) != FALSE));
    size_t pos = 0u;
    g_world_evt[0] = '\0';
    if (!have_api) {
        if (rvi_buf_append_cstr(g_world_evt, sizeof(g_world_evt), &pos, "{\"ok\":false,\"seq\":") &&
            rvi_buf_append_u32_dec(g_world_evt, sizeof(g_world_evt), &pos, req.seq) &&
            rvi_buf_append_cstr(g_world_evt, sizeof(g_world_evt), &pos, ",\"err\":\"no_world_api\"}")) {
            (void)g_vh.eventEmit("rewindvi:world_entities", g_world_evt);
        }
        return;
    }

    int veh_n = rvi_scan_pool_kind(RVI_VH_WORLD_VEHICLES, &req, req.max_veh, g_world_top_veh);
    int ped_n = rvi_scan_pool_kind(RVI_VH_WORLD_PEDS, &req, req.max_ped, g_world_top_ped);
    int obj_n = (req.max_obj > 0) ? rvi_scan_pool_kind(RVI_VH_WORLD_OBJECTS, &req, req.max_obj, g_world_top_obj) : 0;

    if (rvi_buf_append_cstr(g_world_evt, sizeof(g_world_evt), &pos, "{\"ok\":true,\"seq\":") &&
        rvi_buf_append_u32_dec(g_world_evt, sizeof(g_world_evt), &pos, req.seq) &&
        rvi_buf_append_cstr(g_world_evt, sizeof(g_world_evt), &pos, ",\"veh\":") &&
        rvi_append_cand_array(g_world_evt, sizeof(g_world_evt), &pos, g_world_top_veh, veh_n) &&
        rvi_buf_append_cstr(g_world_evt, sizeof(g_world_evt), &pos, ",\"ped\":") &&
        rvi_append_cand_array(g_world_evt, sizeof(g_world_evt), &pos, g_world_top_ped, ped_n) &&
        rvi_buf_append_cstr(g_world_evt, sizeof(g_world_evt), &pos, ",\"obj\":") &&
        rvi_append_cand_array(g_world_evt, sizeof(g_world_evt), &pos, g_world_top_obj, obj_n) &&
        rvi_buf_append_char(g_world_evt, sizeof(g_world_evt), &pos, '}')) {
        (void)g_vh.eventEmit("rewindvi:world_entities", g_world_evt);
    }
}

static void rvi_wf_process_and_tick(void) {
    bool has_cmd = (InterlockedExchange(&g_wf_cmd_pending, 0) != 0);
    if (!has_cmd && !g_wf_state.active) {
        return;
    }
    uint64_t now_ms = (uint64_t)GetTickCount64();
    rvi_probe_wf_natives_once();
    rvi_lock_io();
    if (has_cmd) {
        rvi_wf_req req = g_wf_pending_req;
        uint64_t hb_ms = req.active ? (g_wf_live_hb_ms ? g_wf_live_hb_ms : now_ms) : now_ms;
        rvi_wf_apply_cmd(&RVI_WF_VH_OPS, &g_wf_state, &req, hb_ms);
    }
    rvi_wf_tick(&RVI_WF_VH_OPS, &g_wf_state, now_ms);
    rvi_unlock_io();
}

static void rvi_on_ini_load(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)json;
    (void)ctx;

    InterlockedIncrement(&g_inflight);
    if (!g_vh.eventEmit || InterlockedCompareExchange(&g_stopping, 0, 0) != 0) {
        InterlockedDecrement(&g_inflight);
        return;
    }

    rvi_emit_menu_lock_ready();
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
        InterlockedDecrement(&g_inflight);
        return;
    }

    if (!exists) {
        (void)g_vh.eventEmit("rewindvi:ini_loaded", "{\"ok\":true,\"exists\":false,\"ini\":\"\"}");
        rvi_unlock_io();
        InterlockedDecrement(&g_inflight);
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
        InterlockedDecrement(&g_inflight);
        return;
    }

    (void)g_vh.eventEmit("rewindvi:ini_loaded", g_evt_buf);
    rvi_unlock_io();
    InterlockedDecrement(&g_inflight);
}

static void rvi_on_ini_save(const char *name, const char *json, void *ctx) {
    (void)name;
    (void)ctx;

    InterlockedIncrement(&g_inflight);
    if (!g_vh.eventEmit || InterlockedCompareExchange(&g_stopping, 0, 0) != 0) {
        InterlockedDecrement(&g_inflight);
        return;
    }

    if (!json) {
        (void)g_vh.eventEmit("rewindvi:ini_saved", "{\"ok\":false,\"err\":\"bad_json\"}");
        InterlockedDecrement(&g_inflight);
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
        InterlockedDecrement(&g_inflight);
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
        InterlockedDecrement(&g_inflight);
        return;
    }

    rvi_log_fallback_once(method);
    (void)g_vh.eventEmit("rewindvi:ini_saved", "{\"ok\":true}");
    rvi_unlock_io();
    InterlockedDecrement(&g_inflight);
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
    if (InterlockedCompareExchange(&g_sub_menu_lock, 0, 0) == 0) {
        int id = g_vh.eventSubscribe(g_hMod, "rewindvi:menu_lock", rvi_on_menu_lock, NULL);
        if (id > 0) {
            if (InterlockedCompareExchange(&g_sub_menu_lock, (LONG)id, 0) != 0) {
                (void)g_vh.eventUnsubscribe(id);
            }
        }
    }
    if (InterlockedCompareExchange(&g_sub_world_scan, 0, 0) == 0) {
        int id = g_vh.eventSubscribe(g_hMod, "rewindvi:world_scan", rvi_on_world_scan, NULL);
        if (id > 0) {
            if (InterlockedCompareExchange(&g_sub_world_scan, (LONG)id, 0) != 0) {
                (void)g_vh.eventUnsubscribe(id);
            }
        }
    }
    if (rvi_vm_should_subscribe_events(g_ui_mode, &g_vm_state)) {
        if (InterlockedCompareExchange(&g_sub_menu_sync, 0, 0) == 0) {
            int id = g_vh.eventSubscribe(g_hMod, "rewindvi:menu_sync", rvi_on_menu_sync, NULL);
            if (id > 0) {
                if (InterlockedCompareExchange(&g_sub_menu_sync, (LONG)id, 0) != 0) {
                    (void)g_vh.eventUnsubscribe(id);
                }
            }
        }
        if (InterlockedCompareExchange(&g_sub_menu_open, 0, 0) == 0) {
            int id = g_vh.eventSubscribe(g_hMod, "rewindvi:menu_open", rvi_on_menu_open, NULL);
            if (id > 0) {
                if (InterlockedCompareExchange(&g_sub_menu_open, (LONG)id, 0) != 0) {
                    (void)g_vh.eventUnsubscribe(id);
                }
            }
        }
    }
    if (InterlockedCompareExchange(&g_sub_telem, 0, 0) == 0) {
        int id = g_vh.eventSubscribe(g_hMod, "rewindvi:telemetry", rvi_on_telemetry, NULL);
        if (id > 0) {
            if (InterlockedCompareExchange(&g_sub_telem, (LONG)id, 0) != 0) {
                (void)g_vh.eventUnsubscribe(id);
            }
        }
    }
    if (InterlockedCompareExchange(&g_sub_wf, 0, 0) == 0) {
        int id = g_vh.eventSubscribe(g_hMod, "rewindvi:world_freeze", rvi_on_world_freeze, NULL);
        if (id > 0) {
            if (InterlockedCompareExchange(&g_sub_wf, (LONG)id, 0) != 0) {
                (void)g_vh.eventUnsubscribe(id);
            }
        }
    }
}

static void rvi_on_unload(void) {
    InterlockedIncrement(&g_inflight);
    InterlockedExchange(&g_stopping, 1);
    InterlockedExchange(&g_menu_lock_on, 0);
    InterlockedExchange(&g_world_scan_pending, 0);
    InterlockedExchange(&g_wf_cmd_pending, 0);
    rvi_unsubscribe_all();
    if (g_wf_state.active) {
        rvi_probe_wf_natives_once();
        rvi_lock_io();
        if (g_wf_state.active) {
            rvi_wf_release(&RVI_WF_VH_OPS, &g_wf_state, false, false, "unload", (uint64_t)GetTickCount64());
        }
        rvi_unlock_io();
    }
    rvi_vm_state_reset(&g_vm_state);
    InterlockedDecrement(&g_inflight);
}

static void rvi_script_main(void) {
    if (InterlockedCompareExchange(&g_stopping, 0, 0) != 0) {
        return;
    }

    InterlockedIncrement(&g_inflight);
    rvi_lock_io();
    {
        rvi_wf_state_reset(&g_wf_state);
        size_t ini_len = 0u;
        bool exists = false;
        const char *err = NULL;
        DWORD win32_err = 0u;
        rvi_vm_seed seed;
        bool has_ini = (rvi_read_ini_file_ex(g_ini_path, g_ini_buf, sizeof(g_ini_buf), &ini_len, &exists, &err, &win32_err) && exists);
        if (has_ini) {
            g_ui_mode = rvi_parse_ui_mode(g_ini_buf, ini_len);
            rvi_vm_seed_from_ini_full(g_ini_buf, ini_len, &seed);
        } else {
            g_ui_mode = RVI_UI_MODE_VICEMENU;
            rvi_vm_seed_from_ini_full(NULL, 0u, &seed);
        }
        rvi_vm_ops ops;
        rvi_get_vm_ops(&ops);
        bool vm_ok = rvi_vm_register_page_seeded(g_hMod, g_ui_mode, &ops, &g_vm_state, rvi_on_vm_item_cb, &seed);
        rvi_telem_init(&g_rwvi_telem, (uint64_t)GetTickCount64(), rvi_current_bridge_flags(), rvi_bridge_static_rss_kb());
        if (g_vh.logLine) {
            if (g_ui_mode == RVI_UI_MODE_NATIVE) {
                g_vh.logLine("[RewindVI_INI] ui_mode=native (ViceMenu page skipped)");
            } else if (vm_ok) {
                g_vh.logLine("[RewindVI_INI] ui_mode=vicemenu (ViceMenu page registered)");
            } else {
                g_vh.logLine("[RewindVI_INI] ui_mode=vicemenu (menu exports unavailable, page skipped)");
            }
        }
    }
    rvi_unlock_io();

    rvi_subscribe_all();
    if (g_vh.logLine) {
        g_vh.logLine("[RewindVI_INI] ready (scripts\\RewindVI.ini + frame menu lock + world_freeze v1 + telem v1)");
    }
    if (g_vh.eventEmit) {
        (void)g_vh.eventEmit("rewindvi:ini_ready", "{\"ok\":true,\"path\":\"scripts\\\\RewindVI.ini\"}");
    }
    rvi_emit_menu_lock_ready();

    while (InterlockedCompareExchange(&g_stopping, 0, 0) == 0) {
        rvi_process_world_scan_if_pending();
        rvi_wf_process_and_tick();
        rvi_menu_lock_tick();
        g_vh.scriptWait(0u);
    }

    InterlockedExchange(&g_menu_lock_on, 0);
    InterlockedExchange(&g_world_scan_pending, 0);
    InterlockedExchange(&g_wf_cmd_pending, 0);
    rvi_unsubscribe_all();
    if (g_wf_state.active) {
        rvi_probe_wf_natives_once();
        rvi_lock_io();
        if (g_wf_state.active) {
            rvi_wf_release(&RVI_WF_VH_OPS, &g_wf_state, false, false, "shutdown", (uint64_t)GetTickCount64());
        }
        rvi_unlock_io();
    }
    rvi_vm_state_reset(&g_vm_state);
    InterlockedDecrement(&g_inflight);
}

BOOL WINAPI DllMain(HINSTANCE hMod, DWORD reason, LPVOID lpReserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        wchar_t mod_path[RVI_PATH_CAP];
        g_hMod = hMod;
        DisableThreadLibraryCalls(hMod);

        /* Initialize rwvi_telem_v1 magic at runtime in writable .data so RW scan finds it immediately. */
        rvi_telem_init(&g_rwvi_telem, (uint64_t)GetTickCount64(), 0u, rvi_bridge_static_rss_kb());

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
        InterlockedExchange(&g_menu_lock_on, 0);
        InterlockedExchange(&g_world_scan_pending, 0);
        InterlockedExchange(&g_wf_cmd_pending, 0);
        if (lpReserved == NULL) {
            rvi_unsubscribe_all();
            rvi_vm_state_reset(&g_vm_state);
            if (InterlockedExchange(&g_registered, 0) != 0 && g_vh.scriptUnregister) {
                g_vh.scriptUnregister(g_hMod);
            }
            /* Drain in-flight event/script callbacks before deleting g_io_cs to avoid UAF. */
            for (int wait = 0; wait < 500 && InterlockedCompareExchange(&g_inflight, 0, 0) != 0; ++wait) {
                Sleep(1u);
            }
            if (InterlockedCompareExchange(&g_inflight, 0, 0) == 0 &&
                InterlockedExchange(&g_cs_ready, 0) != 0) {
                DeleteCriticalSection(&g_io_cs);
            }
        }
    }
    return TRUE;
}

#endif /* REWINDVI_BRIDGE_NO_DLLMAIN */
