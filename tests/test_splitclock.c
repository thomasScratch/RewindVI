#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include "../src/bridge/rewindvi_splitclock.h"

#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

/* ---- Exact signatures copied from game_scarlett_master.exe for synthetic PE tests ---- */
static const uint8_t T_SIG_STEP[16] = {
    0x45, 0x84, 0xC9, 0x74, 0x51, 0xC5, 0xFA, 0x10,
    0x1D, 0x73, 0x3E, 0xF3, 0x03, 0x80, 0x3D, 0x6C
};
static const uint8_t T_SIG_UPDATE[19] = {
    0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x70, 0xC5,
    0x78, 0x29, 0x4C, 0x24, 0x60, 0xC5, 0x78, 0x29,
    0x44, 0x24, 0x50
};
static const uint8_t T_SIG_PAUSE_GATE[12] = {
    0x40, 0x8A, 0x3D, 0xC9, 0x7B, 0x99, 0x08, 0x40,
    0x84, 0xFF, 0x75, 0x09
};
static const uint8_t T_SIG_IS_PAUSED[11] = {
    0x80, 0x3D, 0xD1, 0xAB, 0x4C, 0x02, 0x00, 0x0F,
    0x95, 0xC0, 0xC3
};
static const uint8_t T_SIG_E1_READ[6] = {
    0x8A, 0x05, 0xB2, 0x7B, 0x99, 0x08
};
static const uint8_t T_SIG_SYS_LEA[7] = {
    0x48, 0x8D, 0x0D, 0xA9, 0xCF, 0x71, 0x08
};
static const uint8_t T_SIG_CAM_LEA[7] = {
    0x48, 0x8D, 0x0D, 0x36, 0x1B, 0x73, 0x08
};
static const uint8_t T_SIG_CAM_DT[8] = {
    0xC5, 0xFA, 0x11, 0x05, 0xB2, 0x1A, 0x73, 0x08
};
static const uint8_t T_SIG_DIV[10] = {
    0xC5, 0xCA, 0x5E, 0xC0, 0xC5, 0xF8, 0x28, 0x74,
    0x24, 0x30
};
static const uint8_t T_SIG_AUDIO_MIX[10] = {
    0x8A, 0x86, 0xF8, 0xCD, 0x03, 0x00, 0xA8, 0x01,
    0x74, 0x4B
};
static const uint8_t T_SIG_AUDIO_SIL[8] = {
    0x8A, 0x81, 0xF8, 0xCD, 0x03, 0x00, 0x24, 0x01
};
static const uint8_t T_SIG_AUDIO_DRAIN_FN[19] = {
    0x41, 0x57, 0x41, 0x56, 0x56, 0x57, 0x53, 0x48,
    0x83, 0xEC, 0x40, 0x66, 0x83, 0x3D, 0x05, 0x2E,
    0x74, 0x05, 0x00
};
static const uint8_t T_SIG_AUDIO_DRAIN[13] = {
    0x83, 0xC1, 0x03, 0x39, 0xC8, 0x72, 0x75,
    0x48, 0x8B, 0x03, 0x48, 0x85, 0xC0
};
static const uint32_t T_AUDIO_DRAIN_RVAS[RVI_SC_AUDIO_DRAIN_COUNT] = {
    0x043A6BE6u, 0x043A6C9Fu
};
static const uint32_t T_AUDIO_DRAIN_SKIPS[RVI_SC_AUDIO_DRAIN_COUNT] = {
    0x043A6C62u, 0x043A6D1Bu
};
static const uint8_t T_SIG_GET_GAME_TIMER[12] = {
    0x56, 0x48, 0x83, 0xEC, 0x20, 0x83, 0x79, 0x10,
    0x00, 0x48, 0x89, 0xCE
};
static const uint8_t T_SIG_NATIVE_13B[13] = {
    0x56, 0x57, 0x48, 0x83, 0xEC, 0x28, 0x83, 0x79,
    0x10, 0x00, 0x48, 0x89, 0xCE
};
static const uint8_t T_SIG_SCR_TIMER_HLP[12] = {
    0x56, 0x48, 0x83, 0xEC, 0x30, 0xFF, 0xC9, 0x83,
    0xF9, 0x07, 0x77, 0x69
};
static const struct {
    uint32_t       rva;
    uint8_t        sig_len;
    uint8_t        patch_len;
    const uint8_t *sig;
    const char    *name;
    const char    *err_sig;
} T_TID_SPECS[RVI_SC_TID_HOOK_COUNT] = {
    { 0x03E85810u, 12u, 12u, T_SIG_GET_GAME_TIMER, "gt",      "sig_get_game_timer" },
    { 0x03E857D0u, 12u, 12u, T_SIG_GET_GAME_TIMER, "ns",      "sig_ns_clipped"     },
    { 0x03E85740u, 12u, 12u, T_SIG_GET_GAME_TIMER, "ft",      "sig_get_frame_time" },
    { 0x03E87170u, 13u, 13u, T_SIG_NATIVE_13B,     "rwt",     "sig_get_real_world" },
    { 0x04C136E0u, 13u, 13u, T_SIG_NATIVE_13B,     "net_acc", "sig_net_time_acc"   },
    { 0x04C13730u, 13u, 13u, T_SIG_NATIVE_13B,     "net",     "sig_net_time"       },
    { 0x05332A70u, 12u,  5u, T_SIG_SCR_TIMER_HLP,  "scr_tmr", "sig_scr_timer_hlp"  }
};
static const uint8_t T_SIG_GET_GAME_TIMER_TAIL[40] = {
    0x78, 0x14, 0xE8, 0xCD, 0xD6, 0x76, 0xFC, 0x48,
    0x8B, 0x4E, 0x08, 0x48, 0x98, 0x48, 0x89, 0x01,
    0x48, 0x83, 0xC4, 0x20, 0x5E, 0xC3, 0x48, 0x8B,
    0x06, 0x48, 0xB9, 0x13, 0x17, 0x98, 0xB0, 0x98,
    0x09, 0x2C, 0x58, 0x48, 0x89, 0x08, 0xEB, 0xDA
};
static const uint8_t T_SIG_GET_GT_MS[7] = {
    0x8B, 0x05, 0x4A, 0xC0, 0x5C, 0x0A, 0xC3
};
static const uint8_t T_SIG_GET_THREAD_ID[42] = {
    0x65, 0x48, 0x8B, 0x04, 0x25, 0x58, 0x00, 0x00,
    0x00, 0x48, 0x8B, 0x00, 0x48, 0x8B, 0x90, 0x78,
    0x14, 0x00, 0x00, 0x31, 0xC0, 0x48, 0x85, 0xD2,
    0x75, 0x03, 0x89, 0x01, 0xC3, 0x48, 0x8B, 0x42,
    0x08, 0x8B, 0x80, 0x48, 0x03, 0x00, 0x00, 0x89,
    0x01, 0xC3
};
static const struct {
    uint32_t lea_rva, call_rva;
    uint8_t  lea[7];
    uint8_t  call[5];
} T_CALLS[5] = {
    { 0x02226741u, 0x02226759u, {0x48,0x8D,0x0D,0xF8,0x87,0x99,0x08}, {0xE8,0xE2,0xF8,0xFF,0xFF} },
    { 0x02226769u, 0x0222677Du, {0x48,0x8D,0x0D,0xE8,0x3D,0x2D,0x05}, {0xE8,0xBE,0xF8,0xFF,0xFF} },
    { 0x0222678Au, 0x0222679Cu, {0x48,0x8D,0x0D,0xD7,0xCF,0x71,0x08}, {0xE8,0x9F,0xF8,0xFF,0xFF} },
    { 0x022267A1u, 0x022267B3u, {0x48,0x8D,0x0D,0x0C,0x5F,0x34,0x06}, {0xE8,0x88,0xF8,0xFF,0xFF} },
    { 0x022266F3u, 0x0222670Bu, {0x48,0x8D,0x0D,0x16,0x69,0x93,0x08}, {0xE8,0x30,0xF9,0xFF,0xFF} }
};
static const struct {
    uint32_t rva;
    uint8_t  len;
    uint8_t  kind; /* 0=vmovss, 1=mov_eax, 2=mov_imm32 */
    uint8_t  bytes[10];
} T_EFF[16] = {
    { 0x022266ADu,  8u, 0u, {0xC5,0x7A,0x11,0x05,0xCB,0xF4,0xBC,0x04} },
    { 0x03E95835u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x43,0x03,0xF6,0x02} },
    { 0x022593E4u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x94,0xC7,0xB9,0x04} },
    { 0x04C3F1EDu,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x8B,0x69,0x1B,0x02} },
    { 0x00C4A939u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x3F,0xB2,0x1A,0x06} },
    { 0x00F521E7u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x91,0x39,0xEA,0x05} },
    { 0x00F88E79u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0xFF,0xCC,0xE6,0x05} },
    { 0x01D5D70Eu,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x6A,0x84,0x09,0x05} },
    { 0x01F68FDDu,  8u, 0u, {0xC5,0xFA,0x11,0x0D,0x9B,0xCB,0xE8,0x04} },
    { 0x02108EBDu,  8u, 0u, {0xC5,0xFA,0x11,0x05,0xBB,0xCC,0xCE,0x04} },
    { 0x022594A4u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0xD4,0xC6,0xB9,0x04} },
    { 0x0289D507u,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x71,0x86,0x55,0x04} },
    { 0x04C3F13Fu,  8u, 0u, {0xC5,0xFA,0x11,0x05,0x39,0x6A,0x1B,0x02} },
    { 0x05A5524Eu,  6u, 1u, {0x89,0x05,0x2C,0x09,0x3A,0x01} },
    { 0x00BB87A7u, 10u, 2u, {0xC7,0x05,0xCF,0xD3,0x23,0x06,0x00,0x00,0x80,0x3F} },
    { 0x02B1CACCu, 10u, 2u, {0xC7,0x05,0xAA,0x90,0x2D,0x04,0x00,0x00,0x80,0x3F} }
};
static const struct {
    uint32_t rva;
    uint8_t  bytes[8];
    uint8_t  expect_modrm_rax;
} T_CAM_BLEND[RVI_SC_CAM_BLEND_COUNT] = {
    { 0x04233659u, {0xC5,0xFA,0x10,0x0D,0x13,0x01,0x71,0x06}, 0x08u }, /* xmm1 */
    { 0x0423368Du, {0xC5,0xFA,0x10,0x05,0xDF,0x00,0x71,0x06}, 0x00u }, /* xmm0 */
    { 0x0423384Bu, {0xC5,0xFA,0x10,0x3D,0x21,0xFF,0x70,0x06}, 0x38u }, /* xmm7 */
    { 0x04233A27u, {0xC5,0xFA,0x10,0x3D,0x45,0xFD,0x70,0x06}, 0x38u }  /* xmm7 */
};

enum {
    TDG_DIV_REG = 0,
    TDG_DIV_RIP = 1,
    TDG_DIV_RBP = 2,
    TDG_RCPPS   = 3
};

enum {
    TTAIL_RAW  = 0,
    TTAIL_CALL = 1,
    TTAIL_RIP  = 2
};

static const struct {
    uint32_t rva;
    uint8_t  len, pre_len, div_len, kind, dst, src1, src2;
    uint32_t mem_rva;
    uint8_t  tail_kind, tail_disp_off;
    uint32_t tail_tgt_rva;
    uint8_t  bytes[RVI_SC_DIV_GUARD_MAX_LEN];
} T_DIV_GUARD[RVI_SC_DIV_GUARD_COUNT] = {
    { 0x002C3B65u,  8u, 0u, 4u, TDG_DIV_REG,  3u,  1u,  2u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0xDA, 0xC5, 0x78, 0x2E, 0xC3 } },
    { 0x002C3DF5u,  8u, 0u, 8u, TDG_DIV_RIP,  9u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x7A, 0x5E, 0x0D, 0x4F, 0xB1, 0x8F, 0x0A } },
    { 0x002D12E3u,  5u, 0u, 5u, TDG_DIV_REG,  1u,  1u, 12u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x72, 0x5E, 0xCC } },
    { 0x002D1ECCu,  8u, 0u, 8u, TDG_DIV_RIP,  2u,  2u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xEA, 0x5E, 0x15, 0x78, 0xD0, 0x8E, 0x0A } },
    { 0x00326EC5u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x7F, 0x80, 0x89, 0x0A } },
    { 0x003622DAu,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0x6A, 0xCC, 0x85, 0x0A } },
    { 0x004D94B3u, 12u, 0u, 4u, TDG_DIV_REG,  8u,  0u,  7u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x7A, 0x5E, 0xC7, 0xC5, 0x7A, 0x11, 0x83, 0x94, 0x00, 0x00, 0x00 } },
    { 0x00750F87u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xBD, 0xDF, 0x46, 0x0A } },
    { 0x00779814u,  8u, 0u, 8u, TDG_DIV_RIP,  6u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x35, 0x30, 0x57, 0x44, 0x0A } },
    { 0x007799E5u,  8u, 0u, 8u, TDG_DIV_RIP,  2u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x15, 0x5F, 0x55, 0x44, 0x0A } },
    { 0x00830834u,  9u, 0u, 4u, TDG_DIV_REG,  9u,  0u,  6u, 0x00000000u, TTAIL_CALL, 1u, 0x00830BB0u, { 0xC5, 0x7A, 0x5E, 0xCE, 0xE8, 0x73, 0x03, 0x00, 0x00 } },
    { 0x00830DC1u,  9u, 0u, 4u, TDG_DIV_REG, 11u,  7u,  6u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x42, 0x5E, 0xDE, 0xC4, 0x41, 0x32, 0x5C, 0xEA } },
    { 0x00856047u,  8u, 0u, 8u, TDG_DIV_RBP,  0u, 12u,  0u, 0x00000CD4u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x9A, 0x5E, 0x85, 0xD4, 0x0C, 0x00, 0x00 } },
    { 0x00A05F95u,  9u, 5u, 4u, TDG_DIV_REG,  7u,  0u,  6u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xBB, 0x63, 0x00, 0x00, 0x00, 0xC5, 0xFA, 0x5E, 0xFE } },
    { 0x00BE2B5Fu,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0xE5, 0xC3, 0xFD, 0x09 } },
    { 0x00D8DFC6u,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0x7E, 0x0F, 0xE3, 0x09 } },
    { 0x010E5A83u,  9u, 0u, 4u, TDG_DIV_REG, 12u, 12u,  7u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x1A, 0x5E, 0xE7, 0xC4, 0x42, 0x61, 0xBC, 0xDA } },
    { 0x0113A6D7u,  9u, 0u, 4u, TDG_RCPPS  ,  3u,  2u,  2u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xDA, 0xC4, 0xE2, 0x61, 0xBA, 0xE2 } },
    { 0x0113AAD3u,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0x71, 0x44, 0xA8, 0x09 } },
    { 0x0137ECAFu,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0x95, 0x02, 0x84, 0x09 } },
    { 0x01418EBDu,  9u, 0u, 4u, TDG_DIV_REG,  0u,  6u,  3u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xCA, 0x5E, 0xC3, 0xC5, 0xFA, 0x58, 0x46, 0x18 } },
    { 0x014A785Du,  5u, 0u, 5u, TDG_DIV_REG,  0u,  0u,  8u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC0 } },
    { 0x014A78A9u,  5u, 0u, 5u, TDG_DIV_REG,  1u,  9u,  8u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x32, 0x5E, 0xC8 } },
    { 0x0172A6B1u,  5u, 0u, 5u, TDG_RCPPS  ,  0u, 14u, 14u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x78, 0x53, 0xC6 } },
    { 0x0172AB78u,  8u, 0u, 4u, TDG_DIV_REG,  7u,  0u,  6u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0xFE, 0xC5, 0xF0, 0x59, 0xC1 } },
    { 0x0185E3E8u,  8u, 0u, 4u, TDG_DIV_REG,  1u,  1u,  0u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0xC8, 0xC5, 0xF8, 0x57, 0xC0 } },
    { 0x01ACB4FAu,  8u, 0u, 4u, TDG_RCPPS  ,  2u,  1u,  1u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0xC5, 0xF8, 0x5C, 0x07 } },
    { 0x020769A4u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xA0, 0x85, 0xB4, 0x08 } },
    { 0x02090715u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x2F, 0xE8, 0xB2, 0x08 } },
    { 0x02090E89u,  9u, 0u, 4u, TDG_RCPPS  ,  2u,  1u,  1u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0xC4, 0xE2, 0x69, 0xBA, 0xD9 } },
    { 0x02094EFEu, 13u, 0u, 4u, TDG_DIV_REG,  2u,  0u,  6u, 0x00000000u, TTAIL_RIP , 5u, 0x05FC6F10u, { 0xC5, 0xFA, 0x5E, 0xD6, 0xC4, 0xE2, 0x79, 0x18, 0x0D, 0x05, 0x20, 0xF3, 0x03 } },
    { 0x025022F5u,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0x4F, 0xCC, 0x6B, 0x08 } },
    { 0x02548854u,  9u, 0u, 4u, TDG_DIV_REG,  0u,  0u,  2u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0xC2, 0xC4, 0xE2, 0x79, 0x18, 0xC0 } },
    { 0x02C94EACu,  8u, 0u, 8u, TDG_DIV_RIP,  7u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x3D, 0x98, 0xA0, 0xF2, 0x07 } },
    { 0x02E17FCCu,  9u, 0u, 4u, TDG_DIV_REG,  0u,  3u,  0u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xE2, 0x5E, 0xC0, 0xC4, 0xE2, 0x71, 0xB9, 0x01 } },
    { 0x030A69AFu,  5u, 0u, 5u, TDG_DIV_REG,  1u,  1u, 11u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x72, 0x5E, 0xCB } },
    { 0x0334FD23u,  9u, 0u, 4u, TDG_DIV_REG,  1u,  1u,  2u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0xCA, 0xC4, 0xC1, 0x30, 0x59, 0xD1 } },
    { 0x0339BA9Cu,  9u, 0u, 4u, TDG_RCPPS  ,  2u,  1u,  1u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0x48, 0x89, 0x44, 0x24, 0x38 } },
    { 0x034CB251u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xF3, 0x3C, 0x6F, 0x07 } },
    { 0x034D59F9u,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0x4B, 0x95, 0x6E, 0x07 } },
    { 0x035F5297u,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0xAD, 0x9C, 0x5C, 0x07 } },
    { 0x03646428u,  5u, 0u, 5u, TDG_DIV_REG,  0u,  0u,  8u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC0 } },
    { 0x0364645Du,  5u, 0u, 5u, TDG_DIV_REG,  1u, 10u,  8u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x2A, 0x5E, 0xC8 } },
    { 0x036464D9u, 13u, 0u, 4u, TDG_DIV_REG,  2u,  3u,  6u, 0x00000000u, TTAIL_RIP , 5u, 0x05FC6F10u, { 0xC5, 0xE2, 0x5E, 0xD6, 0xC4, 0xE2, 0x79, 0x18, 0x1D, 0x2A, 0x0A, 0x98, 0x02 } },
    { 0x0370225Au,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xEA, 0xCC, 0x4B, 0x07 } },
    { 0x037D778Au,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xBA, 0x77, 0x3E, 0x07 } },
    { 0x0396D9B5u,  9u, 0u, 4u, TDG_RCPPS  ,  1u,  0u,  0u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xC8, 0xC4, 0xE2, 0x71, 0xBA, 0xD0 } },
    { 0x0396DB99u,  9u, 0u, 4u, TDG_RCPPS  ,  1u,  0u,  0u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xC8, 0xC4, 0xE2, 0x71, 0xBA, 0xD0 } },
    { 0x03A4A84Bu, 12u, 0u, 4u, TDG_DIV_REG,  0u,  0u,  7u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0xC7, 0xC5, 0xFA, 0x11, 0x86, 0x48, 0x08, 0x00, 0x00 } },
    { 0x03A4C12Au,  5u, 0u, 5u, TDG_DIV_REG,  0u,  0u, 12u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC4 } },
    { 0x03AF1D53u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xF1, 0xD1, 0x0C, 0x07 } },
    { 0x03AF54D8u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x6C, 0x9A, 0x0C, 0x07 } },
    { 0x03AF567Bu,  8u, 0u, 8u, TDG_DIV_RIP,  1u,  1u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0xC9, 0x98, 0x0C, 0x07 } },
    { 0x03C5E7CFu,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0A943774u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x9D, 0x4F, 0xCE, 0x06 } },
    { 0x03C9DE35u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x0F, 0x11, 0xF2, 0x06 } },
    { 0x03D0551Du, 12u, 0u, 4u, TDG_DIV_REG,  0u,  0u,  1u, 0x00000000u, TTAIL_RIP , 4u, 0x06159E20u, { 0xC5, 0xFA, 0x5E, 0xC1, 0xC5, 0xFA, 0x10, 0x0D, 0xF7, 0x48, 0x45, 0x02 } },
    { 0x03D08360u,  5u, 0u, 5u, TDG_RCPPS  ,  1u,  8u,  8u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x78, 0x53, 0xC8 } },
    { 0x042E0FC6u, 10u, 0u, 4u, TDG_RCPPS  ,  1u,  6u,  6u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xCE, 0xC5, 0xF8, 0x28, 0x44, 0x24, 0x20 } },
    { 0x042E1B2Du,  8u, 0u, 4u, TDG_RCPPS  ,  3u,  4u,  4u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xDC, 0xC5, 0xF0, 0x59, 0xCA } },
    { 0x046CC482u,  9u, 0u, 4u, TDG_RCPPS  ,  2u,  1u,  1u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0xC4, 0xC2, 0x69, 0xAA, 0xCB } },
    { 0x046CC720u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x24, 0x28, 0x4F, 0x06 } },
    { 0x046CC86Cu, 13u, 0u, 4u, TDG_DIV_REG,  2u,  2u,  3u, 0x00000000u, TTAIL_RIP , 5u, 0x05FC6F08u, { 0xC5, 0xEA, 0x5E, 0xD3, 0xC4, 0xE2, 0x79, 0xB9, 0x15, 0x8F, 0xA6, 0x8F, 0x01 } },
    { 0x046E0F45u,  8u, 0u, 8u, TDG_DIV_RIP,  6u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x35, 0xFF, 0xDF, 0x4D, 0x06 } },
    { 0x04DD39C1u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x83, 0xB5, 0xDE, 0x05 } },
    { 0x04E74042u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x02, 0xAF, 0xD4, 0x05 } },
    { 0x04FC3B75u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xCF, 0xB3, 0xBF, 0x05 } },
    { 0x05056EE4u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x60, 0x80, 0xB6, 0x05 } },
    { 0x050A13A1u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xA3, 0xDB, 0xB1, 0x05 } },
    { 0x050C658Fu,  9u, 0u, 4u, TDG_DIV_REG, 10u,  9u,  6u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x32, 0x5E, 0xD6, 0xC5, 0xE8, 0xC6, 0xD0, 0xD8 } },
    { 0x0527F59Au,  5u, 0u, 5u, TDG_DIV_REG,  0u,  0u,  8u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC0 } },
    { 0x05299AA0u,  9u, 0u, 4u, TDG_DIV_REG,  0u,  3u,  0u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xE2, 0x5E, 0xC0, 0xC5, 0xFA, 0x10, 0x59, 0x20 } },
    { 0x05325656u,  9u, 0u, 4u, TDG_RCPPS  ,  2u,  0u,  0u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD0, 0xC4, 0xE2, 0x69, 0xBA, 0xD8 } },
    { 0x055602F6u,  8u, 0u, 8u, TDG_DIV_RIP,  0u,  0u,  0u, 0x0ABBEF4Cu, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x4E, 0xEC, 0x65, 0x05 } },
    { 0x05E8A23Eu,  8u, 0u, 4u, TDG_DIV_REG,  5u,  2u,  6u, 0x00000000u, TTAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xEA, 0x5E, 0xEE, 0xC5, 0xE8, 0x57, 0xD2 } }
};

static void wr_u16(uint8_t *p, uint16_t v) { memcpy(p, &v, sizeof(v)); }
static void wr_u32(uint8_t *p, uint32_t v) { memcpy(p, &v, sizeof(v)); }
static int32_t rd_i32(const uint8_t *p) { int32_t v = 0; memcpy(&v, p, sizeof(v)); return v; }
static uint64_t rd_u64(const uint8_t *p) { uint64_t v = 0u; memcpy(&v, p, sizeof(v)); return v; }

static void commit_page(uint8_t *base, uint32_t rva, size_t len) {
    uintptr_t p0 = ((uintptr_t)(base + rva)) & ~(uintptr_t)0xFFFull;
    uintptr_t p1 = (((uintptr_t)(base + rva + len)) + 0xFFFull) & ~(uintptr_t)0xFFFull;
    (void)VirtualAlloc((LPVOID)p0, p1 - p0, MEM_COMMIT, PAGE_READWRITE);
}

static void populate_fake_pe(uint8_t *base, uint32_t timestamp, uint32_t image_size) {
    commit_page(base, 0x0u, 0x1000u);
    base[0] = 'M';
    base[1] = 'Z';
    wr_u32(base + 0x3Cu, 0x100u);
    uint8_t *nt = base + 0x100u;
    nt[0] = 'P'; nt[1] = 'E'; nt[2] = 0; nt[3] = 0;
    wr_u16(nt + 4u + 0u, 0x8664u);     /* Machine AMD64 */
    wr_u16(nt + 4u + 2u, 1u);          /* NumberOfSections */
    wr_u32(nt + 4u + 4u, timestamp);   /* TimeDateStamp */
    wr_u16(nt + 4u + 16u, 0x00F0u);    /* SizeOfOptionalHeader */
    wr_u16(nt + 24u + 0u, 0x020Bu);    /* PE32+ magic */
    wr_u32(nt + 24u + 56u, image_size);/* SizeOfImage */
    /* First section header: .text [0x00001000, 0x05F40966) */
    uint8_t *sh = nt + 24u + 0xF0u;
    memcpy(sh, ".text\0\0\0", 8u);
    wr_u32(sh + 8u, 0x05F3F966u);
    wr_u32(sh + 12u, 0x00001000u);
    wr_u32(sh + 36u, 0x60000020u);
}

static uint8_t *alloc_fake_game_image(void) {
    uint8_t *base = (uint8_t *)VirtualAlloc(NULL, RVI_SC_EXPECTED_IMAGE_SIZE, MEM_RESERVE, PAGE_NOACCESS);
    if (!base) {
        return NULL;
    }
    populate_fake_pe(base, RVI_SC_EXPECTED_TIMESTAMP, RVI_SC_EXPECTED_IMAGE_SIZE);

    commit_page(base, 0x02226040u, 0x900u);
    commit_page(base, 0x04233659u, 0x400u);
    for (int i = 0; i < 16; ++i) {
        commit_page(base, T_EFF[i].rva, 0x20u);
    }
    commit_page(base, 0x04F7B6A0u, 0x10u);
    commit_page(base, 0x06DF5B80u, 0x10u);
    commit_page(base, 0x07446278u, 0x10u);
    commit_page(base, 0x074FA558u, 0x20u);
    commit_page(base, 0x0856C6B4u, 0x20u);
    commit_page(base, 0x0A943768u, 0x40u);
    commit_page(base, 0x0A958358u, 0x20u);
    commit_page(base, 0x0AB5D010u, 0x20u);
    commit_page(base, 0x0ABBE2E0u, 0x10u);
    commit_page(base, 0x0ABBEF40u, 0x20u);

    memcpy(base + 0x02226040u, T_SIG_STEP, sizeof(T_SIG_STEP));
    memcpy(base + 0x022264D0u, T_SIG_UPDATE, sizeof(T_SIG_UPDATE));
    memcpy(base + 0x02226710u, T_SIG_PAUSE_GATE, sizeof(T_SIG_PAUSE_GATE));
    memcpy(base + 0x04F7B6A0u, T_SIG_IS_PAUSED, sizeof(T_SIG_IS_PAUSED));
    memcpy(base + 0x02226729u, T_SIG_E1_READ, sizeof(T_SIG_E1_READ));
    memcpy(base + 0x022267D8u, T_SIG_SYS_LEA, sizeof(T_SIG_SYS_LEA));
    memcpy(base + 0x0222681Bu, T_SIG_CAM_LEA, sizeof(T_SIG_CAM_LEA));
    memcpy(base + 0x022268AAu, T_SIG_CAM_DT, sizeof(T_SIG_CAM_DT));
    memcpy(base + 0x02226927u, T_SIG_DIV, sizeof(T_SIG_DIV));
    for (int i = 0; i < 5; ++i) {
        memcpy(base + T_CALLS[i].lea_rva, T_CALLS[i].lea, 7u);
        memcpy(base + T_CALLS[i].call_rva, T_CALLS[i].call, 5u);
    }
    for (int i = 0; i < 16; ++i) {
        memcpy(base + T_EFF[i].rva, T_EFF[i].bytes, T_EFF[i].len);
    }
    for (int i = 0; i < (int)RVI_SC_CAM_BLEND_COUNT; ++i) {
        memcpy(base + T_CAM_BLEND[i].rva, T_CAM_BLEND[i].bytes, 8u);
    }
    for (int i = 0; i < (int)RVI_SC_DIV_GUARD_COUNT; ++i) {
        commit_page(base, T_DIV_GUARD[i].rva, 0x20u);
        memcpy(base + T_DIV_GUARD[i].rva, T_DIV_GUARD[i].bytes, T_DIV_GUARD[i].len);
    }
    commit_page(base, 0x00830BB0u, 0x10u);
    commit_page(base, 0x05FC6F08u, 0x10u);
    commit_page(base, 0x06159E20u, 0x10u);
    commit_page(base, 0x005F2EF0u, 0x10u);
    commit_page(base, 0x006D8DF1u, 0x20u);
    commit_page(base, 0x05267E6Eu, 0x20u);
    commit_page(base, 0x043A6BE6u, 0x160u);
    commit_page(base, 0x03E85740u, 0x110u);
    commit_page(base, 0x03E87170u, 0x50u);
    commit_page(base, 0x04C136E0u, 0xA0u);
    commit_page(base, 0x05332A70u, 0x80u);
    commit_page(base, 0x04F61F00u, 0x40u);
    memcpy(base + 0x005F2EF0u, T_SIG_GET_GT_MS, sizeof(T_SIG_GET_GT_MS));
    memcpy(base + 0x006D8DF1u, T_SIG_AUDIO_MIX, sizeof(T_SIG_AUDIO_MIX));
    memcpy(base + 0x05267E6Eu, T_SIG_AUDIO_SIL, sizeof(T_SIG_AUDIO_SIL));
    memcpy(base + 0x043A6B40u, T_SIG_AUDIO_DRAIN_FN, sizeof(T_SIG_AUDIO_DRAIN_FN));
    memcpy(base + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, sizeof(T_SIG_AUDIO_DRAIN));
    memcpy(base + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, sizeof(T_SIG_AUDIO_DRAIN));
    for (int i = 0; i < (int)RVI_SC_TID_HOOK_COUNT; ++i) {
        memcpy(base + T_TID_SPECS[i].rva, T_TID_SPECS[i].sig, T_TID_SPECS[i].sig_len);
    }
    memcpy(base + 0x03E8581Cu, T_SIG_GET_GAME_TIMER_TAIL, sizeof(T_SIG_GET_GAME_TIMER_TAIL));
    memcpy(base + 0x04F61F00u, T_SIG_GET_THREAD_ID, sizeof(T_SIG_GET_THREAD_ID));
    return base;
}

/* ---- Real fake StepTimer target for runtime install tests ---- */
static volatile int g_orig_step_calls = 0;
static void fake_orig_step_timer(void *t, float raw_dt, float scale, uint8_t bClamp) {
    (void)bClamp;
    g_orig_step_calls++;
    rvi_sc_timer_fields *tf = (rvi_sc_timer_fields *)t;
    float dt = raw_dt * scale;
    tf->prev_ms = tf->ms;
    tf->ms += (uint32_t)(dt * 1000.0f + 0.5f);
    tf->frame_count += 1u;
    tf->dt = dt;
    tf->dt_ms = (uint32_t)(dt * 1000.0f + 0.5f);
    tf->inv_dt = (dt != 0.0f) ? (1.0f / dt) : 0.0f;
}

static void write_jmp_abs(uint8_t *dst, uintptr_t target) {
    DWORD oldp = 0u;
    VirtualProtect(dst, 14u, PAGE_EXECUTE_READWRITE, &oldp);
    dst[0] = 0xFF; dst[1] = 0x25; dst[2] = 0; dst[3] = 0; dst[4] = 0; dst[5] = 0;
    memcpy(dst + 6u, &target, sizeof(target));
    VirtualProtect(dst, 14u, PAGE_EXECUTE_READ, &oldp);
    FlushInstructionCache(GetCurrentProcess(), dst, 14u);
}

typedef struct mock_probe_ctx {
    uintptr_t      expect_target;
    const uint8_t *bytes;
    size_t         len;
    bool           ok;
    bool           called;
} mock_probe_ctx;

static bool mock_target_probe(
    uintptr_t target_va,
    uint8_t  *out_bytes,
    size_t    max_len,
    size_t   *out_len,
    void     *ctx
) {
    mock_probe_ctx *m = (mock_probe_ctx *)ctx;
    m->called = true;
    if (out_len) *out_len = 0u;
    if (m->bytes && m->len > 0u) {
        size_t n = (m->len < max_len) ? m->len : max_len;
        memcpy(out_bytes, m->bytes, n);
        if (out_len) *out_len = n;
    }
    return m->ok && target_va == m->expect_target;
}

static void build_call_nop4_site(uint8_t out[42], int32_t rel32) {
    memcpy(out, T_SIG_GET_THREAD_ID, 42u);
    out[0] = 0xE8u;
    memcpy(out + 1u, &rel32, 4u);
    out[5] = 0x0Fu; out[6] = 0x1Fu; out[7] = 0x40u; out[8] = 0x00u;
}

static void test_pe_and_site_verification(void) {
    const char *err = NULL;

    /* 1. Small/bad PE header rejections */
    uint8_t small_buf[4096];
    memset(small_buf, 0, sizeof(small_buf));
    CHECK(!rvi_sc_verify_pe(NULL, 4096u, &err) && strcmp(err, "pe_truncated") == 0,
          "reject NULL PE base");
    CHECK(!rvi_sc_verify_pe(small_buf, 100u, &err) && strcmp(err, "pe_truncated") == 0,
          "reject truncated PE size");
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_bad_mz") == 0,
          "reject missing MZ");
    small_buf[0] = 'M'; small_buf[1] = 'Z';
    wr_u32(small_buf + 0x3Cu, 0x100u);
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_bad_sig") == 0,
          "reject missing PE\\0\\0");
    small_buf[0x100] = 'P'; small_buf[0x101] = 'E';
    wr_u16(small_buf + 0x104, 0x014Cu);
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_bad_machine") == 0,
          "reject x86 machine");
    wr_u16(small_buf + 0x104, 0x8664u);
    wr_u16(small_buf + 0x104 + 16u, 0x00F0u);
    wr_u16(small_buf + 0x118, 0x010Bu);
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_not_pe32plus") == 0,
          "reject PE32 non-plus");
    wr_u16(small_buf + 0x118, 0x020Bu);
    wr_u32(small_buf + 0x108, 0x12345678u);
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_timestamp_mismatch") == 0,
          "reject wrong COFF TimeDateStamp");
    wr_u32(small_buf + 0x108, RVI_SC_EXPECTED_TIMESTAMP);
    wr_u32(small_buf + 0x118 + 56u, 0x1000u);
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_size_mismatch") == 0,
          "reject wrong SizeOfImage");
    wr_u32(small_buf + 0x118 + 56u, RVI_SC_EXPECTED_IMAGE_SIZE);
    CHECK(!rvi_sc_verify_pe(small_buf, sizeof(small_buf), &err) && strcmp(err, "pe_size_mismatch") == 0,
          "reject backing buffer smaller than SizeOfImage");

    /* 2. Full synthetic PE32+ image passes verification */
    uint8_t *fake = alloc_fake_game_image();
    CHECK(fake != NULL, "reserve synthetic 185 MiB PE image");
    if (!fake) return;

    rvi_sc_layout lay;
    CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) && err == NULL,
          "valid synthetic PE32+ image verifies all signatures & RIP-rel targets");
    CHECK(lay.timers[0] == fake + 0x0ABBEF40u &&
          lay.timers[1] == fake + 0x074FA558u &&
          lay.timers[2] == fake + 0x0A943768u &&
          lay.timers[3] == fake + 0x0856C6B4u &&
          lay.timers[4] == fake + 0x0AB5D010u &&
          lay.eff_ts_ptr == fake + 0x06DF5B80u &&
          lay.e0_ptr == fake + 0x0ABBE2E0u &&
          lay.e1_ptr == fake + 0x0ABBE2E1u &&
          lay.sys_pause_ptr == fake + 0x07446278u &&
          lay.ns_dt_ptr == fake + 0x0A943774u &&
          lay.cam_dt_ptr == fake + 0x0A958364u &&
          lay.sys_dt_ptr == fake + 0x0A943794u &&
          lay.cam_blend_sites[0] == fake + 0x04233659u &&
          lay.cam_blend_sites[1] == fake + 0x0423368Du &&
          lay.cam_blend_sites[2] == fake + 0x0423384Bu &&
          lay.cam_blend_sites[3] == fake + 0x04233A27u &&
          lay.audio_gate_sites[0] == fake + 0x006D8DF1u &&
          lay.audio_gate_sites[1] == fake + 0x05267E6Eu &&
          lay.audio_drain_sites[0] == fake + T_AUDIO_DRAIN_RVAS[0] &&
          lay.audio_drain_sites[1] == fake + T_AUDIO_DRAIN_RVAS[1] &&
          lay.tid_sites[RVI_SC_TH_GT] == fake + 0x03E85810u &&
          lay.tid_sites[RVI_SC_TH_NS] == fake + 0x03E857D0u &&
          lay.tid_sites[RVI_SC_TH_FT] == fake + 0x03E85740u &&
          lay.tid_sites[RVI_SC_TH_RWT] == fake + 0x03E87170u &&
          lay.tid_sites[RVI_SC_TH_NET_ACC] == fake + 0x04C136E0u &&
          lay.tid_sites[RVI_SC_TH_NET] == fake + 0x04C13730u &&
          lay.tid_sites[RVI_SC_TH_SCR_TMR] == fake + 0x05332A70u &&
          lay.tid_patch_len[RVI_SC_TH_GT] == 12u &&
          lay.tid_patch_len[RVI_SC_TH_NS] == 12u &&
          lay.tid_patch_len[RVI_SC_TH_FT] == 12u &&
          lay.tid_patch_len[RVI_SC_TH_RWT] == 13u &&
          lay.tid_patch_len[RVI_SC_TH_NET_ACC] == 13u &&
          lay.tid_patch_len[RVI_SC_TH_NET] == 13u &&
          lay.tid_patch_len[RVI_SC_TH_SCR_TMR] == 5u &&
          lay.get_thread_id_fn == fake + 0x04F61F00u &&
          lay.gt_tid_mode == (uint8_t)RVI_SC_GT_MODE_DISK &&
          lay.gt_tid_tls_slot == 0u &&
          lay.sys_timer_ms_ptr == fake + 0x0A943788u &&
          lay.text_start == (uintptr_t)(fake + 0x00001000u) &&
          lay.text_end == (uintptr_t)(fake + 0x05F40966u),
          "extracted global, timer, cam_blend, audio, gt_tid & .text RVAs match exact spec");

    /* 2a. TLS-slot-agnostic matcher checks (disk + TEB TlsSlots[0..63] + strict rejections) */
    {
        uint32_t slot = 999u;
        CHECK(rvi_sc_match_get_thread_id(T_SIG_GET_THREAD_ID, sizeof(T_SIG_GET_THREAD_ID), &slot) == (uint8_t)RVI_SC_GT_MODE_DISK && slot == 0u,
              "disk 42 B SIG_GET_THREAD_ID matches mode=disk slot=0");

        uint8_t teb16[42];
        memcpy(teb16, T_SIG_GET_THREAD_ID, sizeof(teb16));
        static const uint8_t TEB_SLOT16_HDR[12] = {
            0x65u, 0x48u, 0x8Bu, 0x04u, 0x25u, 0x00u, 0x15u, 0x00u, 0x00u, 0x90u, 0x90u, 0x90u
        };
        memcpy(teb16, TEB_SLOT16_HDR, 12u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_TEB_TLS && slot == 16u,
              "TEB gs:[0x1500]+3xNOP + 30 B tail matches mode=teb_tls slot=16");

        /* Slot 0 (0x1480) and slot 63 (0x1678) bounds */
        wr_u32(teb16 + 5u, 0x1480u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_TEB_TLS && slot == 0u,
              "TEB slot 0 (0x1480) accepted");
        wr_u32(teb16 + 5u, 0x1678u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_TEB_TLS && slot == 63u,
              "TEB slot 63 (0x1678) accepted");

        /* Strict rejections */
        wr_u32(teb16 + 5u, 0x1478u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "TEB below 0x1480 rejected");
        wr_u32(teb16 + 5u, 0x1680u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "TEB above 0x1678 rejected");
        wr_u32(teb16 + 5u, 0x1504u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "TEB unaligned slot rejected");
        wr_u32(teb16 + 5u, 0x0058u);
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "gs:[0x58]+3xNOP rejected");
        wr_u32(teb16 + 5u, 0x1500u);
        teb16[11] = 0xC3u;
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "TEB missing NOP rejected");
        teb16[11] = 0x90u;
        teb16[41] ^= 0x01u;
        CHECK(rvi_sc_match_get_thread_id(teb16, sizeof(teb16), &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "TEB altered tail byte rejected");
        teb16[41] ^= 0x01u;
        CHECK(rvi_sc_match_get_thread_id(teb16, 41u, &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "short 41 B buffer rejected");
        CHECK(rvi_sc_match_get_thread_id(NULL, 42u, &slot) == (uint8_t)RVI_SC_GT_MODE_SKIPPED,
              "NULL buffer rejected");

        /* 2a2. call_nop4 overflow-safe rel32 + strict leaf verifier + mock probe + live VirtualQuery */
        {
            uintptr_t tgt = 0u;
            CHECK(rvi_sc_compute_call_rel32_target(0x140000000ull + 0x04F61F00u, (int32_t)-0x04F71F05, &tgt) &&
                  tgt == 0x13FFF0000ull,
                  "call_nop4 rel32 computes base-0x10000 exactly");
            CHECK(!rvi_sc_compute_call_rel32_target(0x00010000ull, (int32_t)-0x00000006, &tgt),
                  "call_nop4 rel32 rejects target < 0x10000");
            CHECK(!rvi_sc_compute_call_rel32_target(UINTPTR_MAX - 2u, 1, &tgt),
                  "call_nop4 rel32 rejects site_va+5 overflow");
            CHECK(!rvi_sc_compute_call_rel32_target(UINTPTR_MAX - 10u, 100, &tgt),
                  "call_nop4 rel32 rejects positive target overflow");
            CHECK(!rvi_sc_compute_call_rel32_target(0x00002000ull, -0x00004000, &tgt),
                  "call_nop4 rel32 rejects negative underflow");

            static const uint8_t TGT_GS58_RET[10]          = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0xC3 };
            static const uint8_t TGT_GS58_LEA_DISP8_00[14] = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x40,0x00, 0xC3 };
            static const uint8_t TGT_GS58_LEA_DISP8_78[14] = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x40,0x78, 0xC3 };
            static const uint8_t TGT_GS58_LEA_DISP32_80[17]= { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x80,0x80,0x00,0x00,0x00, 0xC3 };
            static const uint8_t TGT_GS58_LEA_DISP32_1F8[17]={ 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x80,0xF8,0x01,0x00,0x00, 0xC3 };

            CHECK(rvi_sc_verify_call_hook_target(TGT_GS58_RET, sizeof(TGT_GS58_RET), &slot) && slot == 0u,
                  "call_nop4 accepts gs:[0x58]; ret");
            CHECK(rvi_sc_verify_call_hook_target(TGT_GS58_LEA_DISP8_00, sizeof(TGT_GS58_LEA_DISP8_00), &slot) && slot == 0u,
                  "call_nop4 accepts gs:[0x58]; lea rax,[rax+0x00]; ret (disp8 slot 0)");
            CHECK(rvi_sc_verify_call_hook_target(TGT_GS58_LEA_DISP8_78, sizeof(TGT_GS58_LEA_DISP8_78), &slot) && slot == 15u,
                  "call_nop4 accepts gs:[0x58]; lea rax,[rax+0x78]; ret (disp8 slot 15)");
            CHECK(rvi_sc_verify_call_hook_target(TGT_GS58_LEA_DISP32_80, sizeof(TGT_GS58_LEA_DISP32_80), &slot) && slot == 16u,
                  "call_nop4 accepts exact live gs:[0x58]; lea rax,[rax+0x80]; ret (disp32 17 B slot 16)");
            CHECK(rvi_sc_verify_call_hook_target(TGT_GS58_LEA_DISP32_1F8, sizeof(TGT_GS58_LEA_DISP32_1F8), &slot) && slot == 63u,
                  "call_nop4 accepts gs:[0x58]; lea rax,[rax+0x1F8]; ret (disp32 17 B slot 63)");

            uint8_t padded32[32];
            memset(padded32, 0x00, sizeof(padded32));
            memcpy(padded32, TGT_GS58_LEA_DISP32_80, sizeof(TGT_GS58_LEA_DISP32_80));
            CHECK(rvi_sc_verify_call_hook_target(padded32, sizeof(padded32), &slot) && slot == 16u,
                  "call_nop4 accepts exact live 17 B lea leaf with trailing zero padding inside 32 B read");
            memset(padded32, 0xCC, sizeof(padded32));
            memcpy(padded32, TGT_GS58_LEA_DISP32_80, sizeof(TGT_GS58_LEA_DISP32_80));
            CHECK(rvi_sc_verify_call_hook_target(padded32, sizeof(padded32), &slot) && slot == 16u,
                  "call_nop4 accepts 17 B lea leaf with trailing int3 padding inside 32 B read");

            /* Strict rejections (including double-deref mov rax,[rax...] and gs:[TlsSlots] because 0x04F61F09 executes 48 8B 00!) */
            static const uint8_t BAD_GS1480_RET[10]       = { 0x65,0x48,0x8B,0x04,0x25, 0x80,0x14,0x00,0x00, 0xC3 };
            static const uint8_t BAD_GS1500_RET[10]       = { 0x65,0x48,0x8B,0x04,0x25, 0x00,0x15,0x00,0x00, 0xC3 };
            static const uint8_t BAD_GS1678_RET[10]       = { 0x65,0x48,0x8B,0x04,0x25, 0x78,0x16,0x00,0x00, 0xC3 };
            static const uint8_t BAD_MOV_DEREF0[13]       = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8B,0x00, 0xC3 };
            static const uint8_t BAD_MOV_DISP8_78[14]     = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8B,0x40,0x78, 0xC3 };
            static const uint8_t BAD_MOV_DISP32_80[17]    = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8B,0x80,0x80,0x00,0x00,0x00, 0xC3 };
            static const uint8_t BAD_MOV_DISP32_1F8[17]   = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8B,0x80,0xF8,0x01,0x00,0x00, 0xC3 };
            static const uint8_t BAD_LEA_NO_DISP[13]      = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x00, 0xC3 };
            static const uint8_t BAD_DISP8_NEG[14]        = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x40,0x80, 0xC3 }; /* [rax-0x80]! */
            static const uint8_t BAD_DISP8_ALIGN[14]      = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x40,0x04, 0xC3 };
            static const uint8_t BAD_DISP32_HI[17]        = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x80,0x00,0x02,0x00,0x00, 0xC3 };
            static const uint8_t BAD_DISP32_ALN[17]       = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x80,0x84,0x00,0x00,0x00, 0xC3 };
            static const uint8_t BAD_OFF_LOW[10]          = { 0x65,0x48,0x8B,0x04,0x25, 0x78,0x14,0x00,0x00, 0xC3 };
            static const uint8_t BAD_OFF_HI[10]           = { 0x65,0x48,0x8B,0x04,0x25, 0x80,0x16,0x00,0x00, 0xC3 };
            static const uint8_t BAD_OFF_ALN[10]          = { 0x65,0x48,0x8B,0x04,0x25, 0x04,0x15,0x00,0x00, 0xC3 };
            static const uint8_t BAD_OFF_60[10]           = { 0x65,0x48,0x8B,0x04,0x25, 0x60,0x00,0x00,0x00, 0xC3 };
            static const uint8_t BAD_PUSH[10]             = { 0x55,0x65,0x48,0x8B,0x04,0x25,0x58,0x00,0x00,0x00 };
            static const uint8_t BAD_CALL[10]             = { 0xE8,0x00,0x00,0x00,0x00,0xC3,0x90,0x90,0x90,0x90 };
            static const uint8_t BAD_RCX[13]              = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8B,0x08, 0xC3 };
            static const uint8_t BAD_LEA_RCX[14]          = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x48,0x08, 0xC3 };
            static const uint8_t BAD_RCX_IDX[14]          = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x04,0xC8, 0xC3 };
            static const uint8_t BAD_RDX_IDX[14]          = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x48,0x8D,0x04,0xD0, 0xC3 };
            static const uint8_t BAD_LEA_1500[17]         = { 0x65,0x48,0x8B,0x04,0x25, 0x00,0x15,0x00,0x00, 0x48,0x8D,0x80,0x80,0x00,0x00,0x00, 0xC3 };
            static const uint8_t BAD_NO_RET[10]           = { 0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00, 0x90 };
            static const uint8_t BAD_RSP[10]              = { 0x48,0x83,0xEC,0x08,0xC3,0x90,0x90,0x90,0x90,0x90 };
            static const uint8_t BAD_SYSCALL[10]          = { 0x0F,0x05,0xC3,0x90,0x90,0x90,0x90,0x90,0x90,0x90 };
            CHECK(!rvi_sc_verify_call_hook_target(BAD_GS1480_RET, sizeof(BAD_GS1480_RET), &slot), "reject gs:[0x1480]; ret (caller 48 8B 00 derefs TlsSlots)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_GS1500_RET, sizeof(BAD_GS1500_RET), &slot), "reject gs:[0x1500]; ret (caller 48 8B 00 derefs TlsSlots)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_GS1678_RET, sizeof(BAD_GS1678_RET), &slot), "reject gs:[0x1678]; ret (caller 48 8B 00 derefs TlsSlots)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_MOV_DEREF0, sizeof(BAD_MOV_DEREF0), &slot), "reject mov rax,[rax] (double-deref)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_MOV_DISP8_78, sizeof(BAD_MOV_DISP8_78), &slot), "reject mov rax,[rax+0x78] (double-deref)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_MOV_DISP32_80, sizeof(BAD_MOV_DISP32_80), &slot), "reject mov rax,[rax+0x80] (double-deref)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_MOV_DISP32_1F8, sizeof(BAD_MOV_DISP32_1F8), &slot), "reject mov rax,[rax+0x1F8] (double-deref)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_LEA_NO_DISP, sizeof(BAD_LEA_NO_DISP), &slot), "reject lea rax,[rax] (not in allowlist)");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_DISP8_NEG, sizeof(BAD_DISP8_NEG), &slot), "reject signed negative disp8 0x80");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_DISP8_ALIGN, sizeof(BAD_DISP8_ALIGN), &slot), "reject unaligned disp8");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_DISP32_HI, sizeof(BAD_DISP32_HI), &slot), "reject disp32 > 0x1F8");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_DISP32_ALN, sizeof(BAD_DISP32_ALN), &slot), "reject unaligned disp32");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_OFF_LOW, sizeof(BAD_OFF_LOW), &slot), "reject gs:[0x1478]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_OFF_HI, sizeof(BAD_OFF_HI), &slot), "reject gs:[0x1680]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_OFF_ALN, sizeof(BAD_OFF_ALN), &slot), "reject gs:[0x1504]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_OFF_60, sizeof(BAD_OFF_60), &slot), "reject gs:[0x60]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_PUSH, sizeof(BAD_PUSH), &slot), "reject push prologue");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_CALL, sizeof(BAD_CALL), &slot), "reject call instruction");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_RCX, sizeof(BAD_RCX), &slot), "reject mov rcx,[rax]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_LEA_RCX, sizeof(BAD_LEA_RCX), &slot), "reject lea rcx,[rax+8]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_RCX_IDX, sizeof(BAD_RCX_IDX), &slot), "reject [rax+rcx*8]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_RDX_IDX, sizeof(BAD_RDX_IDX), &slot), "reject [rax+rdx*8]");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_LEA_1500, sizeof(BAD_LEA_1500), &slot), "reject Pattern 2 with non-0x58 prefix");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_NO_RET, sizeof(BAD_NO_RET), &slot), "reject missing ret");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_RSP, sizeof(BAD_RSP), &slot), "reject rsp modification");
            CHECK(!rvi_sc_verify_call_hook_target(BAD_SYSCALL, sizeof(BAD_SYSCALL), &slot), "reject syscall");
            CHECK(!rvi_sc_verify_call_hook_target(TGT_GS58_LEA_DISP32_80, 16u, &slot), "reject truncated 16 B for 17 B Pattern 2b");
            CHECK(!rvi_sc_verify_call_hook_target(TGT_GS58_LEA_DISP8_78, 13u, &slot), "reject truncated 13 B for 14 B Pattern 2a");
            CHECK(!rvi_sc_verify_call_hook_target(TGT_GS58_RET, 9u, &slot), "reject truncated 9 B");

            /* Matcher_ex tests with mock probe */
            uint8_t site_buf[42];
            const char *sreason = NULL;
            uint8_t tgt_out[32];
            size_t tgt_out_len = 0u;
            /* Exact live VODKA ram bytes from ViceHook.log 18:34:26.400 (rel32 = -0x04F71F05) */
            static const uint8_t LIVE_RAM_42[42] = {
                0xE8,0xFB,0xE0,0x08,0xFB, 0x0F,0x1F,0x40,0x00, 0x48,0x8B,0x00,
                0x48,0x8B,0x90,0x78,0x14,0x00,0x00, 0x31,0xC0, 0x48,0x85,0xD2,
                0x75,0x03, 0x89,0x01,0xC3, 0x48,0x8B,0x42,0x08, 0x8B,0x80,0x48,
                0x03,0x00,0x00, 0x89,0x01,0xC3
            };
            mock_probe_ctx mp_live = { 0x13FFF0000ull, TGT_GS58_LEA_DISP32_80, sizeof(TGT_GS58_LEA_DISP32_80), true, false };
            CHECK(rvi_sc_match_get_thread_id_ex(LIVE_RAM_42, sizeof(LIVE_RAM_42), 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp_live, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_CALL_HOOK &&
                  mp_live.called && slot == 16u && sreason == NULL,
                  "match_ex accepts exact live ViceHook.log ram + 17 B lea tgt");

            build_call_nop4_site(site_buf, -0x1005);
            mock_probe_ctx mp = { 0x140000000ull + 0x04F61F00u - 0x1000u, TGT_GS58_RET, sizeof(TGT_GS58_RET), true, false };
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_CALL_HOOK &&
                  mp.called && slot == 0u && sreason == NULL,
                  "match_ex accepts call_nop4 -> gs:[0x58]; ret");

            mp.called = false; mp.bytes = TGT_GS58_LEA_DISP32_80; mp.len = sizeof(TGT_GS58_LEA_DISP32_80);
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_CALL_HOOK &&
                  mp.called && slot == 16u,
                  "match_ex accepts call_nop4 -> 17 B gs:[0x58]; lea rax,[rax+0x80]; ret");

            mp.called = false; mp.bytes = BAD_GS1500_RET; mp.len = sizeof(BAD_GS1500_RET);
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
                  mp.called && strcmp(sreason, "sig_get_thread_id_target") == 0,
                  "match_ex rejects gs:[0x1500]; ret in call_nop4");

            mp.called = false; mp.bytes = BAD_MOV_DISP32_80; mp.len = sizeof(BAD_MOV_DISP32_80);
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
                  mp.called && strcmp(sreason, "sig_get_thread_id_target") == 0,
                  "match_ex rejects double-deref mov rax,[rax+0x80]; ret in call_nop4");

            mp.called = false; mp.bytes = BAD_PUSH; mp.len = sizeof(BAD_PUSH);
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
                  mp.called && strcmp(sreason, "sig_get_thread_id_target") == 0 &&
                  tgt_out_len == sizeof(BAD_PUSH) && memcmp(tgt_out, BAD_PUSH, sizeof(BAD_PUSH)) == 0,
                  "match_ex rejects push target with reason + captured target bytes");

            mp.called = false; mp.ok = false; mp.bytes = NULL; mp.len = 0u;
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
                  mp.called && strcmp(sreason, "sig_get_thread_id_target_prot") == 0,
                  "match_ex rejects non-exec/uncommitted target via probe");

            build_call_nop4_site(site_buf, -0x1005);
            site_buf[8] = 0x01u; /* bad nop4 */
            mp.called = false; mp.ok = true; mp.bytes = TGT_GS58_LEA_DISP32_80; mp.len = sizeof(TGT_GS58_LEA_DISP32_80);
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
                  !mp.called && strcmp(sreason, "sig_get_thread_id") == 0,
                  "match_ex rejects bad nop4 before probing target");

            build_call_nop4_site(site_buf, -0x1005);
            site_buf[41] ^= 0x01u;
            CHECK(rvi_sc_match_get_thread_id_ex(site_buf, 42u, 0x140000000ull + 0x04F61F00u,
                                                mock_target_probe, &mp, &slot, &sreason,
                                                tgt_out, sizeof(tgt_out), &tgt_out_len) == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
                  !mp.called && strcmp(sreason, "sig_get_thread_id") == 0,
                  "match_ex rejects altered tail byte before probing target");

            /* Live VirtualQuery verification on synthetic image: RW rejected, RX push rejected w/ tgt hex, RX leaf accepted */
            uint8_t *live_tgt = fake + 0x04F51F00u; /* -0x10000 from 0x04F61F00 */
            commit_page(fake, 0x04F51F00u, 0x40u);
            memcpy(live_tgt, TGT_GS58_LEA_DISP32_80, sizeof(TGT_GS58_LEA_DISP32_80));
            build_call_nop4_site(site_buf, -0x10005);
            memcpy(fake + 0x04F61F00u, site_buf, 42u);
            CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
                  lay.tid_sites[RVI_SC_TH_GT] == NULL &&
                  strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_thread_id_target_prot") == 0,
                  "live VirtualQuery rejects non-exec RW call_nop4 target");

            DWORD old_tp = 0u;
            memcpy(live_tgt, BAD_PUSH, sizeof(BAD_PUSH));
            CHECK(VirtualProtect(live_tgt, 0x40u, PAGE_EXECUTE_READ, &old_tp) != 0, "flip bad target RX");
            CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
                  lay.tid_sites[RVI_SC_TH_GT] == NULL &&
                  strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_thread_id_target") == 0 &&
                  strlen(rvi_sc_gt_tid_dump_hex()) == 84u &&
                  strncmp(rvi_sc_gt_tid_target_dump_hex(), "5565488b042558000000", 20u) == 0,
                  "live VirtualQuery rejects RX push target with both ram and tgt hex dumps");

            CHECK(VirtualProtect(live_tgt, 0x40u, PAGE_READWRITE, &old_tp) != 0, "flip target RW");
            memcpy(live_tgt, TGT_GS58_LEA_DISP32_80, sizeof(TGT_GS58_LEA_DISP32_80));
            CHECK(VirtualProtect(live_tgt, 0x40u, PAGE_EXECUTE_READ, &old_tp) != 0, "flip valid target RX");
            CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
                  lay.tid_sites[RVI_SC_TH_GT] == fake + 0x03E85810u &&
                  lay.get_thread_id_fn == fake + 0x04F61F00u &&
                  lay.gt_tid_mode == (uint8_t)RVI_SC_GT_MODE_CALL_HOOK &&
                  lay.gt_tid_tls_slot == 16u,
                  "live VirtualQuery accepts RX 17 B gs:[0x58]; lea rax,[rax+0x80]; ret");
            CHECK(VirtualProtect(live_tgt, 0x40u, PAGE_READWRITE, &old_tp) != 0, "restore target RW");
            memcpy(fake + 0x04F61F00u, T_SIG_GET_THREAD_ID, sizeof(T_SIG_GET_THREAD_ID));
        }

        /* Optional tid hooks skipped cleanly on garbage at 0x04F61F00; single tampered site skips ONLY itself */
        uint8_t tramp[42];
        memset(tramp, 0xCC, sizeof(tramp));
        tramp[0] = 0xE9u; tramp[1] = 0x12u; tramp[2] = 0x34u; tramp[3] = 0x56u; tramp[4] = 0x78u;
        memcpy(fake + 0x04F61F00u, tramp, sizeof(tramp));
        CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
              lay.tid_sites[RVI_SC_TH_GT] == NULL && lay.tid_sites[RVI_SC_TH_SCR_TMR] == NULL &&
              lay.get_thread_id_fn == NULL &&
              lay.gt_tid_mode == (uint8_t)RVI_SC_GT_MODE_SKIPPED &&
              strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_thread_id") == 0 &&
              strlen(rvi_sc_gt_tid_dump_hex()) == 84u &&
              strncmp(rvi_sc_gt_tid_dump_hex(), "e912345678cccccccc", 18u) == 0,
              "unrecognized 0x04F61F00 skips all 7 tid hooks cleanly with 42 B hex dump");
        memcpy(fake + 0x04F61F00u, T_SIG_GET_THREAD_ID, sizeof(T_SIG_GET_THREAD_ID));

        uint8_t orig_gt = fake[0x03E85810u];
        fake[0x03E85810u] ^= 0xFFu;
        CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
              lay.tid_sites[RVI_SC_TH_GT] == NULL &&
              lay.tid_sites[RVI_SC_TH_NS] == fake + 0x03E857D0u &&
              lay.tid_sites[RVI_SC_TH_SCR_TMR] == fake + 0x05332A70u &&
              lay.get_thread_id_fn == fake + 0x04F61F00u &&
              lay.gt_tid_mode == (uint8_t)RVI_SC_GT_MODE_DISK &&
              strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_game_timer") == 0 &&
              strlen(rvi_sc_gt_tid_dump_hex()) == 32u &&
              strncmp(rvi_sc_gt_tid_dump_hex(), "a94883ec20", 10u) == 0,
              "tampered 0x03E85810 skips ONLY gt_tid while keeping other 6 tid hooks");
        fake[0x03E85810u] = orig_gt;
    }

    /* 2b. Missing .text section fails closed with pe_no_text_sec */
    {
        uint8_t *sh = fake + 0x100u + 24u + 0xF0u;
        sh[0] = 'X';
        CHECK(!rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
              err != NULL && strcmp(err, "pe_no_text_sec") == 0,
              "reject PE without .text section header");
        sh[0] = '.';
    }

    /* 3. Single-byte mismatch at each critical core+audio site fails closed with exact err + first-16B hex dump */
    uint32_t tamper_rvas[] = {
        0x02226040u, 0x022264D0u, 0x02226710u, 0x04F7B6A0u, 0x02226729u,
        0x022267D8u, 0x0222681Bu, 0x022268AAu, 0x02226927u,
        0x02226741u, 0x02226759u, 0x0222677Du, 0x0222679Cu, 0x022267B3u, 0x0222670Bu,
        0x022266ADu, 0x03E95835u, 0x022593E4u, 0x04C3F1EDu,
        0x00C4A939u, 0x00F521E7u, 0x00F88E79u, 0x01D5D70Eu,
        0x01F68FDDu, 0x02108EBDu, 0x022594A4u, 0x0289D507u,
        0x04C3F13Fu, 0x05A5524Eu, 0x00BB87A7u, 0x02B1CACCu,
        0x04233659u, 0x0423368Du, 0x0423384Bu, 0x04233A27u,
        0x006D8DF1u, 0x05267E6Eu, 0x043A6BE6u, 0x043A6C9Fu
    };
    const char *tamper_errs[] = {
        "sig_step_prologue", "sig_update_prologue", "sig_pause_gate", "sig_is_paused_fn", "sig_e1_read",
        "sig_sys_timer_lea", "sig_cam_timer_lea", "sig_cam_dt_store", "sig_div_site",
        "sig_call0_lea", "sig_call0_e8", "sig_call1_e8", "sig_call2_e8", "sig_call3_e8", "sig_call4_e8",
        "sig_eff_ts_0", "sig_eff_ts_1", "sig_eff_ts_2", "sig_eff_ts_3",
        "sig_eff_ts_4", "sig_eff_ts_5", "sig_eff_ts_6", "sig_eff_ts_7",
        "sig_eff_ts_8", "sig_eff_ts_9", "sig_eff_ts_10", "sig_eff_ts_11",
        "sig_eff_ts_12", "sig_eff_ts_13", "sig_eff_ts_14", "sig_eff_ts_15",
        "sig_cam_blend_0", "sig_cam_blend_1", "sig_cam_blend_2", "sig_cam_blend_3",
        "sig_audio_mix_gate", "sig_audio_sil_gate", "sig_audio_drain_0", "sig_audio_drain_1"
    };
    for (size_t i = 0u; i < sizeof(tamper_rvas) / sizeof(tamper_rvas[0]); ++i) {
        uint8_t orig = fake[tamper_rvas[i]];
        fake[tamper_rvas[i]] ^= 0xFFu;
        bool ok = rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err);
        char expect_b0[3];
        snprintf(expect_b0, sizeof(expect_b0), "%02x", (unsigned)fake[tamper_rvas[i]]);
        CHECK(!ok && err != NULL && strcmp(err, tamper_errs[i]) == 0 &&
              rvi_sc_last_err_rva() == tamper_rvas[i] &&
              strlen(rvi_sc_last_err_hex()) == 32u &&
              strncmp(rvi_sc_last_err_hex(), expect_b0, 2u) == 0,
              tamper_errs[i]);
        fake[tamper_rvas[i]] = orig;
    }

    /* 4. Single-byte mismatch at EVERY div_guard site fails closed with sig_div_guard + rva/hex */
    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT; ++i) {
        uint8_t orig = fake[T_DIV_GUARD[i].rva];
        fake[T_DIV_GUARD[i].rva] ^= 0xFFu;
        bool ok = rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err);
        CHECK(!ok && err != NULL && strcmp(err, "sig_div_guard") == 0 &&
              rvi_sc_last_err_rva() == T_DIV_GUARD[i].rva &&
              strlen(rvi_sc_last_err_hex()) == 32u,
              "tampered div_guard site rejected with rva and 16 B hex dump");
        fake[T_DIV_GUARD[i].rva] = orig;
    }

    VirtualFree(fake, 0u, MEM_RELEASE);
}

static void test_rel32_and_stub_encodings_and_live_exec(void) {
    /* 1. rel32 range checks */
    int32_t rel = 0;
    CHECK(rvi_sc_rel32_fits(0x100000000ull, 0x100000000ull + (uintptr_t)INT32_MAX, &rel) && rel == INT32_MAX,
          "rel32 accepts exact INT32_MAX");
    CHECK(!rvi_sc_rel32_fits(0x100000000ull, 0x100000000ull + (uintptr_t)INT32_MAX + 1u, &rel),
          "rel32 rejects INT32_MAX + 1");
    CHECK(rvi_sc_rel32_fits(0x200000000ull, 0x200000000ull - ((uintptr_t)INT32_MAX + 1u), &rel) && rel == INT32_MIN,
          "rel32 accepts exact INT32_MIN");
    CHECK(!rvi_sc_rel32_fits(0x200000000ull, 0x200000000ull - ((uintptr_t)INT32_MAX + 2u), &rel),
          "rel32 rejects INT32_MIN - 1");

    /* 2. Encode stubs against synthetic PE + cave */
    uint8_t *fake = alloc_fake_game_image();
    CHECK(fake != NULL, "alloc fake PE for stub encoding test");
    if (!fake) return;

    const char *err = NULL;
    rvi_sc_layout lay;
    CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err), "verify fake PE for stubs");

    uint8_t *cave = (uint8_t *)VirtualAlloc(NULL, RVI_SC_CAVE_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    /* Reallocate near fake image if Windows placed it >2 GiB away. */
    int32_t check_rel = 0;
    if (cave && !rvi_sc_rel32_fits((uintptr_t)lay.call_sites[0] + 5u, (uintptr_t)cave, &check_rel)) {
        VirtualFree(cave, 0u, MEM_RELEASE);
        cave = NULL;
        uintptr_t base_try = ((uintptr_t)fake + RVI_SC_EXPECTED_IMAGE_SIZE + 0x10000ull) & ~(uintptr_t)0xFFFFull;
        for (int tries = 0; tries < 256 && !cave; ++tries) {
            cave = (uint8_t *)VirtualAlloc((LPVOID)(base_try + (uintptr_t)tries * 0x100000ull),
                                           RVI_SC_CAVE_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
        }
    }
    CHECK(cave != NULL, "alloc cave within +-2 GiB of synthetic PE");
    if (!cave) {
        VirtualFree(fake, 0u, MEM_RELEASE);
        return;
    }

    volatile int32_t frozen_flag = 0;
    volatile int32_t audio_frozen_flag = 0;
    rvi_sc_stub_offsets offs;
    rvi_sc_patch_backup bak;
    uintptr_t dummy_detour = (uintptr_t)&fake_orig_step_timer;
    uintptr_t dummy_tid_detours[RVI_SC_TID_HOOK_COUNT];
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        dummy_tid_detours[i] = dummy_detour + (i + 1u) * 16u;
    }

    CHECK(!rvi_sc_encode_stubs(cave, 32u, (uintptr_t)cave, &lay, dummy_detour, dummy_tid_detours,
                               &frozen_flag, &audio_frozen_flag, &offs, &bak, &err) &&
          strcmp(err, "cave_too_small") == 0,
          "reject cave_too_small");
    CHECK(!rvi_sc_encode_stubs(cave, RVI_SC_CAVE_SIZE, (uintptr_t)fake + 0x100000000ull,
                               &lay, dummy_detour, dummy_tid_detours,
                               &frozen_flag, &audio_frozen_flag, &offs, &bak, &err) &&
          strcmp(err, "rel32_call_overflow") == 0,
          "reject >2 GiB cave rel32 overflow");

    CHECK(rvi_sc_encode_stubs(cave, RVI_SC_CAVE_SIZE, (uintptr_t)cave, &lay, dummy_detour, dummy_tid_detours,
                              &frozen_flag, &audio_frozen_flag, &offs, &bak, &err),
          "encode all stubs cleanly");

    /* Check step_stub: FF 25 00 00 00 00 <u64 detour> */
    CHECK(cave[0] == 0xFF && cave[1] == 0x25 && rd_i32(cave + 2) == 0 && rd_u64(cave + 6) == dummy_detour,
          "step_stub exact 14 B indirect jump");

    /* Check all 5 E8 rel32 call patches point exactly to cave + step_off */
    for (int i = 0; i < 5; ++i) {
        uintptr_t src_next = (uintptr_t)lay.call_sites[i] + 5u;
        uintptr_t dst = src_next + (intptr_t)rd_i32(bak.call_patched[i] + 1u);
        CHECK(bak.call_patched[i][0] == 0xE8 && dst == (uintptr_t)(cave + offs.step_off),
              "E8 call patch resolves to step_stub");
    }

    /* Check div patch: E9 rel32 + 5x 0x90, and return JMP lands at div_site + 10 */
    {
        uintptr_t div_stub = (uintptr_t)(cave + offs.div_off);
        uintptr_t to_stub = (uintptr_t)lay.div_site + 5u + (intptr_t)rd_i32(bak.div_patched + 1u);
        uintptr_t ret_to = div_stub + 38u + (intptr_t)rd_i32(cave + offs.div_off + 34u);
        CHECK(bak.div_patched[0] == 0xE9 &&
              bak.div_patched[5] == 0x90 && bak.div_patched[6] == 0x90 &&
              bak.div_patched[7] == 0x90 && bak.div_patched[8] == 0x90 &&
              bak.div_patched[9] == 0x90 &&
              to_stub == div_stub &&
              ret_to == (uintptr_t)lay.div_site + 10u &&
              cave[offs.div_off + 33u] == 0xE9,
              "div_stub E9 + 5xNOP and return jump exact");
    }

    /* Check all 16 eff_ts + 4 cam_blend + 74 div_guard + 2 audio + 2 audio_drain + 7 tid stubs fit inside 16384 B cave */
    printf("cave_total_bytes=%zu (cap=%u)\n", offs.total_bytes, RVI_SC_CAVE_SIZE);
    CHECK(offs.total_bytes == 6864u && offs.total_bytes <= RVI_SC_CAVE_SIZE,
          "all 111 patched sites fit inside 16384 B cave (6864 B)");
    for (int i = 0; i < 16; ++i) {
        size_t slen = T_EFF[i].len;
        size_t stub_len = (T_EFF[i].kind == 1u) ? 50u : (T_EFF[i].kind == 2u) ? 48u : 46u;
        uintptr_t es = (uintptr_t)(cave + offs.eff_ts_off[i]);
        uintptr_t to_stub = (uintptr_t)lay.eff_ts_sites[i] + 5u + (intptr_t)rd_i32(bak.eff_ts_patched[i] + 1u);
        uintptr_t ret_to = es + stub_len + (intptr_t)rd_i32(cave + offs.eff_ts_off[i] + stub_len - 4u);
        bool nops_ok = true;
        for (size_t k = 5u; k < slen; ++k) {
            if (bak.eff_ts_patched[i][k] != 0x90) nops_ok = false;
        }
        bool enc_ok = true;
        if (T_EFF[i].kind == 0u) {
            uint8_t expect_vex = (i == 0) ? 0x7Au : 0xFAu;
            uint8_t expect_modrm = (i == 8) ? 0x08u : 0x00u;
            enc_ok = (cave[offs.eff_ts_off[i] + 0x24u] == expect_vex &&
                      cave[offs.eff_ts_off[i] + 0x26u] == expect_modrm);
        }
        CHECK(bak.eff_ts_len[i] == slen &&
              bak.eff_ts_patched[i][0] == 0xE9 && nops_ok &&
              to_stub == es &&
              ret_to == (uintptr_t)lay.eff_ts_sites[i] + slen &&
              enc_ok,
              "eff_ts_stub E9 + NOPs, encoding, and return jump exact");
    }

    /* Check all 4 cam_blend patches: E9 rel32 + 3x NOP, ModRM, and return JMP lands at site + 8 */
    for (int i = 0; i < (int)RVI_SC_CAM_BLEND_COUNT; ++i) {
        uintptr_t bs = (uintptr_t)(cave + offs.cam_blend_off[i]);
        uintptr_t to_stub = (uintptr_t)lay.cam_blend_sites[i] + 5u + (intptr_t)rd_i32(bak.cam_blend_patched[i] + 1u);
        uintptr_t ret_to = bs + 50u + (intptr_t)rd_i32(cave + offs.cam_blend_off[i] + 0x2Eu);
        CHECK(bak.cam_blend_patched[i][0] == 0xE9 &&
              bak.cam_blend_patched[i][5] == 0x90 &&
              bak.cam_blend_patched[i][6] == 0x90 &&
              bak.cam_blend_patched[i][7] == 0x90 &&
              to_stub == bs &&
              ret_to == (uintptr_t)lay.cam_blend_sites[i] + 8u &&
              cave[offs.cam_blend_off[i] + 0x27u] == 0xC5u &&
              cave[offs.cam_blend_off[i] + 0x28u] == 0xFAu &&
              cave[offs.cam_blend_off[i] + 0x29u] == 0x10u &&
              cave[offs.cam_blend_off[i] + 0x2Au] == T_CAM_BLEND[i].expect_modrm_rax,
              "cam_blend_stub E9 + 3xNOP, vmovss encoding, and return jump exact");
    }

    /* Check all 74 div_guard patches: E9 rel32 + NOPs, return JMP, and tail relocation */
    for (int i = 0; i < (int)RVI_SC_DIV_GUARD_COUNT; ++i) {
        size_t slen = T_DIV_GUARD[i].len;
        size_t stub_len = offs.div_guard_len[i];
        uintptr_t gs = (uintptr_t)(cave + offs.div_guard_off[i]);
        uintptr_t to_stub = (uintptr_t)lay.div_guard_sites[i] + 5u + (intptr_t)rd_i32(bak.div_guard_patched[i] + 1u);
        uintptr_t ret_to = gs + stub_len + (intptr_t)rd_i32(cave + offs.div_guard_off[i] + stub_len - 4u);
        bool nops_ok = true;
        for (size_t k = 5u; k < slen; ++k) {
            if (bak.div_guard_patched[i][k] != 0x90u) nops_ok = false;
        }
        bool tail_ok = true;
        if (T_DIV_GUARD[i].tail_kind == TTAIL_CALL) {
            size_t tpos = offs.div_guard_off[i] + stub_len - 10u;
            uintptr_t ctgt = (uintptr_t)(cave + tpos + 5u) + (intptr_t)rd_i32(cave + tpos + 1u);
            tail_ok = (cave[tpos] == 0xE8u && ctgt == (uintptr_t)(fake + T_DIV_GUARD[i].tail_tgt_rva));
        } else if (T_DIV_GUARD[i].tail_kind == TTAIL_RIP) {
            size_t tlen = slen - (size_t)T_DIV_GUARD[i].pre_len - (size_t)T_DIV_GUARD[i].div_len;
            size_t tpos = offs.div_guard_off[i] + stub_len - 5u - tlen;
            uintptr_t rtgt = (uintptr_t)(cave + tpos + tlen) + (intptr_t)rd_i32(cave + tpos + T_DIV_GUARD[i].tail_disp_off);
            tail_ok = (rtgt == (uintptr_t)(fake + T_DIV_GUARD[i].tail_tgt_rva));
        }
        CHECK(bak.div_guard_len[i] == slen &&
              bak.div_guard_patched[i][0] == 0xE9u && nops_ok &&
              to_stub == gs &&
              cave[offs.div_guard_off[i] + stub_len - 5u] == 0xE9u &&
              ret_to == (uintptr_t)lay.div_guard_sites[i] + slen &&
              tail_ok,
              "div_guard_stub E9 + NOPs, return jump, and tail reloc exact");
    }

    /* Check both 6 B audio gate patches + 32 B stubs */
    for (int i = 0; i < (int)RVI_SC_AUDIO_GATE_COUNT; ++i) {
        uintptr_t as = (uintptr_t)(cave + offs.audio_gate_off[i]);
        uintptr_t to_stub = (uintptr_t)lay.audio_gate_sites[i] + 5u + (intptr_t)rd_i32(bak.audio_gate_patched[i] + 1u);
        uintptr_t ret_to = as + 32u + (intptr_t)rd_i32(cave + offs.audio_gate_off[i] + 0x1Cu);
        CHECK(bak.audio_gate_patched[i][0] == 0xE9u &&
              bak.audio_gate_patched[i][5] == 0x90u &&
              to_stub == as &&
              cave[offs.audio_gate_off[i] + 0x1Bu] == 0xE9u &&
              ret_to == (uintptr_t)lay.audio_gate_sites[i] + 6u,
              "audio_gate_stub E9 + NOP and return jump exact");
    }

    /* Check both 7 B audio drain-gate patches + 48 B (41 B body) stubs */
    for (int i = 0; i < (int)RVI_SC_AUDIO_DRAIN_COUNT; ++i) {
        size_t dof = offs.audio_drain_off[i];
        uintptr_t ds = (uintptr_t)(cave + dof);
        uintptr_t to_stub = (uintptr_t)lay.audio_drain_sites[i] + 5u + (intptr_t)rd_i32(bak.audio_drain_patched[i] + 1u);
        uintptr_t ft_fz = ds + 0x18u + (intptr_t)rd_i32(cave + dof + 0x14u);
        uintptr_t skip_to = ds + 0x24u + (intptr_t)rd_i32(cave + dof + 0x20u);
        uintptr_t ft_uf = ds + 0x29u + (intptr_t)rd_i32(cave + dof + 0x25u);
        CHECK(bak.audio_drain_patched[i][0] == 0xE9u &&
              bak.audio_drain_patched[i][5] == 0x90u &&
              bak.audio_drain_patched[i][6] == 0x90u &&
              to_stub == ds &&
              cave[dof + 0x13u] == 0xE9u && ft_fz == (uintptr_t)lay.audio_drain_sites[i] + 7u &&
              cave[dof + 0x1Eu] == 0x0Fu && cave[dof + 0x1Fu] == 0x82u &&
              skip_to == (uintptr_t)(fake + T_AUDIO_DRAIN_SKIPS[i]) &&
              cave[dof + 0x24u] == 0xE9u && ft_uf == (uintptr_t)lay.audio_drain_sites[i] + 7u,
              "audio_drain_stub E9 + 2xNOP, frozen/unfrozen fallthrough and 0F 82 skip target exact");
    }

    /* Check all 7 optional tid timer bypass detours + orig trampolines */
    for (int i = 0; i < (int)RVI_SC_TID_HOOK_COUNT; ++i) {
        size_t plen = (size_t)T_TID_SPECS[i].patch_len;
        uintptr_t td = (uintptr_t)(cave + offs.tid_detour_off[i]);
        uintptr_t to = (uintptr_t)(cave + offs.tid_orig_off[i]);
        uintptr_t to_stub = (uintptr_t)lay.tid_sites[i] + 5u + (intptr_t)rd_i32(bak.tid_patched[i] + 1u);
        uintptr_t ret_to = to + plen + 5u + (intptr_t)rd_i32(cave + offs.tid_orig_off[i] + plen + 1u);
        bool nops_ok = true;
        for (size_t k = 5u; k < plen; ++k) {
            if (bak.tid_patched[i][k] != 0x90u) nops_ok = false;
        }
        CHECK(bak.tid_len[i] == plen &&
              bak.tid_patched[i][0] == 0xE9u && nops_ok && to_stub == td &&
              cave[offs.tid_detour_off[i]] == 0xFFu && cave[offs.tid_detour_off[i] + 1u] == 0x25u &&
              rd_i32(cave + offs.tid_detour_off[i] + 2u) == 0 &&
              rd_u64(cave + offs.tid_detour_off[i] + 6u) == dummy_tid_detours[i] &&
              memcmp(cave + offs.tid_orig_off[i], T_TID_SPECS[i].sig, plen) == 0 &&
              cave[offs.tid_orig_off[i] + plen] == 0xE9u &&
              ret_to == (uintptr_t)lay.tid_sites[i] + plen,
              "tid_detour_stub + tid_orig_stub E9 + NOPs and return jump exact");
    }

#if defined(__x86_64__) && defined(__GNUC__)
    /* 3. LIVE x86-64 execution of generated div_stub and eff_ts_stubs! */
    DWORD oldp = 0u;
    CHECK(VirtualProtect(cave, RVI_SC_CAVE_SIZE, PAGE_EXECUTE_READ, &oldp) != 0, "flip cave RX");
    FlushInstructionCache(GetCurrentProcess(), cave, RVI_SC_CAVE_SIZE);

    /* Place a single `ret` (0xC3) at div_site+10 and each eff_ts_site+8 so `call stub` returns cleanly! */
    DWORD dummy_p = 0u;
    lay.div_site[10] = 0xC3;
    VirtualProtect(lay.div_site, 16u, PAGE_EXECUTE_READWRITE, &dummy_p);
    FlushInstructionCache(GetCurrentProcess(), lay.div_site, 16u);
    for (int i = 0; i < 16; ++i) {
        lay.eff_ts_sites[i][T_EFF[i].len] = 0xC3;
        VirtualProtect(lay.eff_ts_sites[i], 16u, PAGE_EXECUTE_READWRITE, &dummy_p);
        FlushInstructionCache(GetCurrentProcess(), lay.eff_ts_sites[i], 16u);
    }
    for (int i = 0; i < (int)RVI_SC_CAM_BLEND_COUNT; ++i) {
        lay.cam_blend_sites[i][8] = 0xC3;
        VirtualProtect(lay.cam_blend_sites[i], 16u, PAGE_EXECUTE_READWRITE, &dummy_p);
        FlushInstructionCache(GetCurrentProcess(), lay.cam_blend_sites[i], 16u);
    }
    for (int i = 0; i < (int)RVI_SC_DIV_GUARD_COUNT; ++i) {
        lay.div_guard_sites[i][T_DIV_GUARD[i].len] = 0xC3;
        VirtualProtect(lay.div_guard_sites[i], 16u, PAGE_EXECUTE_READWRITE, &dummy_p);
        FlushInstructionCache(GetCurrentProcess(), lay.div_guard_sites[i], 16u);
    }
    /* TAIL_CALL target (0x00830BB0): lock inc dword ptr [r15]; ret (preserves rax/flags/xmm) */
    {
        uint8_t *ct = fake + 0x00830BB0u;
        ct[0] = 0xF0u; ct[1] = 0x41u; ct[2] = 0xFFu; ct[3] = 0x07u; ct[4] = 0xC3u;
        VirtualProtect(ct, 16u, PAGE_EXECUTE_READWRITE, &dummy_p);
        FlushInstructionCache(GetCurrentProcess(), ct, 16u);
    }
    *(float *)(fake + 0x05FC6F08u) = 1.0f;
    *(float *)(fake + 0x05FC6F10u) = 0.0f; /* abs mask */
    *(float *)(fake + 0x06159E20u) = 0.5f;

    /* Call div_stub via tiny helper matching the exact stack frame offset `[rsp+0x30]`. */
    uint8_t *runner = (uint8_t *)VirtualAlloc(NULL, 4096u, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    CHECK(runner != NULL, "alloc live stub runner");
    if (runner) {
        /*
         * float run_div(void *stub, float num, float den, uint64_t *out_rax, uint64_t *out_cf, float *out_xmm6_after)
         * rcx=stub, xmm1=num, xmm2=den, r9=out_rax, [rsp+0x28]=out_cf, [rsp+0x30]=out_xmm6_after
         */
        float test_nums[5] = { 1.0f, 1.0f, 1.0f, 1.0f, 1.0f };
        float test_dens[5] = { 0.0f, -0.0f, 0.0f, -0.0f, 0.016f };
        uint32_t den_bits_override[5] = { 0x00000000u, 0x80000000u, 0x00000001u, 0x807FFFFFu, 0u };
        uint32_t expect_bits[5] = { 0x00000000u, 0x00000000u, 0x00000000u, 0x00000000u, 0u };
        memcpy(&den_bits_override[4], &test_dens[4], 4u);
        memcpy(&test_dens[2], &den_bits_override[2], 4u);
        memcpy(&test_dens[3], &den_bits_override[3], 4u);
        float s = test_nums[4] / test_dens[4];
        memcpy(&expect_bits[4], &s, 4u);

        for (int ti = 0; ti < 5; ++ti) {
            _Alignas(16) struct {
                float     num;
                float     den;
                float     s6;
                float     pad;
                float     out_res;
                float     got_xmm6;
                uint64_t  rax_out;
                uint64_t  cf_out;
                uintptr_t stub_addr;
            } ctx;
            memset(&ctx, 0, sizeof(ctx));
            ctx.num = test_nums[ti];
            ctx.den = test_dens[ti];
            ctx.s6 = 7.25f;
            ctx.out_res = -99.0f;
            ctx.stub_addr = (uintptr_t)(cave + offs.div_off);

            /* Inside div_stub, vmovaps xmm6, [rsp+0x30] requires rsp_at_stub % 16 == 0.
             * Use r10 to hold &ctx so rsp adjustments never break GCC memory operands. */
            __asm__ volatile (
                "push %%rbp\n\t"
                "mov %%rsp, %%rbp\n\t"
                "mov %[ctx], %%r10\n\t"
                "and $-16, %%rsp\n\t"
                "sub $0x58, %%rsp\n\t"
                "vmovss 8(%%r10), %%xmm0\n\t"
                "vmovaps %%xmm0, 0x28(%%rsp)\n\t"
                "vmovss 0(%%r10), %%xmm6\n\t"
                "vmovss 4(%%r10), %%xmm0\n\t"
                "movabs $0x1122334455667788, %%rax\n\t"
                "stc\n\t"
                "call *40(%%r10)\n\t"
                "setc %%cl\n\t"
                "movzx %%cl, %%ecx\n\t"
                "mov %%rcx, 32(%%r10)\n\t"
                "mov %%rax, 24(%%r10)\n\t"
                "vmovss %%xmm0, 16(%%r10)\n\t"
                "vmovss %%xmm6, 20(%%r10)\n\t"
                "mov %%rbp, %%rsp\n\t"
                "pop %%rbp\n\t"
                :
                : [ctx] "r" (&ctx)
                : "rax", "rcx", "r10", "cc", "memory", "xmm0", "xmm6"
            );
            uint32_t res_bits = 0u;
            memcpy(&res_bits, &ctx.out_res, 4u);
            CHECK(res_bits == expect_bits[ti], "div_stub live result exact (+0/-0/subnormal -> +0, 0.016 -> 62.5)");
            CHECK(ctx.got_xmm6 == 7.25f, "div_stub live vmovaps xmm6,[rsp+0x30] exact");
            CHECK(ctx.rax_out == 0x1122334455667788ULL && ctx.cf_out == 1u, "div_stub preserves rax & CF");
        }

        /* Live test ALL 16 eff_ts_stubs (xmm8, xmm0, xmm1, mov eax, mov imm32) for frozen=0 and frozen=1 */
        for (int i = 0; i < 16; ++i) {
            float *eff_p = (float *)lay.eff_ts_ptr;
            struct {
                float     val;
                float     reg_after;
                uint64_t  rax_out;
                uint64_t  cf_out;
                uintptr_t stub_addr;
                uint32_t  eax_in;
                uint32_t  rcx_after;
            } ectx;
            memset(&ectx, 0, sizeof(ectx));
            ectx.val = 0.375f;
            memcpy(&ectx.eax_in, &ectx.val, 4u);
            ectx.stub_addr = (uintptr_t)(cave + offs.eff_ts_off[i]);

            for (int fz = 0; fz <= 1; ++fz) {
                *eff_p = (fz == 0) ? -1.0f : 0.99f;
                frozen_flag = fz;
                ectx.reg_after = 0.0f;
                ectx.rax_out = 0u;
                ectx.cf_out = 0u;
                ectx.rcx_after = 0u;
                if (T_EFF[i].kind == 0u && i == 0) {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "vmovss 0(%%r10), %%xmm8\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        "vmovss %%xmm8, 4(%%r10)\n\t"
                        :
                        : [ctx] "r" (&ectx)
                        : "rax", "rcx", "r10", "cc", "memory", "xmm8"
                    );
                } else if (T_EFF[i].kind == 0u && i == 8) {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "vmovss 0(%%r10), %%xmm1\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        "vmovss %%xmm1, 4(%%r10)\n\t"
                        :
                        : [ctx] "r" (&ectx)
                        : "rax", "rcx", "r10", "cc", "memory", "xmm1"
                    );
                } else if (T_EFF[i].kind == 0u) {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "vmovss 0(%%r10), %%xmm0\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        "vmovss %%xmm0, 4(%%r10)\n\t"
                        :
                        : [ctx] "r" (&ectx)
                        : "rax", "rcx", "r10", "cc", "memory", "xmm0"
                    );
                } else if (T_EFF[i].kind == 1u) {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "movabs $0xCAFEBABE00000000, %%rax\n\t"
                        "mov 32(%%r10), %%ecx\n\t"
                        "or %%rcx, %%rax\n\t"
                        "mov $0x12345678, %%ecx\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "mov %%ecx, 36(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        :
                        : [ctx] "r" (&ectx)
                        : "rax", "rcx", "r10", "cc", "memory"
                    );
                } else {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        :
                        : [ctx] "r" (&ectx)
                        : "rax", "rcx", "r10", "cc", "memory"
                    );
                }
                float expect_eff = (fz == 1) ? 0.0f : (T_EFF[i].kind == 2u ? 1.0f : 0.375f);
                bool ok = (*eff_p == expect_eff && ectx.cf_out == 1u);
                if (T_EFF[i].kind == 0u) {
                    ok = ok && (ectx.reg_after == 0.375f && ectx.rax_out == 0xCAFEBABEDEADBEEFULL);
                } else if (T_EFF[i].kind == 1u) {
                    ok = ok && (ectx.rax_out == (0xCAFEBABE00000000ULL | (uint64_t)ectx.eax_in) &&
                                ectx.rcx_after == 0x12345678u);
                } else {
                    ok = ok && (ectx.rax_out == 0xCAFEBABEDEADBEEFULL);
                }
                CHECK(ok,
                      (fz == 0)
                          ? "eff_ts_stub unfrozen stores expected value and preserves regs/CF"
                          : "eff_ts_stub frozen writes 0.0f and preserves regs/CF");
            }
        }

        /* Live test ALL 4 cam_blend_stubs (xmm1, xmm0, xmm7, xmm7) for frozen=0 (ns_dt) and frozen=1 (cam_dt) */
        for (int i = 0; i < (int)RVI_SC_CAM_BLEND_COUNT; ++i) {
            *(float *)lay.ns_dt_ptr = 0.004125f;
            *(float *)lay.cam_dt_ptr = 0.01675f;
            _Alignas(16) struct {
                float     sentinel;
                float     reg_after;
                uint64_t  rax_out;
                uint64_t  cf_out;
                uintptr_t stub_addr;
                uint32_t  xmm_out[4];
            } bctx;
            memset(&bctx, 0, sizeof(bctx));
            bctx.sentinel = -999.0f;
            bctx.stub_addr = (uintptr_t)(cave + offs.cam_blend_off[i]);

            for (int fz = 0; fz <= 1; ++fz) {
                frozen_flag = fz;
                bctx.reg_after = -1.0f;
                bctx.rax_out = 0u;
                bctx.cf_out = 0u;
                bctx.xmm_out[0] = 0xFFFFFFFFu;
                bctx.xmm_out[1] = 0xFFFFFFFFu;
                bctx.xmm_out[2] = 0xFFFFFFFFu;
                bctx.xmm_out[3] = 0xFFFFFFFFu;
                if (i == 0) {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "vbroadcastss 0(%%r10), %%xmm1\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        "vmovups %%xmm1, 32(%%r10)\n\t"
                        :
                        : [ctx] "r" (&bctx)
                        : "rax", "rcx", "r10", "cc", "memory", "xmm1"
                    );
                } else if (i == 1) {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "vbroadcastss 0(%%r10), %%xmm0\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        "vmovups %%xmm0, 32(%%r10)\n\t"
                        :
                        : [ctx] "r" (&bctx)
                        : "rax", "rcx", "r10", "cc", "memory", "xmm0"
                    );
                } else {
                    __asm__ volatile (
                        "mov %[ctx], %%r10\n\t"
                        "vbroadcastss 0(%%r10), %%xmm7\n\t"
                        "movabs $0xCAFEBABEDEADBEEF, %%rax\n\t"
                        "stc\n\t"
                        "call *24(%%r10)\n\t"
                        "setc %%cl\n\t"
                        "movzx %%cl, %%ecx\n\t"
                        "mov %%rcx, 16(%%r10)\n\t"
                        "mov %%rax, 8(%%r10)\n\t"
                        "vmovups %%xmm7, 32(%%r10)\n\t"
                        :
                        : [ctx] "r" (&bctx)
                        : "rax", "rcx", "r10", "cc", "memory", "xmm7"
                    );
                }
                float got = 0.0f;
                memcpy(&got, &bctx.xmm_out[0], 4u);
                float expect = (fz == 1) ? 0.01675f : 0.004125f;
                CHECK(got == expect &&
                      bctx.xmm_out[1] == 0u &&
                      bctx.xmm_out[2] == 0u &&
                      bctx.xmm_out[3] == 0u &&
                      bctx.rax_out == 0xCAFEBABEDEADBEEFULL &&
                      bctx.cf_out == 1u,
                      (fz == 0)
                          ? "cam_blend_stub unfrozen loads ns_dt (0x0A943774), zeroes upper lanes, preserves rax/CF"
                          : "cam_blend_stub frozen loads cam_dt (0x0A958364), zeroes upper lanes, preserves rax/CF");
            }
        }

        /* Live test ALL 74 div_guard_stubs across ALL 6 cases:
         *   0: frozen=1, denom=+0.0f    -> exact safe +0.0f (or finite 0.0f for vrcpps)
         *   1: frozen=1, denom=-0.0f    -> exact safe +0.0f
         *   2: frozen=1, denom=0x00000001 (denormal) -> exact safe +0.0f
         *   3: frozen=1, denom=0.016f   -> exact retail quotient (or 1/0.016f approx)
         *   4: frozen=0, denom=+0.0f    -> exact retail +INF (bit-identical unfrozen!)
         *   5: frozen=0, denom=0.016f   -> exact retail quotient
         * Checks GPRs (rax, rbx), CF, zeroed scratch stores, TAIL_CALL execution, and XMM lanes! */
        {
            uint8_t *scratch = (uint8_t *)VirtualAlloc(NULL, 4096u, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
            CHECK(scratch != NULL, "alloc scratch page for 74 div_guard live tests");
            if (scratch) {
                typedef void (*dg_run_fn)(void *stub, uint32_t xmm_state[16][4], uint8_t *scr, uint32_t *call_cnt, uint64_t *out_rax, uint64_t *out_cf, uint64_t *out_rbx);
                /* Build a single generic runner in `runner` that loads xmm0..xmm15 from rdx, sets rbx/rsi/rdi/rcx/rbp=r8,
                 * r15=r9, reserves 0x60 bytes aligned stack, sets rax=0xCAFEBABEDEADBEEF + stc, calls rcx(stub),
                 * then saves xmm0..xmm15, rax, rbx, CF back! */
                size_t rp = 0u;
                uint8_t *c = runner;
                DWORD rprot = 0u;
                VirtualProtect(runner, 4096u, PAGE_READWRITE, &rprot);
                /* Win64 args: rcx=stub, rdx=xmm_state, r8=scratch, r9=call_cnt,
                 * [rsp+0x28]=out_rax, [rsp+0x30]=out_cf, [rsp+0x38]=out_rbx */
                /* push rbp; push rbx; push rsi; push rdi; push r12; push r13; push r14; push r15 (8 pushes -> rsp 16-aligned!) */
                const uint8_t pro[] = { 0x55,0x53,0x56,0x57,0x41,0x54,0x41,0x55,0x41,0x56,0x41,0x57 };
                memcpy(c + rp, pro, sizeof(pro)); rp += sizeof(pro);
                /* Note: 8 pushes = 0x40 bytes, so original [rsp+0x28] is now at [rsp+0x68], etc. */
                /* mov r12, rcx (stub); mov r13, rdx (xmm_state); mov r14, r8 (scratch); mov r15, r9 (call_cnt) */
                const uint8_t sv[] = { 0x49,0x89,0xCC, 0x49,0x89,0xD5, 0x4D,0x89,0xC6, 0x4D,0x89,0xCF };
                memcpy(c + rp, sv, sizeof(sv)); rp += sizeof(sv);
                /* Reserve 0x120 bytes (stays 16-byte aligned!) and preserve callee-saved xmm6..xmm15
                 * per Win64 ABI (gcc -O2 hoists loop-invariant vector constants into xmm6..xmm15!). */
                const uint8_t sub_sp[] = { 0x48,0x81,0xEC,0x20,0x01,0x00,0x00 };
                memcpy(c + rp, sub_sp, sizeof(sub_sp)); rp += sizeof(sub_sp);
                /* Save xmm6..xmm15 to [rsp+0x70 + (r-6)*16] */
                for (uint8_t r = 6u; r < 16u; ++r) {
                    uint8_t rex_r = (r < 8u) ? 0x80u : 0x00u;
                    c[rp++] = 0xC4u;
                    c[rp++] = (uint8_t)(rex_r | 0x61u);
                    c[rp++] = 0x7Au;
                    c[rp++] = 0x7Fu;
                    c[rp++] = (uint8_t)(0x80u | ((r & 7u) << 3) | 0x04u);
                    c[rp++] = 0x24u;
                    uint32_t disp = 0x70u + (uint32_t)(r - 6u) * 16u;
                    memcpy(c + rp, &disp, 4u); rp += 4u;
                }
                /* Clear [rsp+0x20..0x40] (used by vmovaps xmm0,[rsp+0x20] and mov [rsp+0x38],rax) */
                for (uint8_t off = 0x20u; off <= 0x40u; off += 8u) {
                    const uint8_t clr[] = { 0x48,0xC7,0x44,0x24,off,0,0,0,0 };
                    memcpy(c + rp, clr, sizeof(clr)); rp += sizeof(clr);
                }
                /* Load xmm0..xmm15 from [r13 + reg*16]: vmovdqu xmmN, [r13 + disp] */
                for (uint8_t r = 0u; r < 16u; ++r) {
                    uint8_t rex_r = (r < 8u) ? 0x80u : 0x00u;
                    c[rp++] = 0xC4u;
                    c[rp++] = (uint8_t)(rex_r | 0x41u); /* X=1, B=0 (r13), mmmmm=1 */
                    c[rp++] = 0x7Au; /* F3 = vmovdqu */
                    c[rp++] = 0x6Fu;
                    c[rp++] = (uint8_t)(0x80u | ((r & 7u) << 3) | 0x05u); /* mod=10 (disp32), rm=5 (r13) */
                    uint32_t disp = (uint32_t)r * 16u;
                    memcpy(c + rp, &disp, 4u); rp += 4u;
                }
                /* mov rbx, r14; mov rsi, r14; mov rdi, r14; mov rcx, r14; mov rbp, r14 */
                const uint8_t set_regs[] = {
                    0x4C,0x89,0xF3, 0x4C,0x89,0xF6, 0x4C,0x89,0xF7, 0x4C,0x89,0xF1, 0x4C,0x89,0xF5
                };
                memcpy(c + rp, set_regs, sizeof(set_regs)); rp += sizeof(set_regs);
                /* movabs rax, 0xCAFEBABEDEADBEEF; stc; call r12 */
                c[rp++] = 0x48u; c[rp++] = 0xB8u;
                uint64_t rax_sent = 0xCAFEBABEDEADBEEFULL;
                memcpy(c + rp, &rax_sent, 8u); rp += 8u;
                c[rp++] = 0xF9u; /* stc */
                c[rp++] = 0x41u; c[rp++] = 0xFFu; c[rp++] = 0xD4u; /* call r12 */
                /* Store CF in r11b, save rax in rdx, save rbx in rcx (preserve r13/r14/r15/rsp!) */
                const uint8_t cap_g[] = {
                    0x41,0x0F,0x92,0xC3,       /* setc r11b */
                    0x45,0x0F,0xB6,0xDB,       /* movzx r11d, r11b */
                    0x48,0x89,0xC2,            /* mov rdx, rax */
                    0x48,0x89,0xD9             /* mov rcx, rbx */
                };
                memcpy(c + rp, cap_g, sizeof(cap_g)); rp += sizeof(cap_g);
                /* Save xmm0..xmm15 back to [r13 + reg*16]: vmovdqu [r13 + disp], xmmN */
                for (uint8_t r = 0u; r < 16u; ++r) {
                    uint8_t rex_r = (r < 8u) ? 0x80u : 0x00u;
                    c[rp++] = 0xC4u;
                    c[rp++] = (uint8_t)(rex_r | 0x41u);
                    c[rp++] = 0x7Au;
                    c[rp++] = 0x7Fu;
                    c[rp++] = (uint8_t)(0x80u | ((r & 7u) << 3) | 0x05u);
                    uint32_t disp = (uint32_t)r * 16u;
                    memcpy(c + rp, &disp, 4u); rp += 4u;
                }
                /* Restore callee-saved xmm6..xmm15 from [rsp+0x70 + (r-6)*16] */
                for (uint8_t r = 6u; r < 16u; ++r) {
                    uint8_t rex_r = (r < 8u) ? 0x80u : 0x00u;
                    c[rp++] = 0xC4u;
                    c[rp++] = (uint8_t)(rex_r | 0x61u);
                    c[rp++] = 0x7Au;
                    c[rp++] = 0x6Fu;
                    c[rp++] = (uint8_t)(0x80u | ((r & 7u) << 3) | 0x04u);
                    c[rp++] = 0x24u;
                    uint32_t disp = 0x70u + (uint32_t)(r - 6u) * 16u;
                    memcpy(c + rp, &disp, 4u); rp += 4u;
                }
                /* add rsp, 0x120 */
                const uint8_t add_sp[] = { 0x48,0x81,0xC4,0x20,0x01,0x00,0x00 };
                memcpy(c + rp, add_sp, sizeof(add_sp)); rp += sizeof(add_sp);
                /* Write out_rax ([rsp+0x68]), out_cf ([rsp+0x70]), out_rbx ([rsp+0x78]) */
                const uint8_t wr_out[] = {
                    0x4C,0x8B,0x44,0x24,0x68, 0x49,0x89,0x10,
                    0x4C,0x8B,0x44,0x24,0x70, 0x4D,0x89,0x18,
                    0x4C,0x8B,0x44,0x24,0x78, 0x49,0x89,0x08
                };
                memcpy(c + rp, wr_out, sizeof(wr_out)); rp += sizeof(wr_out);
                /* pop r15..r12, rdi, rsi, rbx, rbp; ret */
                const uint8_t epi[] = { 0x41,0x5F,0x41,0x5E,0x41,0x5D,0x41,0x5C,0x5F,0x5E,0x5B,0x5D,0xC3 };
                memcpy(c + rp, epi, sizeof(epi)); rp += sizeof(epi);
                CHECK(VirtualProtect(runner, 4096u, PAGE_EXECUTE_READ, &rprot) != 0, "flip div_guard runner RX");
                FlushInstructionCache(GetCurrentProcess(), runner, rp);

                dg_run_fn run_dg = NULL;
                memcpy(&run_dg, &runner, sizeof(run_dg));

                uint32_t den_cases[6] = { 0x00000000u, 0x80000000u, 0x00000001u, 0x3C83126Fu /*0.016f*/, 0x00000000u, 0x3C83126Fu };
                int32_t  fz_cases[6]  = { 1, 1, 1, 1, 0, 0 };
                int dg_ok_count = 0;

                for (int i = 0; i < (int)RVI_SC_DIV_GUARD_COUNT; ++i) {
                    bool all_cases_ok = true;
                    uint8_t d = T_DIV_GUARD[i].dst;
                    uint8_t s1 = T_DIV_GUARD[i].src1;
                    uint8_t s2 = T_DIV_GUARD[i].src2;
                    uint8_t kind = T_DIV_GUARD[i].kind;
                    uint32_t rva = T_DIV_GUARD[i].rva;
                    /* Tail modifies dst register directly on a few sites -> check finite instead of raw quotient */
                    bool tail_mod_dst = (rva == 0x01418EBDu || rva == 0x02548854u || rva == 0x02E17FCCu);
                    bool check_upper_lanes = (kind != TDG_RCPPS && !tail_mod_dst);
                    bool is_src_eq_den = (kind == TDG_DIV_REG && s1 == s2);

                    for (int ci = 0; ci < 6; ++ci) {
                        _Alignas(16) uint32_t xst[16][4];
                        memset(xst, 0, sizeof(xst));
                        float num_f = 2.5f;
                        uint32_t num_b = 0u;
                        memcpy(&num_b, &num_f, 4u);
                        /* Seed distinct upper lanes in src1 to confirm vinsertps preserves src1[127:32] */
                        xst[s1][0] = num_b;
                        xst[s1][1] = 0x3FC00000u; /* 1.5f */
                        xst[s1][2] = 0x40000000u; /* 2.0f */
                        xst[s1][3] = 0x40400000u; /* 3.0f */
                        if (kind == TDG_DIV_RIP) {
                            memcpy(fake + T_DIV_GUARD[i].mem_rva, &den_cases[ci], 4u);
                        } else if (kind == TDG_DIV_RBP) {
                            memcpy(scratch + T_DIV_GUARD[i].mem_rva, &den_cases[ci], 4u);
                        } else if (kind == TDG_RCPPS) {
                            for (int ln = 0; ln < 4; ++ln) xst[s2][ln] = den_cases[ci];
                        } else {
                            xst[s2][0] = den_cases[ci];
                        }
                        if (rva == 0x01418EBDu || rva == 0x0172AB78u) {
                            memset(scratch, 0, 256u);
                        }
                        if (rva == 0x004D94B3u) {
                            uint32_t poison = 0x7FC00000u;
                            memcpy(scratch + 0x94u, &poison, 4u);
                        }
                        if (rva == 0x03A4A84Bu) {
                            uint32_t poison = 0x7FC00000u;
                            memcpy(scratch + 0x848u, &poison, 4u);
                        }
                        frozen_flag = fz_cases[ci];
                        uint32_t call_cnt = 0u;
                        uint64_t out_rax = 0u, out_cf = 0u, out_rbx = 0u;
                        run_dg(cave + offs.div_guard_off[i], xst, scratch, &call_cnt, &out_rax, &out_cf, &out_rbx);

                        uint64_t exp_rbx = (rva == 0x00A05F95u) ? 0x63ULL : (uint64_t)(uintptr_t)scratch;
                        if (out_rax != 0xCAFEBABEDEADBEEFULL || (rva != 0x002C3B65u && out_cf != 1u) || out_rbx != exp_rbx) {
                            fprintf(stderr, "FAIL dg[0x%08X] ci=%d reg/flag mismatch rax=0x%llX cf=%llu rbx=0x%llX\n",
                                    rva, ci, (unsigned long long)out_rax, (unsigned long long)out_cf, (unsigned long long)out_rbx);
                            all_cases_ok = false;
                            break;
                        }
                        if (T_DIV_GUARD[i].tail_kind == TTAIL_CALL && call_cnt != 1u) {
                            fprintf(stderr, "FAIL dg[0x%08X] ci=%d TAIL_CALL cnt=%u\n", rva, ci, call_cnt);
                            all_cases_ok = false;
                            break;
                        }
                        float got_f = 0.0f;
                        memcpy(&got_f, &xst[d][0], 4u);
                        uint32_t got_b = xst[d][0];
                        if (ci <= 2) {
                            /* frozen=1, zero/denormal -> MUST be exact +0.0f (and all 4 lanes 0.0f for RCPPS) */
                            if (got_b != 0x00000000u) {
                                fprintf(stderr, "FAIL dg[0x%08X] ci=%d expected +0.0f got 0x%08X\n", rva, ci, got_b);
                                all_cases_ok = false;
                            }
                            if (kind == TDG_RCPPS && (xst[d][1] | xst[d][2] | xst[d][3]) != 0u) {
                                fprintf(stderr, "FAIL dg[0x%08X] ci=%d RCPPS upper lane nonzero\n", rva, ci);
                                all_cases_ok = false;
                            }
                            if (rva == 0x004D94B3u && *(uint32_t *)(scratch + 0x94u) != 0u) all_cases_ok = false;
                            if (rva == 0x03A4A84Bu && *(uint32_t *)(scratch + 0x848u) != 0u) all_cases_ok = false;
                        } else if (ci == 4) {
                            /* unfrozen=0, denom=+0.0f -> bit-identical retail (+INF or NaN if 0/0)! */
                            if (kind == TDG_RCPPS) {
                                if (got_b != 0x7F800000u) all_cases_ok = false;
                            } else if (is_src_eq_den) {
                                /* 0.0f / 0.0f -> qNaN (0xFFC00000) */
                                if ((got_b & 0x7F800000u) != 0x7F800000u) all_cases_ok = false;
                            } else if (!tail_mod_dst) {
                                /* 2.5f / +0.0f -> +INF */
                                if (got_b != 0x7F800000u) {
                                    fprintf(stderr, "FAIL dg[0x%08X] ci=4 expected unfrozen +INF got 0x%08X\n", rva, got_b);
                                    all_cases_ok = false;
                                }
                            }
                        } else {
                            /* non-zero denom (0.016f) -> exact finite quotient (both frozen=1 & unfrozen=0) */
                            if (kind == TDG_RCPPS) {
                                if (!isfinite(got_f) || fabsf(got_f - 62.5f) > 0.25f) {
                                    fprintf(stderr, "FAIL dg[0x%08X] ci=%d RCPPS got %f\n", rva, ci, got_f);
                                    all_cases_ok = false;
                                }
                            } else if (is_src_eq_den) {
                                if (got_f != 1.0f) {
                                    fprintf(stderr, "FAIL dg[0x%08X] ci=%d self-div got %f\n", rva, ci, got_f);
                                    all_cases_ok = false;
                                }
                            } else if (!tail_mod_dst) {
                                float den_f = 0.0f;
                                memcpy(&den_f, &den_cases[ci], 4u);
                                float exp_f = num_f / den_f;
                                uint32_t exp_b = 0u;
                                memcpy(&exp_b, &exp_f, 4u);
                                if (got_b != exp_b) {
                                    fprintf(stderr, "FAIL dg[0x%08X] ci=%d got 0x%08X exp 0x%08X\n", rva, ci, got_b, exp_b);
                                    all_cases_ok = false;
                                }
                            } else if (!isfinite(got_f)) {
                                all_cases_ok = false;
                            }
                        }
                        if (check_upper_lanes && !is_src_eq_den) {
                            if (xst[d][1] != 0x3FC00000u || xst[d][2] != 0x40000000u || xst[d][3] != 0x40400000u) {
                                fprintf(stderr, "FAIL dg[0x%08X] ci=%d upper lanes corrupted: %08X %08X %08X\n",
                                        rva, ci, xst[d][1], xst[d][2], xst[d][3]);
                                all_cases_ok = false;
                            }
                        }
                        if (!all_cases_ok) break;
                    }
                    if (all_cases_ok) dg_ok_count++;
                }
                CHECK(dg_ok_count == (int)RVI_SC_DIV_GUARD_COUNT,
                      "ALL 74 div_guard stubs live-executed cleanly (444 runs: +0/-0/denorm/0.016/unfrozen)");
                VirtualFree(scratch, 0u, MEM_RELEASE);
            }
        }

        /* Live x86-64 execution of Site A (rsi) and Site B (rcx) audio gate stubs */
        {
            uint8_t *hw = (uint8_t *)VirtualAlloc(NULL, 0x3D000u, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
            CHECK(hw != NULL, "alloc fake g_audioHW buffer");
            if (hw) {
                for (int si = 0; si < (int)RVI_SC_AUDIO_GATE_COUNT; ++si) {
                    lay.audio_gate_sites[si][6] = 0xC3;
                    VirtualProtect(lay.audio_gate_sites[si], 16u, PAGE_EXECUTE_READWRITE, &dummy_p);
                    FlushInstructionCache(GetCurrentProcess(), lay.audio_gate_sites[si], 16u);
                }
                const uint64_t RAX_INIT = 0x11223344556677AAull;
                const uint64_t OTHER_INIT = 0xCAFEBABEDEADBEEFull;
                const uint64_t FLAGS_MASK = 0x0CD5ull; /* OF|SF|ZF|AF|PF|CF */
                const uint64_t FLAGS_IN = 0x0855ull;   /* OF=1,SF=0,ZF=1,AF=1,PF=1,CF=1 */
                int audio_ok = 0;
                for (int si = 0; si < (int)RVI_SC_AUDIO_GATE_COUNT; ++si) {
                    for (int af = 0; af <= 1; ++af) {
                        for (int bit0 = 0; bit0 <= 1; ++bit0) {
                            uint8_t raw_byte = (uint8_t)(0xA4u | (uint8_t)bit0);
                            uint8_t exp_byte = (uint8_t)(raw_byte | (uint8_t)(af ? 1u : 0u));
                            hw[0x3CDF8] = raw_byte;
                            audio_frozen_flag = af;
                            uint64_t stub_addr = (uint64_t)(uintptr_t)(cave + offs.audio_gate_off[si]);
                            uint64_t out_rax = 0u, out_rcx = 0u, out_rsi = 0u, out_flags = 0u;
                            uint64_t in_rcx = (si == 0) ? OTHER_INIT : (uint64_t)(uintptr_t)hw;
                            uint64_t in_rsi = (si == 0) ? (uint64_t)(uintptr_t)hw : OTHER_INIT;
                            __asm__ volatile (
                                "pushfq\n\t"
                                "mov %[fin], %%rax\n\t"
                                "push %%rax\n\t"
                                "popfq\n\t"
                                "mov %[rinit], %%rax\n\t"
                                "mov %[ircx], %%rcx\n\t"
                                "mov %[irsi], %%rsi\n\t"
                                "call *%[stub]\n\t"
                                "pushfq\n\t"
                                "pop %[oflags]\n\t"
                                "mov %%rax, %[orax]\n\t"
                                "mov %%rcx, %[orcx]\n\t"
                                "mov %%rsi, %[orsi]\n\t"
                                "popfq\n\t"
                                : [orax] "=&r" (out_rax),
                                  [orcx] "=&r" (out_rcx),
                                  [orsi] "=&r" (out_rsi),
                                  [oflags] "=&r" (out_flags)
                                : [fin] "r" (FLAGS_IN),
                                  [rinit] "r" (RAX_INIT),
                                  [ircx] "r" (in_rcx),
                                  [irsi] "r" (in_rsi),
                                  [stub] "r" (stub_addr)
                                : "rax", "rcx", "rsi", "cc", "memory"
                            );
                            uint64_t exp_rax = (RAX_INIT & ~0xFFull) | (uint64_t)exp_byte;
                            if (out_rax == exp_rax &&
                                out_rcx == in_rcx &&
                                out_rsi == in_rsi &&
                                (out_flags & FLAGS_MASK) == (FLAGS_IN & FLAGS_MASK)) {
                                audio_ok++;
                            } else {
                                fprintf(stderr,
                                        "FAIL audio_stub[%d] af=%d bit0=%d: rax=%016llX(exp %016llX) rcx=%016llX rsi=%016llX fl=%04llX\n",
                                        si, af, bit0,
                                        (unsigned long long)out_rax, (unsigned long long)exp_rax,
                                        (unsigned long long)out_rcx, (unsigned long long)out_rsi,
                                        (unsigned long long)(out_flags & FLAGS_MASK));
                            }
                        }
                    }
                }
                CHECK(audio_ok == 8, "both audio gate stubs pass all 8 live combos (upper rax, rcx/rsi, flags exact)");
                VirtualFree(hw, 0u, MEM_RELEASE);
            }
        }

        /* Live x86-64 execution of BOTH audio_drain stubs (0x043A6BE6 & 0x043A6C9F):
         * site+7 gets `mov r10d, 0; ret` (does NOT touch eax/ecx/rflags!),
         * skip_rva gets `mov r10d, 1; ret`. */
        {
            static const uint8_t LAND_FT[7]   = { 0x41u, 0xBAu, 0x00u, 0x00u, 0x00u, 0x00u, 0xC3u };
            static const uint8_t LAND_SKIP[7] = { 0x41u, 0xBAu, 0x01u, 0x00u, 0x00u, 0x00u, 0xC3u };
            for (int di = 0; di < (int)RVI_SC_AUDIO_DRAIN_COUNT; ++di) {
                memcpy(fake + T_AUDIO_DRAIN_RVAS[di] + 7u, LAND_FT, sizeof(LAND_FT));
                memcpy(fake + T_AUDIO_DRAIN_SKIPS[di], LAND_SKIP, sizeof(LAND_SKIP));
            }
            VirtualProtect(fake + 0x043A6BE6u, 0x160u, PAGE_EXECUTE_READWRITE, &dummy_p);
            FlushInstructionCache(GetCurrentProcess(), fake + 0x043A6BE6u, 0x160u);

            const struct {
                uint32_t eax_in;
                uint32_t ecx_in;
                uint64_t uf_branch;
            } dcases[5] = {
                { 100u,        100u,        1u }, /* F0 < F0 + 3 -> skip when unfrozen */
                { 102u,        100u,        1u }, /* 102 < 103   -> skip when unfrozen */
                { 103u,        100u,        0u }, /* 103 >= 103  -> drain when unfrozen */
                { 200u,        100u,        0u }, /* 200 >= 103  -> drain when unfrozen */
                { 0u,          0xFFFFFFFEu, 1u }  /* wrap: ecx+3=1, 0 < 1 -> skip when unfrozen */
            };
            const uint64_t FLAGS_MASK = 0x0CD5ull; /* OF|SF|ZF|AF|PF|CF */
            const uint64_t FLAGS_IN = 0x0855ull;   /* OF=1,SF=0,ZF=1,AF=1,PF=1,CF=1 */
            int drain_ok = 0;
            for (int di = 0; di < (int)RVI_SC_AUDIO_DRAIN_COUNT; ++di) {
                uint64_t stub_addr = (uint64_t)(uintptr_t)(cave + offs.audio_drain_off[di]);
                for (int af = 0; af <= 1; ++af) {
                    audio_frozen_flag = af;
                    for (int ci = 0; ci < 5; ++ci) {
                        uint64_t in_rax = 0xAABBCCDD00000000ull | (uint64_t)dcases[ci].eax_in;
                        uint64_t in_rcx = 0x1122334400000000ull | (uint64_t)dcases[ci].ecx_in;
                        uint64_t out_rax = 0u, out_rcx = 0u, out_flags = 0u, out_branch = 99u;
                        __asm__ volatile (
                            "pushfq\n\t"
                            "mov %[fin], %%rax\n\t"
                            "push %%rax\n\t"
                            "popfq\n\t"
                            "mov %[irax], %%rax\n\t"
                            "mov %[ircx], %%rcx\n\t"
                            "mov $99, %%r10d\n\t"
                            "call *%[stub]\n\t"
                            "pushfq\n\t"
                            "pop %[oflags]\n\t"
                            "mov %%rax, %[orax]\n\t"
                            "mov %%rcx, %[orcx]\n\t"
                            "mov %%r10, %[obr]\n\t"
                            "popfq\n\t"
                            : [orax] "=&r" (out_rax),
                              [orcx] "=&r" (out_rcx),
                              [oflags] "=&r" (out_flags),
                              [obr] "=&r" (out_branch)
                            : [fin] "r" (FLAGS_IN),
                              [irax] "r" (in_rax),
                              [ircx] "r" (in_rcx),
                              [stub] "r" (stub_addr)
                            : "rax", "rcx", "r10", "cc", "memory"
                        );
                        /* Reference retail flags from add ecx, 3; cmp eax, ecx */
                        uint64_t ref_flags = 0u;
                        uint32_t ref_ecx = dcases[ci].ecx_in;
                        uint32_t ref_eax = dcases[ci].eax_in;
                        __asm__ volatile (
                            "add $3, %[rc]\n\t"
                            "cmp %[rc], %[ra]\n\t"
                            "pushfq\n\t"
                            "pop %[rf]\n\t"
                            : [rc] "+r" (ref_ecx), [rf] "=&r" (ref_flags)
                            : [ra] "r" (ref_eax)
                            : "cc"
                        );
                        uint64_t exp_branch = (af != 0) ? 0u : dcases[ci].uf_branch;
                        uint64_t exp_rax = in_rax;
                        uint64_t exp_rcx = (af != 0) ? in_rcx : (uint64_t)ref_ecx;
                        uint64_t exp_flags = (af != 0) ? (FLAGS_IN & FLAGS_MASK) : (ref_flags & FLAGS_MASK);
                        if (out_branch == exp_branch &&
                            out_rax == exp_rax &&
                            out_rcx == exp_rcx &&
                            (out_flags & FLAGS_MASK) == exp_flags) {
                            drain_ok++;
                        } else {
                            fprintf(stderr,
                                    "FAIL audio_drain[%d] af=%d ci=%d: br=%llu(exp %llu) rax=%016llX(exp %016llX) rcx=%016llX(exp %016llX) fl=%04llX(exp %04llX)\n",
                                    di, af, ci,
                                    (unsigned long long)out_branch, (unsigned long long)exp_branch,
                                    (unsigned long long)out_rax, (unsigned long long)exp_rax,
                                    (unsigned long long)out_rcx, (unsigned long long)exp_rcx,
                                    (unsigned long long)(out_flags & FLAGS_MASK), (unsigned long long)exp_flags);
                        }
                    }
                }
            }
            CHECK(drain_ok == 20, "both audio_drain stubs pass all 20 live combos (frozen/unfrozen, branch, eax/ecx/rflags exact)");
        }
        VirtualFree(runner, 0u, MEM_RELEASE);
    }
#endif

    VirtualFree(cave, 0u, MEM_RELEASE);
    VirtualFree(fake, 0u, MEM_RELEASE);
}

static void test_timer_freeze_and_clamping(void) {
    /* 1. rvi_sc_apply_frozen_timer ALWAYS writes TRUE ZERO (dt=0.0f, dt_ms=0, inv_dt=0.0f) */
    rvi_sc_timer_fields tf;
    tf.ms = 12345u;
    tf.frame_count = 678u;
    tf.prev_ms = 12329u;
    tf.dt = 0.0167f;
    tf.dt_ms = 17u;
    tf.inv_dt = 59.88f;
    tf.frac_ms = 0.42f;

    rvi_sc_apply_frozen_timer(&tf, true);
    CHECK(tf.ms == 12345u && tf.frame_count == 678u && tf.prev_ms == 12345u &&
          tf.dt == 0.0f && tf.dt_ms == 0u && tf.inv_dt == 0.0f &&
          tf.frac_ms == 0.42f,
          "freeze_fc=true writes true zero dt/dt_ms/inv_dt, prev_ms=ms, freezes ms/fc/frac_ms");

    rvi_sc_apply_frozen_timer(&tf, false);
    CHECK(tf.ms == 12345u && tf.frame_count == 679u && tf.prev_ms == 12345u &&
          tf.dt == 0.0f && tf.dt_ms == 0u && tf.inv_dt == 0.0f &&
          tf.frac_ms == 0.42f,
          "freeze_fc=false increments frame_count while writing true zero dt/dt_ms/inv_dt");

    /* 2. eff_ts clamping */
    CHECK(rvi_sc_clamp_eff_ts(0.35f) == 0.35f, "clamp preserves valid 0.35f");
    CHECK(rvi_sc_clamp_eff_ts(0.0f) == 0.0f, "clamp preserves finite 0.0f");
    CHECK(rvi_sc_clamp_eff_ts(-0.5f) == 1.0f, "clamp resets negative to 1.0f");
    CHECK(rvi_sc_clamp_eff_ts(NAN) == 1.0f, "clamp resets NaN to 1.0f");
    CHECK(rvi_sc_clamp_eff_ts(INFINITY) == 1.0f, "clamp resets +Inf to 1.0f");
    CHECK(rvi_sc_clamp_eff_ts(99.0f) == 1.0f, "clamp resets >10.0f to 1.0f");
    CHECK(rvi_sc_sanitize_saved_eff_ts(0.0f) == 1.0f, "sanitize saved 0.0f -> 1.0f");
    CHECK(rvi_sc_sanitize_saved_eff_ts(0.3f) == 0.3f, "sanitize saved 0.3f preserved");
}

static void test_json_cmd_and_stats_format(void) {
    rvi_sc_cmd cmd;
    CHECK(rvi_sc_json_parse_cmd("{\"active\":true,\"seq\":42,\"mask\":255,\"freeze_fc\":false,\"dt_floor\":false,\"probe\":true,\"freeze_vk\":88,\"panic_vk\":33,\"query\":true,\"extra\":[1,2]}", &cmd) &&
          cmd.has_active && cmd.active && cmd.has_seq && cmd.seq == 42u &&
          cmd.has_mask && cmd.mask == RVI_SC_MASK_ALL &&
          cmd.has_freeze_fc && !cmd.freeze_fc &&
          cmd.has_probe && cmd.probe &&
          cmd.has_freeze_vk && cmd.freeze_vk == 0x58u &&
          cmd.has_panic_vk && cmd.panic_vk == 0x21u &&
          cmd.query,
          "parse full splitclock_cmd parses freeze_vk/panic_vk, ignores legacy dt_floor, clamps mask");
    CHECK(rvi_sc_json_parse_cmd("{\"freeze_vk\":0,\"panic_vk\":0}", &cmd) &&
          cmd.has_freeze_vk && cmd.freeze_vk == 0u &&
          cmd.has_panic_vk && cmd.panic_vk == 0u,
          "parse unbound freeze_vk=0 panic_vk=0 accepted");
    CHECK(!rvi_sc_json_parse_cmd("{\"freeze_vk\":255}", &cmd), "reject freeze_vk > 254");
    CHECK(!rvi_sc_json_parse_cmd("{\"panic_vk\":255}", &cmd), "reject panic_vk > 254");
    CHECK(!rvi_sc_json_parse_cmd("{\"freeze_vk\":90,\"freeze_vk\":88}", &cmd), "reject duplicate freeze_vk");
    CHECK(!rvi_sc_json_parse_cmd("{\"panic_vk\":46,\"panic_vk\":33}", &cmd), "reject duplicate panic_vk");
    CHECK(rvi_sc_json_parse_cmd("{\"query\":true}", &cmd) && !cmd.has_active && cmd.query,
          "parse query-only cmd leaves active unset (backward compat)");
    CHECK(!rvi_sc_json_parse_cmd(NULL, &cmd), "reject NULL cmd");
    CHECK(!rvi_sc_json_parse_cmd("{}", &cmd), "reject empty cmd");
    CHECK(!rvi_sc_json_parse_cmd("{\"active\":1}", &cmd), "reject non-bool active");
    CHECK(!rvi_sc_json_parse_cmd("{\"active\":true,\"active\":false}", &cmd), "reject duplicate active");
    CHECK(!rvi_sc_json_parse_cmd("{\"query\":true,\"query\":false}", &cmd), "reject duplicate query");
    CHECK(!rvi_sc_json_parse_cmd("{\"mask\":01}", &cmd), "reject leading zero in mask");
    CHECK(!rvi_sc_json_parse_cmd("{\"mask\":-1}", &cmd), "reject negative mask");
    CHECK(!rvi_sc_json_parse_cmd("{\"active\":true} junk", &cmd), "reject trailing junk");

    rvi_sc_stats st;
    memset(&st, 0, sizeof(st));
    st.ready = true;
    st.installed = true;
    st.active = false;
    st.err = "ok\"1";
    st.mask = 0x0Fu;
    st.freeze_fc = true;
    st.gt = 100u; st.dgt = 16u; st.fc = 50u; st.dfc = 1u;
    st.eff_ts = 1.0f; st.cam_dt = 0.0167f; st.sys_dt = NAN;
    st.e0 = false; st.e1 = true; st.sys_pause = 2u; st.frozen_calls = 99u; st.stalled_fc = 32u;
    st.user_thaw_gen = 3u; st.user_thaw_kind = 1u;
    char buf[512];
    CHECK(rvi_sc_format_stats(&st, buf, sizeof(buf)) &&
          strcmp(buf,
                 "{\"ready\":true,\"installed\":true,\"active\":false,\"splitclock_ver\":1,"
                 "\"err\":\"ok\\\"1\",\"mask\":15,\"freeze_fc\":true,\"gt\":100,\"dgt\":16,"
                 "\"fc\":50,\"dfc\":1,\"eff_ts\":1.0000,\"cam_dt\":0.0167,\"sys_dt\":0.0000,"
                 "\"e0\":false,\"e1\":true,\"sys_pause\":2,\"frozen_calls\":99,\"stalled_fc\":32,"
                 "\"user_thaw_gen\":3,\"user_thaw_kind\":1}") == 0 &&
          strstr(buf, "\"watchdog\"") == NULL,
          "stats JSON exact with stalled_fc + user_thaw_gen + user_thaw_kind and escaped err");
    CHECK(!rvi_sc_format_stats(&st, buf, 16u), "stats formatter rejects tiny buffer");

    /* Worst-case formatted stats JSON length stays well under 512 B. */
    rvi_sc_stats worst;
    memset(&worst, 0, sizeof(worst));
    worst.err = "uninstall_site_tampered_max_err";
    worst.mask = RVI_SC_MASK_ALL;
    worst.gt = 0xFFFFFFFFu; worst.dgt = 0xFFFFFFFFu;
    worst.fc = 0xFFFFFFFFu; worst.dfc = 0xFFFFFFFFu;
    worst.eff_ts = -100000.0f; worst.cam_dt = -100000.0f; worst.sys_dt = -100000.0f;
    worst.sys_pause = 0xFFFFFFFFu; worst.frozen_calls = 0xFFFFFFFFu; worst.stalled_fc = 0xFFFFFFFFu;
    worst.user_thaw_gen = 0xFFFFFFFFu; worst.user_thaw_kind = 0xFFFFFFFFu;
    CHECK(rvi_sc_format_stats(&worst, buf, sizeof(buf)) && strlen(buf) < 420u,
          "worst-case stats JSON length fits well under 512 B");
    printf("stats_worst_len=%zu\n", strlen(buf));
}

static uint16_t g_mock_key_state[256];
static uint32_t g_mock_key_polls[256];
static uint32_t g_mock_fg_pid = 0u;
static int      g_mock_fg_nonnull = 1;

static int16_t RVI_SC_WINCALL mock_get_async_key_state(int vk) {
    if (vk < 0 || vk >= 256) return 0;
    g_mock_key_polls[vk]++;
    uint16_t val = g_mock_key_state[vk];
    g_mock_key_state[vk] &= 0xFFFEu; /* simulate Windows clearing async bit 0 on read */
    return (int16_t)val;
}

static void *RVI_SC_WINCALL mock_get_fg_wnd(void) {
    return g_mock_fg_nonnull ? (void *)(uintptr_t)0x1234u : NULL;
}

static uint32_t RVI_SC_WINCALL mock_get_wnd_pid(void *hwnd, uint32_t *out_pid) {
    (void)hwnd;
    if (out_pid) *out_pid = g_mock_fg_pid;
    return 1u;
}

static void test_exit_key_state_machine_and_direct_exit(void) {
    /* 1. Pure unit tests of rvi_sc_exit_key_prime + rvi_sc_poll_exit_keys_step */
    rvi_sc_exit_key_state st;
    memset(&st, 0, sizeof(st));

    /* Hold-on-enter does NOT exit; release + press exits */
    rvi_sc_exit_key_prime(&st, true, 0x8001u, 0x0000u);
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x8000u, 0x0000u) == RVI_SC_EXIT_NONE,
          "hold Z on enter does not immediately exit");
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x0000u, 0x0000u) == RVI_SC_EXIT_NONE,
          "releasing Z does not exit");
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x8000u, 0x0000u) == RVI_SC_EXIT_FREEZE,
          "fresh Z press after release triggers freeze exit");

    /* Crisp <33ms bit-0 tap while focused triggers exit even if bit 15 already clear */
    rvi_sc_exit_key_prime(&st, true, 0x0000u, 0x0000u);
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x0001u, 0x0000u) == RVI_SC_EXIT_FREEZE,
          "crisp <33ms bit-0 tap while focused triggers freeze exit");
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x0000u, 0x0001u) == RVI_SC_EXIT_PANIC,
          "crisp <33ms bit-0 tap on panic_vk triggers panic exit");

    /* Unfocused Alt-Tab ignores Z & stale bit 0; focus-return frame ignores stale bit 0 */
    rvi_sc_exit_key_prime(&st, true, 0x0000u, 0x0000u);
    CHECK(rvi_sc_poll_exit_keys_step(&st, false, 0x5Au, 0x2Eu, 0x8001u, 0x8001u) == RVI_SC_EXIT_NONE,
          "unfocused ignores Z/Delete + bit 0");
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x0001u, 0x0001u) == RVI_SC_EXIT_NONE,
          "focus-return frame primes and ignores stale bit 0");
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x5Au, 0x2Eu, 0x8000u, 0x0000u) == RVI_SC_EXIT_FREEZE,
          "subsequent focused Z press after return exits cleanly");

    /* Unbound vk=0 never triggers even with 0x8001 */
    rvi_sc_exit_key_prime(&st, true, 0x0000u, 0x0000u);
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0u, 0u, 0x8001u, 0x8001u) == RVI_SC_EXIT_NONE,
          "unbound freeze_vk=0 panic_vk=0 never trigger");

    /* Custom non-Z bind (X=0x58, PageUp=0x21) triggers panic priority */
    rvi_sc_exit_key_prime(&st, true, 0x0000u, 0x0000u);
    CHECK(rvi_sc_poll_exit_keys_step(&st, true, 0x58u, 0x21u, 0x8000u, 0x8000u) == RVI_SC_EXIT_PANIC,
          "panic takes precedence when both freeze_vk and panic_vk hit together");

    /* 2. Live rvi_sc_step_timer direct-exit integration test */
    uint8_t *fake = alloc_fake_game_image();
    CHECK(fake != NULL, "alloc fake PE for direct-exit test");
    if (!fake) return;

    rvi_sc_timer_fields *gt = (rvi_sc_timer_fields *)(fake + 0x0ABBEF40u);
    volatile float *eff_ts = (volatile float *)(fake + 0x06DF5B80u);
    gt->ms = 5000u;
    gt->frame_count = 100u;
    gt->prev_ms = 4984u;
    gt->dt = 0.016f;
    gt->dt_ms = 16u;
    gt->inv_dt = 62.5f;
    *eff_ts = 0.75f;

    CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE), "init_at ok for direct-exit test");
    write_jmp_abs(fake + 0x02226040u, (uintptr_t)&fake_orig_step_timer);

    /* Custom non-Z bind: freeze_vk = 0x58 ('X'), panic_vk = 0x21 (PageUp) */
    memset(g_mock_key_state, 0, sizeof(g_mock_key_state));
    memset(g_mock_key_polls, 0, sizeof(g_mock_key_polls));
    g_mock_fg_pid = GetCurrentProcessId();
    g_mock_fg_nonnull = 1;
    rvi_sc_set_exit_key_fns_for_test(mock_get_async_key_state, mock_get_fg_wnd, mock_get_wnd_pid);

    rvi_sc_cmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    cmd.has_freeze_vk = true; cmd.freeze_vk = 0x58u;
    cmd.has_panic_vk = true; cmd.panic_vk = 0x21u;
    bool emit_now = false;
    g_mock_key_state[0x58u] = 0x8001u; /* held on enter */
    CHECK(rvi_sc_apply_cmd(&cmd, &emit_now) && rvi_sc_is_active(), "enter freeze with custom X/PageUp binds");
    CHECK(rvi_sc_freeze_vk() == 0x58u && rvi_sc_panic_vk() == 0x21u, "custom VKs stored");

    typedef void (*call_step_fn)(void *, float, float, uint8_t);
    uintptr_t call0_dst = (uintptr_t)(fake + 0x02226759u + 5u) + (intptr_t)rd_i32(fake + 0x02226759u + 1u);
    call_step_fn patched_step = NULL;
    memcpy(&patched_step, &call0_dst, sizeof(patched_step));

    /* Frame 0: prime frame drains X bit-0 and does NOT exit */
    g_orig_step_calls = 0;
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(rvi_sc_is_active() && g_orig_step_calls == 0 && gt->frame_count == 101u,
          "prime frame while holding X stays frozen and advances slot-0 fc");

    /* Pressing default 'Z' (0x5A) while bound to 'X' does NOTHING and 'Z' is NOT polled! */
    g_mock_key_state[0x5Au] = 0x8001u;
    g_mock_key_state[0x58u] = 0x8000u; /* still holding X */
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(rvi_sc_is_active() && g_mock_key_polls[0x5Au] == 0u && g_mock_key_polls[0x2Eu] == 0u,
          "Z (0x5A) and Delete (0x2E) are completely ignored and NOT polled when custom-bound");
    CHECK(g_mock_key_polls[0x58u] == 2u && g_mock_key_polls[0x21u] == 2u,
          "only configured freeze_vk (0x58) and panic_vk (0x21) are polled");

    /* Mid-freeze rebind to 'Y' (0x59) while Y is already held re-primes and does NOT exit! */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_freeze_vk = true; cmd.freeze_vk = 0x59u;
    g_mock_key_state[0x59u] = 0x8001u;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit_now) && rvi_sc_is_active(), "mid-freeze rebind to Y succeeds");
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(rvi_sc_is_active(), "mid-freeze rebind re-primes so held Y does not immediately exit");

    /* Release Y, unfocused Z/Y bit-0 drained, return frame ignores stale bit-0 */
    g_mock_fg_pid = GetCurrentProcessId() + 1u;
    g_mock_key_state[0x59u] = 0x0001u;
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(rvi_sc_is_active() && (g_mock_key_state[0x59u] & 1u) == 0u,
          "unfocused frame ignores Y and drains stale bit 0");
    g_mock_fg_pid = GetCurrentProcessId();
    g_mock_key_state[0x59u] = 0x0001u;
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(rvi_sc_is_active(), "focus-return frame ignores stale bit 0");

    /* Crisp focused tap on Y exits immediately, restores eff_ts, calls orig_step_timer */
    g_mock_key_state[0x59u] = 0x0001u;
    g_orig_step_calls = 0;
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(!rvi_sc_is_active() && !rvi_sc_is_audio_frozen() &&
          g_orig_step_calls == 1 && *eff_ts == 0.75f &&
          rvi_sc_user_thaw_gen() == 1u && rvi_sc_user_thaw_kind() == RVI_SC_EXIT_FREEZE &&
          rvi_sc_last_stalled_fc() == 5u &&
          rvi_sc_take_emit_stats_pending() && !rvi_sc_take_emit_stats_pending(),
          "direct freeze_vk exit clears frozen+audio, restores eff_ts, sets gen/kind/stalled_fc, calls orig");

    /* Subsequent redundant cmd exit (concurrent race) must NOT overwrite stalled_fc or user_thaw_gen */
    gt->frame_count = 999u;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = false;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit_now) &&
          rvi_sc_last_stalled_fc() == 5u &&
          rvi_sc_user_thaw_gen() == 1u &&
          rvi_sc_user_thaw_kind() == RVI_SC_EXIT_FREEZE,
          "double/concurrent exit guard preserves stalled_fc and user_thaw_gen/kind");

    /* Panic direct exit via PageUp (0x21) sets kind=2 and gen=2 */
    *eff_ts = 0.50f;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    cmd.has_freeze_vk = true; cmd.freeze_vk = 0u; /* unbound! */
    cmd.has_panic_vk = true; cmd.panic_vk = 0x21u;
    memset(g_mock_key_polls, 0, sizeof(g_mock_key_polls));
    memset(g_mock_key_state, 0, sizeof(g_mock_key_state));
    CHECK(rvi_sc_apply_cmd(&cmd, &emit_now) && rvi_sc_is_active(), "re-enter freeze with freeze_vk=0 panic_vk=0x21");
    patched_step(gt, 0.016f, 1.0f, 1u); /* prime */
    g_mock_key_state[0x21u] = 0x8000u;
    patched_step(gt, 0.016f, 1.0f, 1u); /* panic exit */
    CHECK(!rvi_sc_is_active() && *eff_ts == 0.50f &&
          rvi_sc_user_thaw_gen() == 2u && rvi_sc_user_thaw_kind() == RVI_SC_EXIT_PANIC &&
          g_mock_key_polls[0u] == 0u && g_mock_key_polls[0x5Au] == 0u,
          "direct panic_vk exit sets kind=2, restores eff_ts, and never polls unbound vk=0 or Z");

    /* NULL user32 pointers fail-safe (never crash when frozen) */
    rvi_sc_set_exit_key_fns_for_test(NULL, NULL, NULL);
    cmd.has_active = true; cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit_now) && rvi_sc_is_active(), "enter with NULL user32");
    patched_step(gt, 0.016f, 1.0f, 1u);
    CHECK(rvi_sc_is_active(), "NULL user32 safely stays frozen without crashing");
    CHECK(rvi_sc_uninstall(false) && rvi_sc_user_thaw_kind() == RVI_SC_EXIT_NONE &&
          !rvi_sc_take_emit_stats_pending(),
          "uninstall cleans up exit-key pending state and restores fake PE");
    VirtualFree(fake, 0u, MEM_RELEASE);
}

static void test_runtime_lifecycle_mask_and_tamper_restore(void) {
    uint8_t *fake = alloc_fake_game_image();
    CHECK(fake != NULL, "alloc fake PE for lifecycle test");
    if (!fake) return;

    /* Redirect fake StepTimer prologue to our real C function so calling the patched E8 works! */
    write_jmp_abs(fake + 0x02226040u, (uintptr_t)&fake_orig_step_timer);
    /* Wait — rvi_sc_init_at checks SIG_STEP_PROLOGUE! Restore check bytes first, then hook after init! */
    DWORD oldp = 0u;
    VirtualProtect(fake + 0x02226040u, 16u, PAGE_READWRITE, &oldp);
    memcpy(fake + 0x02226040u, T_SIG_STEP, sizeof(T_SIG_STEP));

    *(float *)(fake + 0x06DF5B80u) = 0.35f; /* Simulate active 0.35x Slow-Mo before freeze */
    *(float *)(fake + 0x0A958364u) = 0.0167f;
    *(float *)(fake + 0x0A943794u) = 0.0167f;
    rvi_sc_timer_fields *t_gt = (rvi_sc_timer_fields *)(fake + 0x0ABBEF40u);
    rvi_sc_timer_fields *t_s1 = (rvi_sc_timer_fields *)(fake + 0x074FA558u);
    rvi_sc_timer_fields *t_probe = (rvi_sc_timer_fields *)(fake + 0x0AB5D010u);
    t_gt->ms = 1000u; t_gt->frame_count = 10u; t_gt->frac_ms = 0.25f;
    t_s1->ms = 1500u; t_s1->frame_count = 15u; t_s1->frac_ms = 0.50f;
    t_probe->ms = 2000u; t_probe->frame_count = 20u;

    CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) && rvi_sc_is_installed(),
          "rvi_sc_init_at installs cleanly on synthetic PE");
    CHECK(fake[0x02226759u] == 0xE8 && fake[0x02226927u] == 0xE9 &&
          fake[0x022266ADu] == 0xE9 && fake[0x04233659u] == 0xE9 &&
          fake[0x04233A27u] == 0xE9 && fake[T_DIV_GUARD[0].rva] == 0xE9 &&
          fake[T_DIV_GUARD[RVI_SC_DIV_GUARD_COUNT - 1u].rva] == 0xE9 &&
          fake[0x006D8DF1u] == 0xE9 && fake[0x05267E6Eu] == 0xE9 &&
          fake[T_AUDIO_DRAIN_RVAS[0]] == 0xE9 && fake[T_AUDIO_DRAIN_RVAS[1]] == 0xE9 &&
          fake[0x03E85810u] == 0xE9 && fake[0x03E857D0u] == 0xE9 &&
          fake[0x03E85740u] == 0xE9 && fake[0x03E87170u] == 0xE9 &&
          fake[0x04C136E0u] == 0xE9 && fake[0x04C13730u] == 0xE9 &&
          fake[0x05332A70u] == 0xE9 &&
          rvi_sc_installed_site_count() == RVI_SC_MAX_SITE_COUNT &&
          rvi_sc_tid_hook_mask() == 0x7Fu,
          "all 111 call/div/eff_ts/cam_blend/div_guard/audio/audio_drain/tid sites patched");

    /* Default freeze_fc MUST be false and stalled_fc MUST be 0 after init! */
    rvi_sc_stats init_st;
    rvi_sc_get_stats(&init_st);
    CHECK(!init_st.freeze_fc && init_st.stalled_fc == 0u,
          "default freeze_fc is false and stalled_fc is 0 after rvi_sc_init_at");

    /* Now swap fake StepTimer body to jump to fake_orig_step_timer so we can invoke patched E8 directly! */
    write_jmp_abs(fake + 0x02226040u, (uintptr_t)&fake_orig_step_timer);
    g_orig_step_calls = 0;

    typedef void (*call_step_fn)(void *t, float raw_dt, float scale, uint8_t bClamp);
    uintptr_t call0_dst = (uintptr_t)(fake + 0x02226759u + 5u) + (intptr_t)rd_i32(fake + 0x02226759u + 1u);
    call_step_fn detour = NULL;
    memcpy(&detour, &call0_dst, sizeof(detour));

    /* Active=true with default mask 0x0F -> saves eff_ts=0.35f, writes eff_ts=0.0f.
     * Explicitly pass freeze_fc=true to prove slot 0 STILL increments frame_count while slots 1..3 freeze fc! */
    rvi_sc_cmd cmd;
    bool emit = false;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    cmd.has_freeze_fc = true; cmd.freeze_fc = true;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && emit && rvi_sc_is_active() && rvi_sc_is_audio_frozen(),
          "activate splitclock with freeze_fc=true sets audio_frozen atomically");
    CHECK(*(float *)(fake + 0x06DF5B80u) == 0.0f, "eff_ts zeroed immediately on freeze");

    /* Calling detour on slot 0 (0xABBEF40) freezes ms/prev_ms/dt_ms/frac_ms, writes true zero dt/inv_dt,
     * and ALWAYS advances frame_count (+1) even when freeze_fc=true! */
    detour(t_gt, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 0 && t_gt->ms == 1000u && t_gt->prev_ms == 1000u &&
          t_gt->frame_count == 11u && t_gt->dt == 0.0f && t_gt->dt_ms == 0u &&
          t_gt->inv_dt == 0.0f && t_gt->frac_ms == 0.25f,
          "slot 0 ALWAYS advances frame_count and writes true zero dt/inv_dt even when freeze_fc=true");

    /* Direct rvi_sc_apply_frozen_timer(slot0, true) also ALWAYS advances frame_count with zero dt! */
    rvi_sc_apply_frozen_timer(t_gt, true);
    CHECK(t_gt->frame_count == 12u && t_gt->ms == 1000u && t_gt->dt == 0.0f &&
          t_gt->inv_dt == 0.0f && t_gt->dt_ms == 0u,
          "direct apply_frozen_timer on slot 0 always advances frame_count with true zero dt/inv_dt");

    /* stalled_fc tracks frames elapsed since last rvi_sc_tick() while frozen (12 - 10 == 2). */
    rvi_sc_stats stall_st;
    rvi_sc_get_stats(&stall_st);
    CHECK(stall_st.stalled_fc == 2u, "live stalled_fc == 2 after 2 slot-0 frames without rvi_sc_tick");

    /* Slot 1 (0x074FA558) continues honoring freeze_fc=true, then advances when freeze_fc=false */
    detour(t_s1, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 0 && t_s1->ms == 1500u && t_s1->frame_count == 15u &&
          t_s1->dt == 0.0f && t_s1->inv_dt == 0.0f && t_s1->dt_ms == 0u,
          "slot 1 freezes frame_count when freeze_fc=true with true zero dt/inv_dt");
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_freeze_fc = true; cmd.freeze_fc = false;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && emit, "switch freeze_fc to false");
    detour(t_s1, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 0 && t_s1->ms == 1500u && t_s1->frame_count == 16u &&
          t_s1->dt == 0.0f && t_s1->inv_dt == 0.0f && t_s1->dt_ms == 0u,
          "slot 1 advances frame_count when freeze_fc=false with true zero dt/inv_dt");

    /* Calling detour on slot 4 (0xAB5D010) runs orig_StepTimer under default mask 0x0F */
    detour(t_probe, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 1 && t_probe->ms == 2016u && t_probe->frame_count == 21u,
          "slot 4 (probe bit) stays running under default mask 0x0F");

    /* Enabling bit 4 (mask 0x1F) freezes slot 4 too with true zero dt/inv_dt */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_mask = true; cmd.mask = 0x1Fu;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && emit, "switch mask to 0x1F");
    detour(t_probe, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 1 && t_probe->ms == 2016u && t_probe->dt == 0.0f &&
          t_probe->inv_dt == 0.0f && t_probe->dt_ms == 0u,
          "slot 4 frozen under mask 0x1F with true zero dt/inv_dt");

    /* No auto-thaw watchdog: Time Stop stays frozen indefinitely across long Alt-Tab /
     * thousands of frames / e0=1 / e1=1 / e0=0,e1=0 with zero heartbeats! */
    bool stayed_frozen = true;
    for (int f = 0; f < 6000; ++f) {
        detour(t_gt, 0.016f, 1.0f, 1u);
        if (!rvi_sc_is_active() || *(float *)(fake + 0x06DF5B80u) != 0.0f ||
            t_gt->ms != 1000u || t_gt->dt != 0.0f || t_gt->inv_dt != 0.0f) {
            stayed_frozen = false;
            break;
        }
    }
    CHECK(stayed_frozen, "6000 consecutive frames (~100s @ 60FPS) without heartbeats stay frozen with true zero dt");
    *(uint8_t *)(fake + 0x0ABBE2E0u) = 1u;
    detour(t_gt, 0.016f, 1.0f, 1u);
    rvi_sc_tick();
    CHECK(rvi_sc_is_active() && *(float *)(fake + 0x06DF5B80u) == 0.0f, "stays frozen with e0=1");
    *(uint8_t *)(fake + 0x0ABBE2E0u) = 0u;
    *(uint8_t *)(fake + 0x0ABBE2E1u) = 1u;
    detour(t_gt, 0.016f, 1.0f, 1u);
    rvi_sc_tick();
    CHECK(rvi_sc_is_active() && *(float *)(fake + 0x06DF5B80u) == 0.0f, "stays frozen with e1=1");
    *(uint8_t *)(fake + 0x0ABBE2E1u) = 0u;
    rvi_sc_stats st;
    rvi_sc_get_stats(&st);
    CHECK(st.frozen_calls == 6006u && st.stalled_fc == 0u && st.active && st.installed,
          "stats reflect 6006 frozen calls, stalled_fc=0 after live rvi_sc_tick, active=true");

    /* stalled_fc tracks frames elapsed between rvi_sc_tick() calls and latches on explicit thaw */
    detour(t_gt, 0.016f, 1.0f, 1u);
    detour(t_gt, 0.016f, 1.0f, 1u);
    detour(t_gt, 0.016f, 1.0f, 1u);
    rvi_sc_get_stats(&st);
    CHECK(st.stalled_fc == 3u && st.active, "stalled_fc == 3 before explicit active=false thaw");

    /* Explicit active=false thaws, restores eff_ts=0.35f, latches stalled_fc=3 */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = false;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && emit && !rvi_sc_is_active() && !rvi_sc_is_audio_frozen() &&
          *(float *)(fake + 0x06DF5B80u) == 0.35f && rvi_sc_last_stalled_fc() == 3u,
          "explicit active=false thaws, clears audio_frozen, restores eff_ts=0.35f, latches stalled_fc=3");

    /* Re-activate and verify repeated active=true is idempotent; rvi_sc_detach_safe() thaws immediately */
    cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && emit && rvi_sc_is_active() && rvi_sc_is_audio_frozen() &&
          *(float *)(fake + 0x06DF5B80u) == 0.0f,
          "re-activate after explicit thaw works cleanly");
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && !emit && rvi_sc_is_active(),
          "duplicate active=true is idempotent (no redundant emit)");
    detour(t_gt, 0.016f, 1.0f, 1u);
    rvi_sc_detach_safe();
    CHECK(!rvi_sc_is_active() && !rvi_sc_is_audio_frozen() && *(float *)(fake + 0x06DF5B80u) == 0.35f &&
          rvi_sc_last_stalled_fc() == 1u,
          "rvi_sc_detach_safe() thaws immediately, clears audio_frozen, restores eff_ts=0.35f, latches stalled_fc=1");

    /* Re-activate then verify rvi_sc_uninstall(false) thaws, restores ALL 100 sites, and frees cave */
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && emit && rvi_sc_is_active() &&
          *(float *)(fake + 0x06DF5B80u) == 0.0f,
          "re-activate before rvi_sc_uninstall(false)");
    uintptr_t cave_page = call0_dst & ~(uintptr_t)0xFFFull;
    MEMORY_BASIC_INFORMATION mbi_before;
    memset(&mbi_before, 0, sizeof(mbi_before));
    CHECK(VirtualQuery((LPCVOID)cave_page, &mbi_before, sizeof(mbi_before)) == sizeof(mbi_before) &&
          mbi_before.State == MEM_COMMIT,
          "cave page is MEM_COMMIT before uninstall");
    CHECK(rvi_sc_uninstall(false) && !rvi_sc_is_installed() && !rvi_sc_is_active() &&
          *(float *)(fake + 0x06DF5B80u) == 0.35f,
          "clean uninstall thaws active freeze, restores eff_ts=0.35f, and frees cave");
    MEMORY_BASIC_INFORMATION mbi_after;
    memset(&mbi_after, 0, sizeof(mbi_after));
    CHECK(VirtualQuery((LPCVOID)cave_page, &mbi_after, sizeof(mbi_after)) == sizeof(mbi_after) &&
          mbi_after.State == MEM_FREE,
          "cave page is MEM_FREE after clean uninstall");
    CHECK(memcmp(fake + 0x02226927u, T_SIG_DIV, 10u) == 0, "div_site restored byte-exact");
    for (int i = 0; i < 5; ++i) {
        CHECK(memcmp(fake + T_CALLS[i].call_rva, T_CALLS[i].call, 5u) == 0, "call site restored byte-exact");
    }
    for (int i = 0; i < 16; ++i) {
        CHECK(memcmp(fake + T_EFF[i].rva, T_EFF[i].bytes, T_EFF[i].len) == 0, "eff_ts site restored byte-exact");
    }
    for (int i = 0; i < (int)RVI_SC_CAM_BLEND_COUNT; ++i) {
        CHECK(memcmp(fake + T_CAM_BLEND[i].rva, T_CAM_BLEND[i].bytes, 8u) == 0, "cam_blend site restored byte-exact");
    }
    int dg_restored = 0;
    for (int i = 0; i < (int)RVI_SC_DIV_GUARD_COUNT; ++i) {
        if (memcmp(fake + T_DIV_GUARD[i].rva, T_DIV_GUARD[i].bytes, T_DIV_GUARD[i].len) == 0) dg_restored++;
    }
    CHECK(dg_restored == (int)RVI_SC_DIV_GUARD_COUNT, "all 74 div_guard sites restored byte-exact");
    CHECK(memcmp(fake + 0x006D8DF1u, T_SIG_AUDIO_MIX, 6u) == 0 &&
          memcmp(fake + 0x05267E6Eu, T_SIG_AUDIO_SIL, 6u) == 0 &&
          memcmp(fake + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
          memcmp(fake + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
          memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
          memcmp(fake + 0x03E857D0u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
          memcmp(fake + 0x03E85740u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
          memcmp(fake + 0x03E87170u, T_SIG_NATIVE_13B, 13u) == 0 &&
          memcmp(fake + 0x04C136E0u, T_SIG_NATIVE_13B, 13u) == 0 &&
          memcmp(fake + 0x04C13730u, T_SIG_NATIVE_13B, 13u) == 0 &&
          memcmp(fake + 0x05332A70u, T_SIG_SCR_TIMER_HLP, 12u) == 0 &&
          !rvi_sc_is_audio_frozen(),
          "both audio gate sites, both audio_drain sites, and all 7 tid sites restored byte-exact");

    /* Re-install and tamper one audio_drain site -> uninstall refuses to overwrite foreign hook and pins cave! */
    VirtualProtect(fake + 0x02226040u, 16u, PAGE_READWRITE, &oldp);
    memcpy(fake + 0x02226040u, T_SIG_STEP, sizeof(T_SIG_STEP));
    CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE), "re-install succeeds for audio_drain tamper test");
    uintptr_t call0_dst_ad = (uintptr_t)(fake + 0x02226759u + 5u) + (intptr_t)rd_i32(fake + 0x02226759u + 1u);
    uintptr_t cave_page_ad = call0_dst_ad & ~(uintptr_t)0xFFFull;
    uint8_t foreign_ad[7] = { 0xE9, 0x11, 0x22, 0x33, 0x44, 0x90, 0x90 };
    memcpy(fake + T_AUDIO_DRAIN_RVAS[0], foreign_ad, 7u);
    CHECK(!rvi_sc_uninstall(false) && strcmp(rvi_sc_last_err(), "uninstall_site_tampered") == 0,
          "audio_drain tamper triggers uninstall_site_tampered and pins cave");
    MEMORY_BASIC_INFORMATION mbi_ad_pinned;
    memset(&mbi_ad_pinned, 0, sizeof(mbi_ad_pinned));
    CHECK(VirtualQuery((LPCVOID)cave_page_ad, &mbi_ad_pinned, sizeof(mbi_ad_pinned)) == sizeof(mbi_ad_pinned) &&
          mbi_ad_pinned.State == MEM_COMMIT &&
          memcmp(fake + T_AUDIO_DRAIN_RVAS[0], foreign_ad, 7u) == 0 &&
          memcmp(fake + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0,
          "tampered audio_drain pins cave, leaves foreign hook, restores sibling drain site");
    memcpy(fake + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u);

    /* Re-install and tamper one div_guard site -> uninstall refuses to overwrite foreign hook and pins cave! */
    VirtualProtect(fake + 0x02226040u, 16u, PAGE_READWRITE, &oldp);
    memcpy(fake + 0x02226040u, T_SIG_STEP, sizeof(T_SIG_STEP));
    CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE), "re-install succeeds for div_guard tamper test");
    uintptr_t call0_dst2 = (uintptr_t)(fake + 0x02226759u + 5u) + (intptr_t)rd_i32(fake + 0x02226759u + 1u);
    uintptr_t cave_page2 = call0_dst2 & ~(uintptr_t)0xFFFull;
    uint8_t foreign_dg[8] = { 0xE9, 0x55, 0x66, 0x77, 0x88, 0x90, 0x90, 0x90 };
    memcpy(fake + T_DIV_GUARD[0].rva, foreign_dg, 8u);
    CHECK(!rvi_sc_uninstall(false) && strcmp(rvi_sc_last_err(), "uninstall_site_tampered") == 0,
          "div_guard tamper triggers uninstall_site_tampered and pins cave");
    MEMORY_BASIC_INFORMATION mbi_pinned;
    memset(&mbi_pinned, 0, sizeof(mbi_pinned));
    CHECK(VirtualQuery((LPCVOID)cave_page2, &mbi_pinned, sizeof(mbi_pinned)) == sizeof(mbi_pinned) &&
          mbi_pinned.State == MEM_COMMIT,
          "tampered uninstall leaves cave MEM_COMMIT (pinned, no UAF)");
    CHECK(memcmp(fake + T_DIV_GUARD[0].rva, foreign_dg, 8u) == 0,
          "tampered div_guard foreign hook preserved untouched");
    CHECK(memcmp(fake + T_DIV_GUARD[1].rva, T_DIV_GUARD[1].bytes, T_DIV_GUARD[1].len) == 0 &&
          memcmp(fake + T_CAM_BLEND[0].rva, T_CAM_BLEND[0].bytes, 8u) == 0 &&
          memcmp(fake + T_CALLS[0].call_rva, T_CALLS[0].call, 5u) == 0 &&
          memcmp(fake + 0x02226927u, T_SIG_DIV, 10u) == 0,
          "untouched div_guard/cam_blend/call/div sites still restored cleanly");

    /* Direct test of shared rollback helper rvi_sc_restore_patched_sites():
     * failed partial restore returns false (so init rollback skips VirtualFree) while restoring untouched sites. */
    {
        uint8_t s_call0[5] = { 0xE8, 1, 2, 3, 4 };
        uint8_t s_call0_orig[5] = { 0xE8, 9, 9, 9, 9 };
        uint8_t s_call1[5] = { 0xE8, 5, 6, 7, 8 };
        uint8_t s_call1_orig[5] = { 0xE8, 0, 0, 0, 0 };
        uint8_t s_call1_tampered[5] = { 0xE9, 0xAA, 0xBB, 0xCC, 0xDD };
        uint8_t live0[5];
        uint8_t live1[5];
        memcpy(live0, s_call0, 5u);
        memcpy(live1, s_call1_tampered, 5u);
        rvi_sc_layout rlay;
        rvi_sc_patch_backup rbak;
        memset(&rlay, 0, sizeof(rlay));
        memset(&rbak, 0, sizeof(rbak));
        rlay.call_sites[0] = live0;
        rlay.call_sites[1] = live1;
        memcpy(rbak.call_patched[0], s_call0, 5u);
        memcpy(rbak.call_orig[0], s_call0_orig, 5u);
        memcpy(rbak.call_patched[1], s_call1, 5u);
        memcpy(rbak.call_orig[1], s_call1_orig, 5u);
        CHECK(!rvi_sc_restore_patched_sites(&rlay, &rbak, 2u, false, 0u, 0u, 0u, 0u, 0u, 0u) &&
              memcmp(live0, s_call0_orig, 5u) == 0 &&
              memcmp(live1, s_call1_tampered, 5u) == 0,
              "shared rollback helper returns false on tampered site (pinning cave) and restores untouched site");
    }

    VirtualFree(fake, 0u, MEM_RELEASE);
}

static void test_gt_detour_policy_and_live_exec(void) {
    typedef struct fake_nat_ctx {
        void    *err_ptr;
        void    *ret_slot;
        int32_t  num_args;
        int32_t  pad;
    } fake_nat_ctx;

    uint64_t err_hash = 0u;
    int64_t ret_val = 0;
    fake_nat_ctx ctx = { &err_hash, &ret_val, 0, 0 };
    fake_nat_ctx ctx_neg = { &err_hash, &ret_val, -1, 0 };
    fake_nat_ctx ctx_null_slot = { &err_hash, NULL, 0, 0 };

    /* 1. Pure decision helper truth table */
    const uintptr_t t0 = 0x10000u, t1 = 0x20000u;
    CHECK(rvi_sc_should_spoof_gt(1, 7u, 7u, t0, t0, t1, &ctx), "spoof when frozen+pinned==tid+ret in .text");
    CHECK(rvi_sc_should_spoof_gt(1, 7u, 7u, t1 - 1u, t0, t1, &ctx), "spoof at text_end-1");
    CHECK(!rvi_sc_should_spoof_gt(0, 7u, 7u, t0, t0, t1, &ctx), "no spoof when unfrozen");
    CHECK(!rvi_sc_should_spoof_gt(1, 0u, 7u, t0, t0, t1, &ctx), "no spoof when pinned==0");
    CHECK(!rvi_sc_should_spoof_gt(1, 7u, 27u, t0, t0, t1, &ctx), "no spoof when cur_tid != pinned");
    CHECK(!rvi_sc_should_spoof_gt(1, 7u, 7u, t0 - 1u, t0, t1, &ctx), "no spoof before text_start");
    CHECK(!rvi_sc_should_spoof_gt(1, 7u, 7u, t1, t0, t1, &ctx), "no spoof at exclusive text_end");
    CHECK(!rvi_sc_should_spoof_gt(1, 7u, 7u, t0, t0, t1, NULL), "no spoof when ctx==NULL");
    CHECK(!rvi_sc_should_spoof_gt(1, 7u, 7u, t0, t0, t1, &ctx_neg), "no spoof when num_args < 0");
    CHECK(!rvi_sc_should_spoof_gt(1, 7u, 7u, t0, t0, t1, &ctx_null_slot), "no spoof when ret_slot==NULL");

    /* 1b. Pure decision helper for 0x05332A70(type) */
    for (int tp = 0; tp <= 9; ++tp) {
        bool expect = (tp == 1 || tp == 2 || tp == 4 || tp == 5 || tp == 6);
        CHECK(rvi_sc_should_spoof_scr_tmr(tp, 1, 7u, 7u, t0, t0, t1) == expect,
              "should_spoof_scr_tmr matches exact type allowlist {1,2,4,5,6}");
    }
    CHECK(!rvi_sc_should_spoof_scr_tmr(1, 0, 7u, 7u, t0, t0, t1), "scr_tmr no spoof unfrozen");
    CHECK(!rvi_sc_should_spoof_scr_tmr(1, 1, 0u, 7u, t0, t0, t1), "scr_tmr no spoof pinned==0");
    CHECK(!rvi_sc_should_spoof_scr_tmr(1, 1, 7u, 8u, t0, t0, t1), "scr_tmr no spoof other tid");
    CHECK(!rvi_sc_should_spoof_scr_tmr(1, 1, 7u, 7u, t0 - 1u, t0, t1), "scr_tmr no spoof outside .text");

#if defined(__x86_64__) && defined(__GNUC__)
    /* 2. Live execution through ALL 7 patched sites -> cave -> detours -> orig trampolines */
    uint8_t *fake = alloc_fake_game_image();
    CHECK(fake != NULL, "alloc fake PE for live 7-site tid_detour test");
    if (!fake) return;

    CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
          rvi_sc_installed_site_count() == RVI_SC_MAX_SITE_COUNT &&
          rvi_sc_tid_hook_mask() == 0x7Fu,
          "init installs all 111 sites for live 7-site tid_detour test");

    /* Replace 0x04F61F00 after init with `mov dword ptr [rcx], imm32; ret` so no game TLS is needed. */
    DWORD oldp = 0u;
    VirtualProtect(fake + 0x04F61F00u, 16u, PAGE_EXECUTE_READWRITE, &oldp);
    fake[0x04F61F00u] = 0xC7u;
    fake[0x04F61F01u] = 0x01u;
    wr_u32(fake + 0x04F61F02u, 7u);
    fake[0x04F61F06u] = 0xC3u;
    FlushInstructionCache(GetCurrentProcess(), fake + 0x04F61F00u, 16u);

    /* Install balanced mock retail tails for sites 1..5 BEFORE flipping shared page 0x03E85000 RX!
     * (`mov rax,[rsi+8]; mov qword [rax], sentinel; add rsp,0x20/0x28; [pop rdi;] pop rsi; ret`)
     * and site 6 (`add rsp,0x30; pop rsi; lea eax,[rcx+0x7000]; ret`) so orig trampolines execute end-to-end! */
    const uint32_t sentinels[5] = { 0x2222u, 0x3333u, 0x4444u, 0x5555u, 0x6666u };
    for (int i = 1; i <= 5; ++i) {
        uint8_t *tail = fake + T_TID_SPECS[i].rva + T_TID_SPECS[i].patch_len;
        size_t tp = 0u;
        /* 48 8B 46 08 (mov rax,[rsi+8]); 48 C7 00 <u32 sentinel> (mov qword [rax], sentinel) */
        tail[tp++] = 0x48u; tail[tp++] = 0x8Bu; tail[tp++] = 0x46u; tail[tp++] = 0x08u;
        tail[tp++] = 0x48u; tail[tp++] = 0xC7u; tail[tp++] = 0x00u;
        wr_u32(tail + tp, sentinels[i - 1]); tp += 4u;
        /* add rsp, 0x20/0x28; [pop rdi;] pop rsi; ret */
        tail[tp++] = 0x48u; tail[tp++] = 0x83u; tail[tp++] = 0xC4u;
        tail[tp++] = (T_TID_SPECS[i].patch_len == 13u) ? 0x28u : 0x20u;
        if (T_TID_SPECS[i].patch_len == 13u) {
            tail[tp++] = 0x5Fu;
        }
        tail[tp++] = 0x5Eu;
        tail[tp++] = 0xC3u;
    }
    /* Flip gt (0x03E85810) + sites 1..5 RX and 0x005F2EF0 RX after all writes on page 0x03E85000 complete. */
    for (int i = 0; i < 6; ++i) {
        VirtualProtect(fake + T_TID_SPECS[i].rva, 0x40u, PAGE_EXECUTE_READ, &oldp);
        FlushInstructionCache(GetCurrentProcess(), fake + T_TID_SPECS[i].rva, 0x40u);
    }
    VirtualProtect(fake + 0x005F2EF0u, 0x10u, PAGE_EXECUTE_READ, &oldp);
    FlushInstructionCache(GetCurrentProcess(), fake + 0x005F2EF0u, 0x10u);
    {
        uint8_t *stail = fake + 0x05332A70u + 5u;
        static const uint8_t SCR_TAIL[12] = {
            0x48,0x83,0xC4,0x30, /* add rsp, 0x30 */
            0x5E,                /* pop rsi */
            0x8D,0x81,0x00,0x70,0x00,0x00, /* lea eax, [rcx+0x7000] (zero-extended uint32!) */
            0xC3                 /* ret */
        };
        memcpy(stail, SCR_TAIL, sizeof(SCR_TAIL));
        VirtualProtect(fake + 0x05332A70u, 0x40u, PAGE_EXECUTE_READ, &oldp);
        FlushInstructionCache(GetCurrentProcess(), fake + 0x05332A70u, 0x40u);
    }

    /* Build 7 in-.text caller thunks starting at fake+0x00010000: sub rsp,0x28; call site[i]; add rsp,0x28; ret */
    commit_page(fake, 0x00010000u, 0x100u);
    typedef void     (*fn_call_nat)(void *c);
    typedef uint64_t (*fn_call_scr)(int32_t tp);
    fn_call_nat call_nat_in[6];
    fn_call_nat call_nat_out[6];
    for (int i = 0; i < 6; ++i) {
        uint8_t *th = fake + 0x00010000u + (uint32_t)i * 16u;
        int32_t rel = 0;
        CHECK(rvi_sc_rel32_fits((uintptr_t)(th + 9u), (uintptr_t)(fake + T_TID_SPECS[i].rva), &rel),
              "in-.text caller rel32 fits to native tid site");
        th[0] = 0x48u; th[1] = 0x83u; th[2] = 0xECu; th[3] = 0x28u;
        th[4] = 0xE8u;
        memcpy(th + 5u, &rel, 4u);
        th[9] = 0x48u; th[10] = 0x83u; th[11] = 0xC4u; th[12] = 0x28u;
        th[13] = 0xC3u;
        memcpy(&call_nat_in[i], &th, sizeof(fn_call_nat));
        uint8_t *entry = fake + T_TID_SPECS[i].rva;
        memcpy(&call_nat_out[i], &entry, sizeof(fn_call_nat));
    }
    fn_call_scr call_scr_in = NULL;
    fn_call_scr call_scr_out = NULL;
    {
        uint8_t *th = fake + 0x00010000u + 6u * 16u;
        int32_t rel = 0;
        CHECK(rvi_sc_rel32_fits((uintptr_t)(th + 9u), (uintptr_t)(fake + 0x05332A70u), &rel),
              "in-.text caller rel32 fits to 0x05332A70");
        th[0] = 0x48u; th[1] = 0x83u; th[2] = 0xECu; th[3] = 0x28u;
        th[4] = 0xE8u;
        memcpy(th + 5u, &rel, 4u);
        th[9] = 0x48u; th[10] = 0x83u; th[11] = 0xC4u; th[12] = 0x28u;
        th[13] = 0xC3u;
        memcpy(&call_scr_in, &th, sizeof(fn_call_scr));
        uint8_t *entry = fake + 0x05332A70u;
        memcpy(&call_scr_out, &entry, sizeof(fn_call_scr));
    }
    VirtualProtect(fake + 0x00010000u, 0x100u, PAGE_EXECUTE_READ, &oldp);
    FlushInstructionCache(GetCurrentProcess(), fake + 0x00010000u, 0x100u);

    rvi_sc_timer_fields *t_gt = (rvi_sc_timer_fields *)(fake + 0x0ABBEF40u);
    t_gt->ms = 1111u;
    *(uint32_t *)(fake + 0x0A943788u) = 0x00012345u;
    float sys_dt_val = 0.0167f;
    uint32_t sys_dt_bits = 0u;
    memcpy(&sys_dt_bits, &sys_dt_val, 4u);
    *(uint32_t *)(fake + 0x0A943794u) = sys_dt_bits;

    /* pinned_tid ignores 0 */
    rvi_sc_set_pinned_tid(7u);
    rvi_sc_set_pinned_tid(0u);
    CHECK(rvi_sc_get_pinned_tid() == 7u, "rvi_sc_set_pinned_tid(0) does not overwrite valid tid");

    /* Unfrozen -> all 7 return orig values even from .text + pinned tid */
    ret_val = -1;
    call_nat_in[0](&ctx);
    CHECK(ret_val == 1111, "unfrozen in-.text pinned tid returns gt_ms");
    for (int i = 1; i <= 5; ++i) {
        ret_val = -1;
        call_nat_in[i](&ctx);
        CHECK(ret_val == (int64_t)sentinels[i - 1], "unfrozen native bypass returns orig sentinel");
    }
    CHECK(call_scr_in(1) == 0x7001ull && call_scr_in(3) == 0x7003ull,
          "unfrozen scr_tmr returns orig balanced-stack result");

    /* Freeze -> BEFORE rvi_sc_verify_tid_fn, ALL 7 MUST stay unspoofed */
    rvi_sc_cmd cmd;
    bool emit = false;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && rvi_sc_is_active() && rvi_sc_is_audio_frozen(),
          "freeze activates for 7-site tid_detour test");
    CHECK(!rvi_sc_is_tid_fn_verified(), "tid_fn starts unverified after init");
    ret_val = -1;
    call_nat_in[0](&ctx);
    CHECK(ret_val == 1111, "unverified tid_fn keeps GET_GAME_TIMER unspoofed even while frozen");
    CHECK(call_scr_in(1) == 0x7001ull, "unverified tid_fn keeps scr_tmr unspoofed");

    /* Self-test mismatch keeps spoofing disabled; 0 rejected */
    uint32_t got_tid = 123u;
    CHECK(!rvi_sc_verify_tid_fn(99u, &got_tid) && got_tid == 7u && !rvi_sc_is_tid_fn_verified(),
          "verify_tid_fn mismatch returns false with actual tid and keeps unverified");
    ret_val = -1;
    call_nat_in[0](&ctx);
    CHECK(ret_val == 1111, "mismatched tid_fn keeps GET_GAME_TIMER unspoofed");
    CHECK(!rvi_sc_verify_tid_fn(0u, &got_tid) && got_tid == 0u && !rvi_sc_is_tid_fn_verified(),
          "verify_tid_fn rejects expected_native_tid==0");

    /* Self-test match enables spoofing for ALL 7 detours */
    CHECK(rvi_sc_verify_tid_fn(7u, &got_tid) && got_tid == 7u && rvi_sc_is_tid_fn_verified(),
          "verify_tid_fn match enables spoofing");

    /* Positive sys_ms = 0x00012345 (74565 ms -> rwt = 74 s), sys_dt = 0.0167f */
    for (int i = 0; i < 6; ++i) {
        ret_val = -1;
        call_nat_in[i](&ctx);
        if (i == RVI_SC_TH_FT) {
            CHECK((uint64_t)ret_val == (uint64_t)sys_dt_bits, "ft returns zero-ext IEEE-754 sys_dt bits");
        } else if (i == RVI_SC_TH_RWT) {
            CHECK((uint64_t)ret_val == 74ull, "rwt returns zero-ext sys_ms/1000");
        } else {
            CHECK(ret_val == (int64_t)(int32_t)0x00012345u, "ms native returns sign-ext int32 sys_ms");
        }
    }

    /* High-bit sys_ms = 0x80001234u: sign-ext for gt/ns/net_acc/net, ZERO-ext for rwt and scr_tmr! */
    *(uint32_t *)(fake + 0x0A943788u) = 0x80001234u;
    for (int i = 0; i < 6; ++i) {
        ret_val = 0;
        call_nat_in[i](&ctx);
        if (i == RVI_SC_TH_FT) {
            CHECK((uint64_t)ret_val == (uint64_t)sys_dt_bits, "ft unchanged on high-bit sys_ms");
        } else if (i == RVI_SC_TH_RWT) {
            CHECK((uint64_t)ret_val == (uint64_t)(0x80001234u / 1000u), "rwt unsigned divides high-bit sys_ms");
        } else {
            CHECK(ret_val == (int64_t)(int32_t)0x80001234u, "ms native sign-extends high-bit sys_ms");
        }
    }

    /* scr_tmr cases 0..9: ONLY 1,2,4,5,6 spoof (zero-extended uint32 sys_ms); 0,3,7,8,9 pass to orig! */
    for (int tp = 0; tp <= 9; ++tp) {
        uint64_t r = call_scr_in(tp);
        if (tp == 1 || tp == 2 || tp == 4 || tp == 5 || tp == 6) {
            CHECK(r == 0x80001234ull, "scr_tmr spoofed case returns zero-ext uint32 sys_ms");
        } else {
            CHECK(r == (uint64_t)(uint32_t)(tp + 0x7000), "scr_tmr non-spoofed case passes to orig");
        }
    }

    /* Callers outside .text (ViceHook/RewindVI) -> ALL 7 return orig/frozen values */
    ret_val = -1;
    call_nat_out[0](&ctx);
    CHECK(ret_val == 1111, "outside-.text gt returns frozen gt_ms");
    for (int i = 1; i <= 5; ++i) {
        ret_val = -1;
        call_nat_out[i](&ctx);
        CHECK(ret_val == (int64_t)sentinels[i - 1], "outside-.text native returns orig sentinel");
    }
    CHECK(call_scr_out(1) == 0x7001ull, "outside-.text scr_tmr returns orig");

    /* Different tid (27 != 7) -> ALL 7 return orig/frozen values even from .text */
    wr_u32(fake + 0x04F61F02u, 27u);
    FlushInstructionCache(GetCurrentProcess(), fake + 0x04F61F00u, 16u);
    ret_val = -1;
    call_nat_in[0](&ctx);
    CHECK(ret_val == 1111, "other tid (27) gt returns frozen gt_ms");
    for (int i = 1; i <= 5; ++i) {
        ret_val = -1;
        call_nat_in[i](&ctx);
        CHECK(ret_val == (int64_t)sentinels[i - 1], "other tid (27) native returns orig sentinel");
    }
    CHECK(call_scr_in(1) == 0x7001ull, "other tid (27) scr_tmr returns orig");

    /* num_args < 0 -> delegates to retail error-hash path and writes frozen gt_ms */
    wr_u32(fake + 0x04F61F02u, 7u);
    FlushInstructionCache(GetCurrentProcess(), fake + 0x04F61F00u, 16u);
    err_hash = 0u;
    ret_val = -1;
    call_nat_in[0](&ctx_neg);
    CHECK(err_hash == 0x582C0998B0981713ULL && ret_val == 1111,
          "num_args < 0 delegates to retail error-hash path and returns frozen gt_ms");
    ret_val = -1;
    call_nat_in[1](&ctx_neg);
    CHECK(ret_val == (int64_t)sentinels[0], "num_args < 0 ns delegates to orig sentinel");

    /* Exact per-site spoof hit counters: 2 each for sites 0..5, 5 for scr_tmr (cases 1,2,4,5,6)! */
    uint32_t hits[RVI_SC_TID_HOOK_COUNT];
    rvi_sc_get_tid_hits(hits);
    CHECK(hits[0] == 2u && hits[1] == 2u && hits[2] == 2u &&
          hits[3] == 2u && hits[4] == 2u && hits[5] == 2u && hits[6] == 5u,
          "per-site tid spoof hit counters exact (2,2,2,2,2,2,5)");

    /* Freeze -> thaw -> re-freeze resets hits and increments freeze_gen */
    uint32_t gen1 = rvi_sc_freeze_gen();
    cmd.active = false;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && !rvi_sc_is_active(), "thaw keeps final hits");
    rvi_sc_get_tid_hits(hits);
    CHECK(hits[0] == 2u && hits[6] == 5u, "thaw preserves hit counts for thaw log");
    cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, &emit) && rvi_sc_is_active(), "re-freeze resets hits");
    rvi_sc_get_tid_hits(hits);
    CHECK(rvi_sc_freeze_gen() == gen1 + 1u &&
          hits[0] == 0u && hits[1] == 0u && hits[2] == 0u &&
          hits[3] == 0u && hits[4] == 0u && hits[5] == 0u && hits[6] == 0u,
          "new freeze increments freeze_gen and zeroes all 7 hit counters");

    /* rvi_sc_detach_safe() resets verified flag back to false */
    rvi_sc_detach_safe();
    CHECK(!rvi_sc_is_tid_fn_verified() && !rvi_sc_is_active(),
          "rvi_sc_detach_safe clears tid_fn_verified and active");

    /* Clean uninstall restores ALL 7 tid sites byte-exact */
    CHECK(rvi_sc_uninstall(false) && !rvi_sc_is_installed() && !rvi_sc_is_audio_frozen() &&
          !rvi_sc_is_tid_fn_verified() && !rvi_sc_has_any_tid_hook() &&
          memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
          memcmp(fake + 0x03E857D0u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
          memcmp(fake + 0x03E85740u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
          memcmp(fake + 0x03E87170u, T_SIG_NATIVE_13B, 13u) == 0 &&
          memcmp(fake + 0x04C136E0u, T_SIG_NATIVE_13B, 13u) == 0 &&
          memcmp(fake + 0x04C13730u, T_SIG_NATIVE_13B, 13u) == 0 &&
          memcmp(fake + 0x05332A70u, T_SIG_SCR_TIMER_HLP, 5u) == 0,
          "7-site tid_detour test uninstalls cleanly and restores all 7 sites byte-exact");
    VirtualFree(fake, 0u, MEM_RELEASE);
#endif
}

static void test_optional_gt_tid_104_site_lifecycle(void) {
    /* 1. Unrecognized 0x04F61F00 -> 104 core+audio+audio_drain sites still install, 0x03E85810 untouched, clean restore */
    {
        uint8_t *fake = alloc_fake_game_image();
        CHECK(fake != NULL, "alloc fake PE for 104-site bad-tid test");
        if (!fake) return;

        uint8_t tramp[42];
        memset(tramp, 0xCC, sizeof(tramp));
        tramp[0] = 0xE9u; tramp[1] = 0xAAu; tramp[2] = 0xBBu; tramp[3] = 0xCCu; tramp[4] = 0xDDu;
        memcpy(fake + 0x04F61F00u, tramp, sizeof(tramp));
        *(float *)(fake + 0x06DF5B80u) = 0.50f;

        /* Verify encode_stubs allows all tid_sites==NULL and tid_detour_vas==NULL cleanly. */
        {
            rvi_sc_layout lay;
            const char *err = NULL;
            CHECK(rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
                  lay.tid_sites[RVI_SC_TH_GT] == NULL,
                  "verify succeeds with tid_sites=NULL on bad 0x04F61F00");
            uint8_t *cave = NULL;
            uintptr_t base_try = ((uintptr_t)fake + RVI_SC_EXPECTED_IMAGE_SIZE + 0x10000ull) & ~(uintptr_t)0xFFFFull;
            for (int tries = 0; tries < 256 && !cave; ++tries) {
                cave = (uint8_t *)VirtualAlloc((LPVOID)(base_try + (uintptr_t)tries * 0x100000ull),
                                               RVI_SC_CAVE_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
            }
            CHECK(cave != NULL, "alloc cave for 104-site encode_stubs test");
            if (cave) {
                volatile int32_t fz = 0, afz = 0;
                rvi_sc_stub_offsets offs;
                rvi_sc_patch_backup bak;
                CHECK(rvi_sc_encode_stubs(cave, RVI_SC_CAVE_SIZE, (uintptr_t)cave, &lay,
                                          (uintptr_t)&fake_orig_step_timer, NULL, &fz, &afz, &offs, &bak, &err) &&
                      offs.tid_detour_off[0] == 0u && offs.tid_orig_off[0] == 0u && offs.total_bytes == 6528u,
                      "104-site encode_stubs skips tid stubs cleanly (6528 B, tid_detour_vas=NULL allowed)");
                VirtualFree(cave, 0u, MEM_RELEASE);
            }
        }

        CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
              rvi_sc_is_installed() &&
              strcmp(rvi_sc_last_err(), "") == 0 &&
              rvi_sc_installed_site_count() == RVI_SC_CORE_SITE_COUNT &&
              !rvi_sc_has_gt_tid() &&
              strcmp(rvi_sc_gt_tid_mode_str(), "skipped") == 0 &&
              strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_thread_id") == 0 &&
              strlen(rvi_sc_gt_tid_dump_hex()) == 84u &&
              rvi_sc_gt_tid_target_dump_hex()[0] == '\0',
              "bad 0x04F61F00 installs all 104 core+audio+drain sites with mode=skipped and 42 B hex dump");

        /* All 104 sites patched; 0x03E85810 untouched retail bytes */
        uintptr_t call0_dst = (uintptr_t)(fake + 0x02226759u + 5u) + (intptr_t)rd_i32(fake + 0x02226759u + 1u);
        uintptr_t cave_page = call0_dst & ~(uintptr_t)0xFFFull;
        CHECK(fake[0x02226759u] == 0xE8 && fake[0x02226927u] == 0xE9 &&
              fake[0x022266ADu] == 0xE9 && fake[0x04233659u] == 0xE9 &&
              fake[T_DIV_GUARD[0].rva] == 0xE9 && fake[0x006D8DF1u] == 0xE9 && fake[0x05267E6Eu] == 0xE9 &&
              fake[T_AUDIO_DRAIN_RVAS[0]] == 0xE9 && fake[T_AUDIO_DRAIN_RVAS[1]] == 0xE9 &&
              memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0,
              "104 sites patched while 0x03E85810 stays 100% untouched retail bytes");

        /* verify_tid_fn refuses to call skipped/unverified 0x04F61F00 */
        uint32_t got_tid = 99u;
        CHECK(!rvi_sc_verify_tid_fn(7u, &got_tid) && got_tid == 0u && !rvi_sc_is_tid_fn_verified(),
              "verify_tid_fn never calls skipped 0x04F61F00");

        /* Freeze & audio freeze work cleanly on 104-site install */
        rvi_sc_cmd cmd;
        bool emit = false;
        memset(&cmd, 0, sizeof(cmd));
        cmd.has_active = true; cmd.active = true;
        CHECK(rvi_sc_apply_cmd(&cmd, &emit) && rvi_sc_is_active() && rvi_sc_is_audio_frozen() &&
              *(float *)(fake + 0x06DF5B80u) == 0.0f,
              "104-site install activates splitclock + audio freeze cleanly");

        CHECK(rvi_sc_uninstall(false) && !rvi_sc_is_installed() && !rvi_sc_is_active() &&
              !rvi_sc_is_audio_frozen() && *(float *)(fake + 0x06DF5B80u) == 0.50f,
              "104-site uninstall restores eff_ts and clears state");
        MEMORY_BASIC_INFORMATION mbi;
        memset(&mbi, 0, sizeof(mbi));
        CHECK(VirtualQuery((LPCVOID)cave_page, &mbi, sizeof(mbi)) == sizeof(mbi) && mbi.State == MEM_FREE,
              "104-site uninstall frees cave");
        CHECK(memcmp(fake + 0x02226927u, T_SIG_DIV, 10u) == 0 &&
              memcmp(fake + 0x006D8DF1u, T_SIG_AUDIO_MIX, 6u) == 0 &&
              memcmp(fake + 0x05267E6Eu, T_SIG_AUDIO_SIL, 6u) == 0 &&
              memcmp(fake + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              memcmp(fake + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0,
              "104-site uninstall restores core+audio+drain byte-exact and leaves 0x03E85810 retail");
        int dg_ok = 0;
        for (int i = 0; i < (int)RVI_SC_DIV_GUARD_COUNT; ++i) {
            if (memcmp(fake + T_DIV_GUARD[i].rva, T_DIV_GUARD[i].bytes, T_DIV_GUARD[i].len) == 0) dg_ok++;
        }
        CHECK(dg_ok == (int)RVI_SC_DIV_GUARD_COUNT, "104-site uninstall restores all 74 div_guard sites");
        VirtualFree(fake, 0u, MEM_RELEASE);
    }

    /* 2. Garbage at 0x03E85810 -> skips ONLY gt_tid; other 6 tid hooks still install (110 sites, mask=0x7E) */
    {
        uint8_t *fake = alloc_fake_game_image();
        CHECK(fake != NULL, "alloc fake PE for 110-site bad-gt test");
        if (!fake) return;
        fake[0x03E85810u] = 0xE9u;
        fake[0x03E85811u] = 0x11u;
        uint8_t snap_gt[12];
        memcpy(snap_gt, fake + 0x03E85810u, 12u);

        CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
              rvi_sc_installed_site_count() == 110u &&
              rvi_sc_tid_hook_mask() == 0x7Eu &&
              !rvi_sc_has_gt_tid() &&
              rvi_sc_has_any_tid_hook() &&
              strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_game_timer") == 0 &&
              strlen(rvi_sc_gt_tid_dump_hex()) == 32u &&
              memcmp(fake + 0x03E85810u, snap_gt, 12u) == 0 &&
              fake[0x03E857D0u] == 0xE9u &&
              fake[0x05332A70u] == 0xE9u,
              "bad 0x03E85810 installs 110 sites (mask=0x7E) and leaves 0x03E85810 untouched");
        CHECK(rvi_sc_uninstall(false) &&
              memcmp(fake + 0x03E85810u, snap_gt, 12u) == 0 &&
              memcmp(fake + 0x03E857D0u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
              memcmp(fake + 0x05332A70u, T_SIG_SCR_TIMER_HLP, 12u) == 0,
              "bad 0x03E85810 uninstall leaves foreign 0x03E85810 untouched and restores other 6");
        VirtualFree(fake, 0u, MEM_RELEASE);
    }

    /* 2b. Garbage at 0x03E857D0 (ns) -> skips ONLY ns; 110 sites (mask=0x7D) */
    {
        uint8_t *fake = alloc_fake_game_image();
        CHECK(fake != NULL, "alloc fake PE for 110-site bad-ns test");
        if (!fake) return;
        fake[0x03E857D0u] = 0xE9u;
        uint8_t snap_ns[12];
        memcpy(snap_ns, fake + 0x03E857D0u, 12u);

        CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
              rvi_sc_installed_site_count() == 110u &&
              rvi_sc_tid_hook_mask() == 0x7Du &&
              rvi_sc_has_gt_tid() &&
              rvi_sc_has_any_tid_hook() &&
              strcmp(rvi_sc_tid_site_skip_reason(RVI_SC_TH_NS), "sig_ns_clipped") == 0 &&
              strlen(rvi_sc_tid_site_dump_hex(RVI_SC_TH_NS)) == 32u &&
              memcmp(fake + 0x03E857D0u, snap_ns, 12u) == 0,
              "bad 0x03E857D0 skips ONLY ns (110 sites, mask=0x7D) with reason + hex dump");
        CHECK(rvi_sc_uninstall(false) && memcmp(fake + 0x03E857D0u, snap_ns, 12u) == 0,
              "bad 0x03E857D0 uninstall leaves foreign ns untouched");
        VirtualFree(fake, 0u, MEM_RELEASE);
    }

    /* 3. TLS slot 16 (gs:[0x1500]+3xNOP + 30 B tail) -> 111 sites with mode=teb_tls slot=16 */
    {
        uint8_t *fake = alloc_fake_game_image();
        CHECK(fake != NULL, "alloc fake PE for 111-site teb_tls slot-16 test");
        if (!fake) return;
        static const uint8_t TEB_SLOT16_HDR[12] = {
            0x65u, 0x48u, 0x8Bu, 0x04u, 0x25u, 0x00u, 0x15u, 0x00u, 0x00u, 0x90u, 0x90u, 0x90u
        };
        memcpy(fake + 0x04F61F00u, TEB_SLOT16_HDR, 12u);

        CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
              rvi_sc_installed_site_count() == RVI_SC_MAX_SITE_COUNT &&
              rvi_sc_tid_hook_mask() == 0x7Fu &&
              rvi_sc_has_gt_tid() &&
              strcmp(rvi_sc_gt_tid_mode_str(), "teb_tls") == 0 &&
              rvi_sc_gt_tid_tls_slot() == 16u &&
              fake[0x03E85810u] == 0xE9u,
              "teb_tls slot=16 installs all 111 sites cleanly");
        CHECK(rvi_sc_uninstall(false) &&
              memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
              memcmp(fake + 0x05332A70u, T_SIG_SCR_TIMER_HLP, 12u) == 0,
              "teb_tls slot=16 uninstalls and restores all 111 sites cleanly");
        VirtualFree(fake, 0u, MEM_RELEASE);
    }

    /* 4. Live call_nop4 -> RX gs:[0x58]; lea rax,[rax+0x80]; ret -> 111 sites with mode=call_nop4 */
    {
        uint8_t *fake = alloc_fake_game_image();
        CHECK(fake != NULL, "alloc fake PE for 111-site call_nop4 test");
        if (!fake) return;
        static const uint8_t TGT_SLOT16[17] = {
            0x65,0x48,0x8B,0x04,0x25, 0x58,0x00,0x00,0x00,
            0x48,0x8D,0x80, 0x80,0x00,0x00,0x00, 0xC3
        };
        commit_page(fake, 0x04F51F00u, 0x40u);
        memcpy(fake + 0x04F51F00u, TGT_SLOT16, sizeof(TGT_SLOT16));
        DWORD old_tp = 0u;
        CHECK(VirtualProtect(fake + 0x04F51F00u, 0x40u, PAGE_EXECUTE_READ, &old_tp) != 0,
              "flip call_nop4 valid target RX");
        uint8_t site_buf[42];
        build_call_nop4_site(site_buf, -0x10005);
        memcpy(fake + 0x04F61F00u, site_buf, sizeof(site_buf));

        CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
              rvi_sc_installed_site_count() == RVI_SC_MAX_SITE_COUNT &&
              rvi_sc_tid_hook_mask() == 0x7Fu &&
              rvi_sc_has_gt_tid() &&
              strcmp(rvi_sc_gt_tid_mode_str(), "call_nop4") == 0 &&
              fake[0x03E85810u] == 0xE9u &&
              fake[0x05332A70u] == 0xE9u &&
              fake[T_AUDIO_DRAIN_RVAS[0]] == 0xE9u &&
              fake[T_AUDIO_DRAIN_RVAS[1]] == 0xE9u,
              "call_nop4 valid 17 B RX target installs all 111 sites cleanly");
        CHECK(rvi_sc_uninstall(false) &&
              memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0 &&
              memcmp(fake + 0x05332A70u, T_SIG_SCR_TIMER_HLP, 12u) == 0 &&
              memcmp(fake + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              memcmp(fake + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0,
              "call_nop4 uninstalls and restores all 111 sites cleanly");
        VirtualFree(fake, 0u, MEM_RELEASE);
    }

    /* 5. Live call_nop4 -> RX push rbp target -> skips to 104 sites with ram + tgt hex dumps */
    {
        uint8_t *fake = alloc_fake_game_image();
        CHECK(fake != NULL, "alloc fake PE for 104-site call_nop4 reject test");
        if (!fake) return;
        static const uint8_t TGT_BAD[6] = { 0x55, 0x48, 0x89, 0xE5, 0x5D, 0xC3 };
        commit_page(fake, 0x04F51F00u, 0x40u);
        memcpy(fake + 0x04F51F00u, TGT_BAD, sizeof(TGT_BAD));
        DWORD old_tp = 0u;
        CHECK(VirtualProtect(fake + 0x04F51F00u, 0x40u, PAGE_EXECUTE_READ, &old_tp) != 0,
              "flip call_nop4 bad target RX");
        uint8_t site_buf[42];
        build_call_nop4_site(site_buf, -0x10005);
        memcpy(fake + 0x04F61F00u, site_buf, sizeof(site_buf));

        CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE) &&
              rvi_sc_installed_site_count() == RVI_SC_CORE_SITE_COUNT &&
              !rvi_sc_has_gt_tid() &&
              strcmp(rvi_sc_gt_tid_mode_str(), "skipped") == 0 &&
              strcmp(rvi_sc_gt_tid_skip_reason(), "sig_get_thread_id_target") == 0 &&
              strlen(rvi_sc_gt_tid_dump_hex()) == 84u &&
              strncmp(rvi_sc_gt_tid_target_dump_hex(), "554889e55dc3", 12u) == 0 &&
              memcmp(fake + 0x03E85810u, T_SIG_GET_GAME_TIMER, 12u) == 0,
              "call_nop4 bad RX target skips cleanly to 104 sites with ram + tgt hex dumps");
        CHECK(rvi_sc_uninstall(false), "call_nop4 reject test uninstalls cleanly");
        VirtualFree(fake, 0u, MEM_RELEASE);
    }
}

static void test_cas_restore_and_ip_range_helper(void) {
    /* 1. rvi_sc_restore_eff_ts_cas: restores +0.0f/-0.0f, never clobbers live non-zero value */
    float eff = 0.0f;
    rvi_sc_restore_eff_ts_cas((volatile int32_t *)&eff, 0.35f);
    CHECK(eff == 0.35f, "CAS restores +0.0f -> 0.35f");

    uint32_t neg_zero = 0x80000000u;
    memcpy(&eff, &neg_zero, sizeof(eff));
    rvi_sc_restore_eff_ts_cas((volatile int32_t *)&eff, 0.50f);
    CHECK(eff == 0.50f, "CAS restores -0.0f -> 0.50f");

    eff = 0.75f;
    rvi_sc_restore_eff_ts_cas((volatile int32_t *)&eff, 0.25f);
    CHECK(eff == 0.75f, "CAS does NOT overwrite live non-zero 0.75f");

    /* 2. rvi_sc_ip_in_ranges exact [start, end) semantics */
    rvi_sc_addr_range ranges[2] = {
        { 0x1000u, 0x1008u },
        { 0x2000u, 0x2010u }
    };
    CHECK(!rvi_sc_ip_in_ranges(0x0FFFu, ranges, 2u), "IP before start not in range");
    CHECK(rvi_sc_ip_in_ranges(0x1000u, ranges, 2u), "IP at start in range");
    CHECK(rvi_sc_ip_in_ranges(0x1007u, ranges, 2u), "IP at end-1 in range");
    CHECK(!rvi_sc_ip_in_ranges(0x1008u, ranges, 2u), "IP at exclusive end not in range");
    CHECK(rvi_sc_ip_in_ranges(0x2005u, ranges, 2u), "IP in second range");
    CHECK(!rvi_sc_ip_in_ranges(0x2005u, NULL, 2u), "NULL ranges returns false");
}

static void test_tequila_and_vodka_dual_compat(void) {
    const char *err = NULL;

    /* 1. Exact SizeOfImage allowlist & launcher classifier */
    CHECK(rvi_sc_is_accepted_image_size(RVI_SC_EXPECTED_IMAGE_SIZE) &&
          rvi_sc_is_accepted_image_size(RVI_SC_TEQUILA_IMAGE_SIZE) &&
          !rvi_sc_is_accepted_image_size(0x06579000u) &&
          !rvi_sc_is_accepted_image_size(0x0B06E000u) &&
          !rvi_sc_is_accepted_image_size(0x0B074000u) &&
          !rvi_sc_is_accepted_image_size(0u),
          "SizeOfImage allowlist accepts strictly 0x0B06D000 and 0x0B073000");

    CHECK(strcmp(rvi_sc_classify_launcher(RVI_SC_EXPECTED_IMAGE_SIZE, RVI_SC_EXPECTED_IMAGE_SIZE), "vodka_0b06d000") == 0 &&
          strcmp(rvi_sc_classify_launcher(RVI_SC_EXPECTED_IMAGE_SIZE, RVI_SC_TEQUILA_IMAGE_SIZE), "tequila_compat") == 0 &&
          strcmp(rvi_sc_classify_launcher(RVI_SC_TEQUILA_IMAGE_SIZE, RVI_SC_TEQUILA_IMAGE_SIZE), "tequila_0b073000") == 0 &&
          strcmp(rvi_sc_classify_launcher(0x06579000u, 0x06579000u), "unknown") == 0 &&
          strcmp(rvi_sc_classify_launcher(RVI_SC_TEQUILA_IMAGE_SIZE, RVI_SC_EXPECTED_IMAGE_SIZE), "unknown") == 0,
          "launcher classifier distinguishes vodka_0b06d000 / tequila_compat / tequila_0b073000 / unknown");

    /* 2. PE header verification matrix (VODKA, Tequila compat, Tequila disk, host/wrong/truncated rejections) */
    uint8_t *hdr = (uint8_t *)VirtualAlloc(NULL, 0x1000u, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    CHECK(hdr != NULL, "alloc PE header page for dual-compat tests");
    if (!hdr) return;

    populate_fake_pe(hdr, RVI_SC_EXPECTED_TIMESTAMP, RVI_SC_EXPECTED_IMAGE_SIZE);
    CHECK(rvi_sc_verify_pe(hdr, RVI_SC_EXPECTED_IMAGE_SIZE, &err) && err == NULL,
          "PE accepts VODKA (0x0B06D000 header, 0x0B06D000 mapped)");
    CHECK(rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE, &err) && err == NULL,
          "PE accepts Tequila compat (0x0B06D000 header, 0x0B073000 mapped)");
    CHECK(rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE + 0x10000u, &err) && err == NULL,
          "PE accepts Tequila compat with larger mapped size");
    CHECK(!rvi_sc_verify_pe(hdr, RVI_SC_EXPECTED_IMAGE_SIZE - 1u, &err) && strcmp(err, "pe_size_mismatch") == 0,
          "PE rejects truncated 0x0B06CFFF for 0x0B06D000 header");

    populate_fake_pe(hdr, RVI_SC_EXPECTED_TIMESTAMP, RVI_SC_TEQUILA_IMAGE_SIZE);
    CHECK(rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE, &err) && err == NULL,
          "PE accepts Tequila disk header (0x0B073000 header, 0x0B073000 mapped)");
    CHECK(!rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE - 1u, &err) && strcmp(err, "pe_size_mismatch") == 0,
          "PE rejects truncated 0x0B072FFF for 0x0B073000 header");
    CHECK(!rvi_sc_verify_pe(hdr, RVI_SC_EXPECTED_IMAGE_SIZE, &err) && strcmp(err, "pe_size_mismatch") == 0,
          "PE rejects 0x0B06D000 backing size for 0x0B073000 header");

    populate_fake_pe(hdr, 0x6B363B8Bu, 0x06579000u); /* Tequila host launcher */
    CHECK(!rvi_sc_verify_pe(hdr, 0x06579000u, &err) && strcmp(err, "pe_timestamp_mismatch") == 0,
          "PE rejects Tequila host launcher (ts=0x6B363B8B, soi=0x06579000)");
    populate_fake_pe(hdr, 0x12345678u, RVI_SC_TEQUILA_IMAGE_SIZE);
    CHECK(!rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE, &err) && strcmp(err, "pe_timestamp_mismatch") == 0,
          "PE rejects wrong timestamp on 0x0B073000 header");
    populate_fake_pe(hdr, RVI_SC_EXPECTED_TIMESTAMP, 0x0B06E000u);
    CHECK(!rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE, &err) && strcmp(err, "pe_size_mismatch") == 0,
          "PE rejects unallowlisted SizeOfImage 0x0B06E000 even with valid timestamp");
    populate_fake_pe(hdr, RVI_SC_EXPECTED_TIMESTAMP, 0x0B074000u);
    CHECK(!rvi_sc_verify_pe(hdr, RVI_SC_TEQUILA_IMAGE_SIZE + 0x1000u, &err) && strcmp(err, "pe_size_mismatch") == 0,
          "PE rejects unallowlisted SizeOfImage 0x0B074000 even with valid timestamp");
    VirtualFree(hdr, 0u, MEM_RELEASE);

    /* 3. 0x043A6B40 retail vs external detour matcher */
    {
        uint8_t b[19];
        CHECK(rvi_sc_match_audio_drain_fn(T_SIG_AUDIO_DRAIN_FN, sizeof(T_SIG_AUDIO_DRAIN_FN)) == (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL,
              "audio_drain_fn matches retail 19 B prologue");
        CHECK(rvi_sc_match_audio_drain_fn(NULL, 19u) == (uint8_t)RVI_SC_AUDIO_DRAIN_SKIPPED &&
              rvi_sc_match_audio_drain_fn(T_SIG_AUDIO_DRAIN_FN, 18u) == (uint8_t)RVI_SC_AUDIO_DRAIN_SKIPPED,
              "audio_drain_fn rejects NULL/short buffer");
        memset(b, 0x90, sizeof(b)); b[0] = 0xE9u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects E9 rel32 detour");
        memset(b, 0x90, sizeof(b)); b[0] = 0xEBu;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects EB rel8 detour");
        memset(b, 0x90, sizeof(b)); b[0] = 0xFFu; b[1] = 0x25u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects FF 25 indirect jump detour");
        memset(b, 0x90, sizeof(b)); b[0] = 0x48u; b[1] = 0xB8u; b[10] = 0xFFu; b[11] = 0xE0u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects mov rax,imm64; jmp rax detour");
        memset(b, 0x90, sizeof(b)); b[0] = 0x48u; b[1] = 0xB8u; b[10] = 0x50u; b[11] = 0xC3u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects mov rax,imm64; push rax; ret detour");
        memset(b, 0x90, sizeof(b)); b[0] = 0x49u; b[1] = 0xBBu; b[10] = 0x41u; b[11] = 0xFFu; b[12] = 0xE3u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects mov r11,imm64; jmp r11 detour");
        memset(b, 0x90, sizeof(b)); b[0] = 0x49u; b[1] = 0xBAu; b[10] = 0x41u; b[11] = 0xFFu; b[12] = 0xE2u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects mov r10,imm64; jmp r10 detour");
        memset(b, 0x90, sizeof(b));
        b[0] = 0x50u; b[1] = 0x48u; b[2] = 0xB8u; b[11] = 0x48u;
        b[12] = 0x87u; b[13] = 0x04u; b[14] = 0x24u; b[15] = 0xC3u;
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC,
              "audio_drain_fn detects push rax; mov rax,imm64; xchg [rsp],rax; ret detour");
        memset(b, 0xCC, sizeof(b));
        CHECK(rvi_sc_match_audio_drain_fn(b, sizeof(b)) == (uint8_t)RVI_SC_AUDIO_DRAIN_SKIPPED,
              "audio_drain_fn rejects unknown non-detour bytes");
    }

    /* 4. Tequila compat (0x0B06D000 header, 0x0B073000 mapped, disk TLS 0, LARP_AUDIO_RING_8=1 E9 hook @ 0x043A6B40):
     *    Installs 109 sites (102 core + 7 tid), leaves 0x043A6B40/0x043A6BE6/0x043A6C9F untouched,
     *    and executes Site A mix_inc stub live on x86-64! */
    {
        uint8_t *teq = alloc_fake_game_image();
        CHECK(teq != NULL, "alloc fake PE for Tequila ring8 mix_inc test");
        if (!teq) return;

        uint8_t ring_hook[19];
        memset(ring_hook, 0x90, sizeof(ring_hook));
        ring_hook[0] = 0xE9u;
        ring_hook[1] = 0x11u;
        ring_hook[2] = 0x22u;
        ring_hook[3] = 0x33u;
        ring_hook[4] = 0x04u;
        memcpy(teq + 0x043A6B40u, ring_hook, sizeof(ring_hook));

        rvi_sc_layout lay;
        CHECK(rvi_sc_verify_pe_and_sites(teq, RVI_SC_TEQUILA_IMAGE_SIZE, &lay, &err) &&
              lay.audio_drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC &&
              lay.audio_drain_sites[0] == NULL &&
              lay.audio_drain_sites[1] == NULL &&
              lay.gt_tid_mode == (uint8_t)RVI_SC_GT_MODE_DISK,
              "Tequila compat + E9 hook @ 0x043A6B40 selects mix_inc and disk mode");

        /* Live x86-64 execution of Site A mix_inc stub (0x006D8DF1) */
        uint8_t *cave = NULL;
        uintptr_t base_try = ((uintptr_t)teq + RVI_SC_EXPECTED_IMAGE_SIZE + 0x10000ull) & ~(uintptr_t)0xFFFFull;
        for (int tries = 0; tries < 256 && !cave; ++tries) {
            cave = (uint8_t *)VirtualAlloc((LPVOID)(base_try + (uintptr_t)tries * 0x100000ull),
                                           RVI_SC_CAVE_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
        }
        CHECK(cave != NULL, "alloc cave for live mix_inc execution test");
        if (cave) {
            static uint8_t fake_audio_hw[0x3CE00];
            memset(fake_audio_hw, 0, sizeof(fake_audio_hw));
            fake_audio_hw[0x3CDF8] = 0xA4u; /* bit 0 clear, other bits set */
            uint32_t mix_init = 100u;
            memcpy(fake_audio_hw + 0x1548, &mix_init, sizeof(mix_init));

            volatile int32_t fz = 0, afz = 0;
            rvi_sc_stub_offsets offs;
            rvi_sc_patch_backup bak;
            uintptr_t dummy_tid[RVI_SC_TID_HOOK_COUNT];
            for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
                dummy_tid[i] = (uintptr_t)&fake_orig_step_timer;
            }
            CHECK(rvi_sc_encode_stubs(cave, RVI_SC_CAVE_SIZE, (uintptr_t)cave, &lay,
                                      (uintptr_t)&fake_orig_step_timer, dummy_tid, &fz, &afz, &offs, &bak, &err) &&
                  offs.audio_drain_off[0] == 0u && offs.audio_drain_off[1] == 0u &&
                  offs.total_bytes == 6784u,
                  "mix_inc encode_stubs emits 109-site cave (6784 B) without drain stubs");

            /* Place ret immediately after Site A (teq + 0x006D8DF1 + 6) so stub jmp-back returns cleanly. */
            DWORD oldp = 0u;
            teq[0x006D8DF1u + 6u] = 0xC3u;
            CHECK(VirtualProtect(teq + 0x006D8DF1u, 0x20u, PAGE_EXECUTE_READ, &oldp) != 0 &&
                  VirtualProtect(cave, RVI_SC_CAVE_SIZE, PAGE_EXECUTE_READ, &oldp) != 0,
                  "flip mix_inc cave + return landing RX");
            FlushInstructionCache(GetCurrentProcess(), teq + 0x006D8DF1u, 0x20u);
            FlushInstructionCache(GetCurrentProcess(), cave, RVI_SC_CAVE_SIZE);

            struct {
                uint8_t  *hw;
                uintptr_t stub_addr;
                uint64_t  rax_out;
                uint64_t  rcx_out;
                uint64_t  cf_out;
            } mctx;
            mctx.hw = fake_audio_hw;
            mctx.stub_addr = (uintptr_t)(cave + offs.audio_gate_off[0]);

            /* Unfrozen: bit 0 unchanged (0xA4), [rsi+0x1548] unchanged (100), rax[63:8]/rcx/CF preserved */
            afz = 0;
            mctx.rax_out = 0u; mctx.rcx_out = 0u; mctx.cf_out = 0u;
            __asm__ volatile (
                "push %%rsi\n\t"
                "mov %[ctx], %%r10\n\t"
                "mov 0(%%r10), %%rsi\n\t"
                "movabs $0x1122334455667788, %%rax\n\t"
                "movabs $0xAABBCCDDEEFF0011, %%rcx\n\t"
                "stc\n\t"
                "call *8(%%r10)\n\t"
                "mov %%rax, 16(%%r10)\n\t"
                "mov %%rcx, 24(%%r10)\n\t"
                "setc %%al\n\t"
                "movzx %%al, %%eax\n\t"
                "mov %%rax, 32(%%r10)\n\t"
                "pop %%rsi\n\t"
                :
                : [ctx] "r" (&mctx)
                : "rax", "rcx", "r10", "cc", "memory"
            );
            uint32_t mix_after = 0u;
            memcpy(&mix_after, fake_audio_hw + 0x1548, sizeof(mix_after));
            CHECK(mctx.rax_out == 0x11223344556677A4ULL &&
                  mctx.rcx_out == 0xAABBCCDDEEFF0011ULL &&
                  mctx.cf_out == 1u &&
                  mix_after == 100u,
                  "mix_inc Site A unfrozen preserves bit 0, [rsi+0x1548]=100, rax[63:8], rcx, CF");

            /* Frozen: 3 mix calls -> [rsi+0x1548] increments 100 -> 103 (clears min_age_mixes=3!), bit 0 forced 1 (0xA5) */
            afz = 1;
            for (int call = 0; call < 3; ++call) {
                mctx.rax_out = 0u; mctx.rcx_out = 0u; mctx.cf_out = 0u;
                __asm__ volatile (
                    "push %%rsi\n\t"
                    "mov %[ctx], %%r10\n\t"
                    "mov 0(%%r10), %%rsi\n\t"
                    "movabs $0x1122334455667788, %%rax\n\t"
                    "movabs $0xAABBCCDDEEFF0011, %%rcx\n\t"
                    "stc\n\t"
                    "call *8(%%r10)\n\t"
                    "mov %%rax, 16(%%r10)\n\t"
                    "mov %%rcx, 24(%%r10)\n\t"
                    "setc %%al\n\t"
                    "movzx %%al, %%eax\n\t"
                    "mov %%rax, 32(%%r10)\n\t"
                    "pop %%rsi\n\t"
                    :
                    : [ctx] "r" (&mctx)
                    : "rax", "rcx", "r10", "cc", "memory"
                );
                CHECK(mctx.rax_out == 0x11223344556677A5ULL &&
                      mctx.rcx_out == 0xAABBCCDDEEFF0011ULL &&
                      mctx.cf_out == 1u,
                      "mix_inc Site A frozen forces bit 0=1 and preserves rax[63:8]/rcx/CF");
            }
            memcpy(&mix_after, fake_audio_hw + 0x1548, sizeof(mix_after));
            CHECK(mix_after == 103u, "mix_inc Site A frozen increments [rsi+0x1548] 100 -> 103 across 3 mix frames");

            VirtualProtect(teq + 0x006D8DF1u, 0x20u, PAGE_READWRITE, &oldp);
            memcpy(teq + 0x006D8DF1u, T_SIG_AUDIO_MIX, sizeof(T_SIG_AUDIO_MIX));
            VirtualFree(cave, 0u, MEM_RELEASE);
        }

        CHECK(rvi_sc_init_at(teq, RVI_SC_TEQUILA_IMAGE_SIZE) &&
              rvi_sc_is_installed() &&
              rvi_sc_installed_site_count() == 109u &&
              rvi_sc_tid_hook_mask() == 0x7Fu &&
              strcmp(rvi_sc_audio_drain_mode_str(), "mix_inc") == 0 &&
              strcmp(rvi_sc_gt_tid_mode_str(), "disk") == 0 &&
              memcmp(teq + 0x043A6B40u, ring_hook, sizeof(ring_hook)) == 0 &&
              memcmp(teq + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              memcmp(teq + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              teq[0x006D8DF1u] == 0xE9u,
              "Tequila compat lifecycle installs 109 sites, leaves 0x043A6B40/0x043A6BE6/0x043A6C9F untouched");
        rvi_sc_module_diag diag;
        rvi_sc_get_module_diag(&diag);
        CHECK(diag.base == (uintptr_t)teq &&
              diag.mod_size == RVI_SC_TEQUILA_IMAGE_SIZE &&
              diag.pe_timestamp == RVI_SC_EXPECTED_TIMESTAMP &&
              diag.pe_size_of_image == RVI_SC_EXPECTED_IMAGE_SIZE &&
              strcmp(diag.source, "init_at") == 0 &&
              strcmp(diag.launcher, "tequila_compat") == 0 &&
              strcmp(diag.drain_mode, "mix_inc") == 0 &&
              strcmp(diag.verify_err, "") == 0,
              "Tequila compat module_diag exact");
        CHECK(rvi_sc_uninstall(false) &&
              memcmp(teq + 0x006D8DF1u, T_SIG_AUDIO_MIX, 6u) == 0 &&
              memcmp(teq + 0x043A6B40u, ring_hook, sizeof(ring_hook)) == 0 &&
              memcmp(teq + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              memcmp(teq + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0,
              "Tequila compat uninstall restores Site A and leaves ring hook & drain sites untouched");
        VirtualFree(teq, 0u, MEM_RELEASE);
    }

    /* 5. Tequila disk header (0x0B073000 header, 0x0B073000 mapped) + LARP_AUDIO_RING_8=0 (retail 0x043A6B40): 111 sites */
    {
        uint8_t *teq = alloc_fake_game_image();
        CHECK(teq != NULL, "alloc fake PE for Tequila 0x0B073000 retail-drain test");
        if (!teq) return;
        populate_fake_pe(teq, RVI_SC_EXPECTED_TIMESTAMP, RVI_SC_TEQUILA_IMAGE_SIZE);
        CHECK(rvi_sc_init_at(teq, RVI_SC_TEQUILA_IMAGE_SIZE) &&
              rvi_sc_installed_site_count() == RVI_SC_MAX_SITE_COUNT &&
              strcmp(rvi_sc_audio_drain_mode_str(), "retail_2slot") == 0 &&
              teq[T_AUDIO_DRAIN_RVAS[0]] == 0xE9u &&
              teq[T_AUDIO_DRAIN_RVAS[1]] == 0xE9u,
              "Tequila 0x0B073000 header + retail 0x043A6B40 installs all 111 sites");
        rvi_sc_module_diag diag;
        rvi_sc_get_module_diag(&diag);
        CHECK(strcmp(diag.launcher, "tequila_0b073000") == 0 &&
              strcmp(diag.drain_mode, "retail_2slot") == 0 &&
              diag.pe_size_of_image == RVI_SC_TEQUILA_IMAGE_SIZE,
              "Tequila 0x0B073000 module_diag exact");
        CHECK(rvi_sc_uninstall(false) &&
              memcmp(teq + T_AUDIO_DRAIN_RVAS[0], T_SIG_AUDIO_DRAIN, 7u) == 0 &&
              memcmp(teq + T_AUDIO_DRAIN_RVAS[1], T_SIG_AUDIO_DRAIN, 7u) == 0,
              "Tequila 0x0B073000 retail uninstall restores drain sites byte-exact");
        VirtualFree(teq, 0u, MEM_RELEASE);
    }

    /* 6. Unknown bytes at 0x043A6B40 fail closed with sig_audio_drain_fn + rva=0x043A6B40 */
    {
        uint8_t *bad = alloc_fake_game_image();
        CHECK(bad != NULL, "alloc fake PE for bad 0x043A6B40 test");
        if (!bad) return;
        memset(bad + 0x043A6B40u, 0xCC, sizeof(T_SIG_AUDIO_DRAIN_FN));
        rvi_sc_layout lay;
        CHECK(!rvi_sc_verify_pe_and_sites(bad, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err) &&
              strcmp(err, "sig_audio_drain_fn") == 0 &&
              rvi_sc_last_err_rva() == 0x043A6B40u,
              "unknown 0x043A6B40 fails closed with sig_audio_drain_fn and rva=0x043A6B40");
        VirtualFree(bad, 0u, MEM_RELEASE);
    }

    /* 7. rvi_sc_init() on test_splitclock.exe itself fails safely and populates module_diag */
    {
        CHECK(!rvi_sc_init() && strcmp(rvi_sc_last_err(), "game_module_not_found") == 0,
              "rvi_sc_init() returns game_module_not_found in non-game host process");
        rvi_sc_module_diag diag;
        rvi_sc_get_module_diag(&diag);
        CHECK(diag.base != 0u && diag.mod_size > 0u &&
              strcmp(diag.verify_err, "") != 0 &&
              (strcmp(diag.source, "main_module") == 0 || strcmp(diag.source, "toolhelp") == 0),
              "rvi_sc_init() failure records non-empty module_diag metadata");
    }
}

int main(void) {
    test_pe_and_site_verification();
    test_rel32_and_stub_encodings_and_live_exec();
    test_timer_freeze_and_clamping();
    test_json_cmd_and_stats_format();
    test_exit_key_state_machine_and_direct_exit();
    test_runtime_lifecycle_mask_and_tamper_restore();
    test_gt_detour_policy_and_live_exec();
    test_optional_gt_tid_104_site_lifecycle();
    test_tequila_and_vodka_dual_compat();
    test_cas_restore_and_ip_range_helper();

    printf("test_splitclock: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail == 0) ? 0 : 1;
}
