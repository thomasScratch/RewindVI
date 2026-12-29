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
    wr_u32(nt + 4u + 4u, timestamp);   /* TimeDateStamp */
    wr_u16(nt + 4u + 16u, 0x00F0u);    /* SizeOfOptionalHeader */
    wr_u16(nt + 24u + 0u, 0x020Bu);    /* PE32+ magic */
    wr_u32(nt + 24u + 56u, image_size);/* SizeOfImage */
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
          lay.cam_blend_sites[3] == fake + 0x04233A27u,
          "extracted global, timer & cam_blend RVAs match exact spec");

    /* 3. Single-byte mismatch at each critical site fails closed with exact err */
    uint32_t tamper_rvas[] = {
        0x02226040u, 0x022264D0u, 0x02226710u, 0x04F7B6A0u, 0x02226729u,
        0x022267D8u, 0x0222681Bu, 0x022268AAu, 0x02226927u,
        0x02226741u, 0x02226759u, 0x0222677Du, 0x0222679Cu, 0x022267B3u, 0x0222670Bu,
        0x022266ADu, 0x03E95835u, 0x022593E4u, 0x04C3F1EDu,
        0x00C4A939u, 0x00F521E7u, 0x00F88E79u, 0x01D5D70Eu,
        0x01F68FDDu, 0x02108EBDu, 0x022594A4u, 0x0289D507u,
        0x04C3F13Fu, 0x05A5524Eu, 0x00BB87A7u, 0x02B1CACCu,
        0x04233659u, 0x0423368Du, 0x0423384Bu, 0x04233A27u
    };
    const char *tamper_errs[] = {
        "sig_step_prologue", "sig_update_prologue", "sig_pause_gate", "sig_is_paused_fn", "sig_e1_read",
        "sig_sys_timer_lea", "sig_cam_timer_lea", "sig_cam_dt_store", "sig_div_site",
        "sig_call0_lea", "sig_call0_e8", "sig_call1_e8", "sig_call2_e8", "sig_call3_e8", "sig_call4_e8",
        "sig_eff_ts_0", "sig_eff_ts_1", "sig_eff_ts_2", "sig_eff_ts_3",
        "sig_eff_ts_4", "sig_eff_ts_5", "sig_eff_ts_6", "sig_eff_ts_7",
        "sig_eff_ts_8", "sig_eff_ts_9", "sig_eff_ts_10", "sig_eff_ts_11",
        "sig_eff_ts_12", "sig_eff_ts_13", "sig_eff_ts_14", "sig_eff_ts_15",
        "sig_cam_blend_0", "sig_cam_blend_1", "sig_cam_blend_2", "sig_cam_blend_3"
    };
    for (size_t i = 0u; i < sizeof(tamper_rvas) / sizeof(tamper_rvas[0]); ++i) {
        uint8_t orig = fake[tamper_rvas[i]];
        fake[tamper_rvas[i]] ^= 0xFFu;
        bool ok = rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err);
        CHECK(!ok && err != NULL && strcmp(err, tamper_errs[i]) == 0, tamper_errs[i]);
        fake[tamper_rvas[i]] = orig;
    }

    /* 4. Single-byte mismatch at EVERY div_guard site fails closed with sig_div_guard */
    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT; ++i) {
        uint8_t orig = fake[T_DIV_GUARD[i].rva];
        fake[T_DIV_GUARD[i].rva] ^= 0xFFu;
        bool ok = rvi_sc_verify_pe_and_sites(fake, RVI_SC_EXPECTED_IMAGE_SIZE, &lay, &err);
        CHECK(!ok && err != NULL && strcmp(err, "sig_div_guard") == 0, "tampered div_guard site rejected");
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
    rvi_sc_stub_offsets offs;
    rvi_sc_patch_backup bak;
    uintptr_t dummy_detour = (uintptr_t)&fake_orig_step_timer;

    CHECK(!rvi_sc_encode_stubs(cave, 32u, (uintptr_t)cave, &lay, dummy_detour, &frozen_flag, &offs, &bak, &err) &&
          strcmp(err, "cave_too_small") == 0,
          "reject cave_too_small");
    CHECK(!rvi_sc_encode_stubs(cave, RVI_SC_CAVE_SIZE, (uintptr_t)fake + 0x100000000ull,
                               &lay, dummy_detour, &frozen_flag, &offs, &bak, &err) &&
          strcmp(err, "rel32_call_overflow") == 0,
          "reject >2 GiB cave rel32 overflow");

    CHECK(rvi_sc_encode_stubs(cave, RVI_SC_CAVE_SIZE, (uintptr_t)cave, &lay, dummy_detour, &frozen_flag, &offs, &bak, &err),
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

    /* Check all 16 eff_ts + 4 cam_blend + 74 div_guard stubs fit inside 16384 B cave */
    printf("cave_total_bytes=%zu (cap=%u)\n", offs.total_bytes, RVI_SC_CAVE_SIZE);
    CHECK(offs.total_bytes > 1104u && offs.total_bytes <= RVI_SC_CAVE_SIZE,
          "all 100 patched sites fit inside 16384 B cave");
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
        VirtualFree(runner, 0u, MEM_RELEASE);
    }
#endif

    VirtualFree(cave, 0u, MEM_RELEASE);
    VirtualFree(fake, 0u, MEM_RELEASE);
}

static void test_timer_freeze_watchdog_and_clamping(void) {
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

    /* 3. Pause-Menu-exempt watchdog (default RVI_SC_WATCHDOG_MS == 5000 ms) */
    CHECK(RVI_SC_WATCHDOG_MS == 5000ull, "RVI_SC_WATCHDOG_MS raised to 5000ms");
    rvi_sc_watchdog_state wd = { true, 1000u };
    CHECK(!rvi_sc_watchdog_tick(&wd, false, false, 6000u, RVI_SC_WATCHDOG_MS) && wd.active,
          "watchdog stays active at exact 5000ms");
    CHECK(!rvi_sc_watchdog_tick(&wd, true, false, 9000u, RVI_SC_WATCHDOG_MS) && wd.active && wd.last_hb_ms == 9000u,
          "e0=true pauses/refreshes watchdog past timeout");
    CHECK(!rvi_sc_watchdog_tick(&wd, false, true, 20000u, RVI_SC_WATCHDOG_MS) && wd.active && wd.last_hb_ms == 20000u,
          "e1=true pauses/refreshes watchdog past timeout");
    CHECK(!rvi_sc_watchdog_tick(&wd, false, false, 25000u, RVI_SC_WATCHDOG_MS) && wd.active,
          "after pause menu closes, full 5000ms window remains");
    CHECK(rvi_sc_watchdog_tick(&wd, false, false, 25001u, RVI_SC_WATCHDOG_MS) && !wd.active,
          "watchdog trips at 5001ms when unpaused");
    wd.active = true; wd.last_hb_ms = 5000u;
    CHECK(rvi_sc_watchdog_tick(&wd, false, false, 4999u, RVI_SC_WATCHDOG_MS) && !wd.active,
          "watchdog fails open on clock rewind");
}

static void test_json_cmd_and_stats_format(void) {
    rvi_sc_cmd cmd;
    CHECK(rvi_sc_json_parse_cmd("{\"active\":true,\"seq\":42,\"mask\":255,\"freeze_fc\":false,\"dt_floor\":false,\"probe\":true,\"query\":true,\"extra\":[1,2]}", &cmd) &&
          cmd.has_active && cmd.active && cmd.has_seq && cmd.seq == 42u &&
          cmd.has_mask && cmd.mask == RVI_SC_MASK_ALL &&
          cmd.has_freeze_fc && !cmd.freeze_fc &&
          cmd.has_probe && cmd.probe && cmd.query,
          "parse full splitclock_cmd ignores legacy dt_floor and clamps mask to 0x1F");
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
    st.e0 = false; st.e1 = true; st.sys_pause = 2u; st.frozen_calls = 99u; st.stalled_fc = 32u; st.watchdog = true;
    char buf[512];
    CHECK(rvi_sc_format_stats(&st, buf, sizeof(buf)) &&
          strcmp(buf,
                 "{\"ready\":true,\"installed\":true,\"active\":false,\"splitclock_ver\":1,"
                 "\"err\":\"ok\\\"1\",\"mask\":15,\"freeze_fc\":true,\"gt\":100,\"dgt\":16,"
                 "\"fc\":50,\"dfc\":1,\"eff_ts\":1.0000,\"cam_dt\":0.0167,\"sys_dt\":0.0000,"
                 "\"e0\":false,\"e1\":true,\"sys_pause\":2,\"frozen_calls\":99,\"stalled_fc\":32,\"watchdog\":true}") == 0,
          "stats JSON exact without dt_floor, with stalled_fc, escaped err, and NaN -> 0.0000");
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
    CHECK(rvi_sc_format_stats(&worst, buf, sizeof(buf)) && strlen(buf) < 400u,
          "worst-case stats JSON length fits well under 512 B");
    printf("stats_worst_len=%zu\n", strlen(buf));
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
          fake[T_DIV_GUARD[RVI_SC_DIV_GUARD_COUNT - 1u].rva] == 0xE9,
          "call/div/eff_ts/cam_blend/div_guard sites patched");

    /* Default freeze_fc MUST be false and stalled_fc MUST be 0 after init! */
    rvi_sc_stats init_st;
    rvi_sc_get_stats(&init_st, false);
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
     * Use real GetTickCount64() while invoking the real rvi_sc_step_timer() detour so its
     * internal GetTickCount64() watchdog stays alive during slot 0/1/4 freeze checks!
     * Explicitly pass freeze_fc=true to prove slot 0 STILL increments frame_count while slots 1..3 freeze fc! */
    uint64_t rt_now = (uint64_t)GetTickCount64();
    rvi_sc_cmd cmd;
    bool emit = false;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    cmd.has_freeze_fc = true; cmd.freeze_fc = true;
    CHECK(rvi_sc_apply_cmd(&cmd, rt_now, &emit) && emit && rvi_sc_is_active(),
          "activate splitclock with freeze_fc=true");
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
    rvi_sc_get_stats(&stall_st, false);
    CHECK(stall_st.stalled_fc == 2u, "live stalled_fc == 2 after 2 slot-0 frames without rvi_sc_tick");

    /* Slot 1 (0x074FA558) continues honoring freeze_fc=true, then advances when freeze_fc=false */
    detour(t_s1, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 0 && t_s1->ms == 1500u && t_s1->frame_count == 15u &&
          t_s1->dt == 0.0f && t_s1->inv_dt == 0.0f && t_s1->dt_ms == 0u,
          "slot 1 freezes frame_count when freeze_fc=true with true zero dt/inv_dt");
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_freeze_fc = true; cmd.freeze_fc = false;
    CHECK(rvi_sc_apply_cmd(&cmd, (uint64_t)GetTickCount64(), &emit) && emit, "switch freeze_fc to false");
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
    CHECK(rvi_sc_apply_cmd(&cmd, (uint64_t)GetTickCount64(), &emit) && emit, "switch mask to 0x1F");
    detour(t_probe, 0.016f, 1.0f, 1u);
    CHECK(g_orig_step_calls == 1 && t_probe->ms == 2016u && t_probe->dt == 0.0f &&
          t_probe->inv_dt == 0.0f && t_probe->dt_ms == 0u,
          "slot 4 frozen under mask 0x1F with true zero dt/inv_dt");

    /* Main-loop lock-free watchdog (deterministic clock injection):
     * - 10.0 s of 250 ms active=true heartbeats NEVER trips
     * - 2.5 s hitch NEVER trips
     * - tiny 1 ms cross-thread GetTickCount64() skew NEVER trips
     * - e0/e1 keep watchdog suspended indefinitely
     * - genuine dead script trips ONCE at 5000 ms, latches against stale active=true,
     *   and requires explicit active=false -> active=true to re-arm. */
    bool wd_tripped = false;
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, 1100u, &emit) && !rvi_sc_is_wd_latched(),
          "refresh hb to synthetic 1100ms for main watchdog test");
    bool hb_10s_ok = true;
    for (uint64_t t = 1350u; t <= 11100u; t += 250u) {
        if (rvi_sc_main_watchdog_at(t - 1u) || !rvi_sc_is_active()) {
            hb_10s_ok = false;
            break;
        }
        if (!rvi_sc_apply_cmd(&cmd, t, &emit) || !rvi_sc_is_active() || rvi_sc_is_wd_latched()) {
            hb_10s_ok = false;
            break;
        }
    }
    CHECK(hb_10s_ok, "40 continuous active=true heartbeats over 10.0s NEVER trip watchdog");
    CHECK(!rvi_sc_main_watchdog_at(11099u) && rvi_sc_is_active(),
          "1ms cross-thread GetTickCount64 skew does NOT falsely trip watchdog");
    CHECK(!rvi_sc_main_watchdog_at(13600u) && rvi_sc_is_active() && *(float *)(fake + 0x06DF5B80u) == 0.0f,
          "2.5s streaming hitch without heartbeat does NOT trip 5000ms watchdog");
    *(uint8_t *)(fake + 0x0ABBE2E0u) = 1u;
    CHECK(!rvi_sc_main_watchdog_at(75000u) && rvi_sc_is_active() && !rvi_sc_wd_tripped_pending(),
          "main watchdog stays suspended indefinitely while e0=1");
    *(uint8_t *)(fake + 0x0ABBE2E0u) = 0u;
    *(uint8_t *)(fake + 0x0ABBE2E1u) = 1u;
    CHECK(!rvi_sc_main_watchdog_at(135000u) && rvi_sc_is_active() && !rvi_sc_wd_tripped_pending(),
          "main watchdog stays suspended indefinitely while e1=1");
    *(uint8_t *)(fake + 0x0ABBE2E1u) = 0u;
    CHECK(!rvi_sc_main_watchdog_at(139999u) && rvi_sc_is_active() && !rvi_sc_wd_tripped_pending(),
          "main watchdog stays frozen at 4999ms");
    CHECK(rvi_sc_main_watchdog_at(140000u) && !rvi_sc_is_active() &&
          rvi_sc_wd_tripped_pending() && rvi_sc_is_wd_latched(),
          "main watchdog trips at exact 5000ms, sets pending and latches");
    CHECK(*(float *)(fake + 0x06DF5B80u) == 0.35f, "eff_ts restored to saved 0.35f on main watchdog thaw");
    /* Calling main watchdog again must NOT double-trip. */
    CHECK(!rvi_sc_main_watchdog_at(146000u) && !rvi_sc_is_active() && rvi_sc_is_wd_latched(),
          "watchdog does NOT double-trip after thaw");
    /* Thread 7 rvi_sc_tick consumes pending flag once it resumes */
    CHECK(rvi_sc_tick(140010u, &emit, &wd_tripped) && wd_tripped && emit &&
          !rvi_sc_wd_tripped_pending() && rvi_sc_is_wd_latched(),
          "rvi_sc_tick consumes wd_tripped_pending and emits watchdog:true while latch holds");
    CHECK(rvi_sc_last_stalled_fc() == 2u,
          "watchdog thaw latched exact stalled_fc == 2 across stall");

    /* Stale active=true without prior active=false MUST be rejected while latched! */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    CHECK(!rvi_sc_apply_cmd(&cmd, 140050u, &emit) && emit &&
          !rvi_sc_is_active() && rvi_sc_is_wd_latched() &&
          *(float *)(fake + 0x06DF5B80u) == 0.35f,
          "stale active=true rejected while watchdog latched (no silent re-arm)");
    CHECK(!rvi_sc_main_watchdog_at(146000u) && !rvi_sc_is_active(),
          "no second watchdog trip after rejected stale active=true");

    rvi_sc_stats st;
    rvi_sc_get_stats(&st, wd_tripped);
    CHECK(st.frozen_calls == 4u && st.stalled_fc == 2u && st.watchdog && !st.active && st.installed,
          "stats reflect 4 frozen calls, stalled_fc=2, and watchdog trip");

    /* Explicit active=false clears the latch so a fresh active=true re-arms cleanly! */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = false;
    CHECK(rvi_sc_apply_cmd(&cmd, 140100u, &emit) && !rvi_sc_is_wd_latched() && !rvi_sc_is_active(),
          "explicit active=false clears watchdog latch");

    /* End-to-end: real rvi_sc_step_timer() with stale heartbeat (>=5000ms) thaws, restores eff_ts, calls orig, sets pending & latch! */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    uint64_t stale_hb = (uint64_t)GetTickCount64() - 5500ull;
    CHECK(rvi_sc_apply_cmd(&cmd, stale_hb, &emit) && rvi_sc_is_active(),
          "re-activate with stale heartbeat (>=5000ms) for step_timer watchdog test");
    detour(t_gt, 0.016f, 1.0f, 1u);
    CHECK(!rvi_sc_is_active() && rvi_sc_wd_tripped_pending() && rvi_sc_is_wd_latched() &&
          g_orig_step_calls == 2 && t_gt->ms == 1016u &&
          *(float *)(fake + 0x06DF5B80u) == 0.35f,
          "step_timer main-loop watchdog thaws stale freeze, calls orig, restores eff_ts, sets pending & latch");
    CHECK(rvi_sc_tick((uint64_t)GetTickCount64(), &emit, &wd_tripped) && wd_tripped && emit &&
          !rvi_sc_wd_tripped_pending(),
          "rvi_sc_tick consumes pending flag from step_timer watchdog trip");
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = false;
    CHECK(rvi_sc_apply_cmd(&cmd, (uint64_t)GetTickCount64(), &emit) && !rvi_sc_is_wd_latched(),
          "clear latch before rvi_sc_tick watchdog test");

    /* Also verify rvi_sc_tick direct watchdog trip when e0/e1 clear and >=5000ms elapsed,
     * plus live rvi_sc_tick advancing last_tick_fc (resetting stalled_fc to 0 while alive). */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, 200000u, &emit) && rvi_sc_is_active(), "re-activate for rvi_sc_tick watchdog test");
    t_gt->frame_count += 3u;
    rvi_sc_get_stats(&st, false);
    CHECK(st.stalled_fc == 3u, "stalled_fc == 3 before live rvi_sc_tick");
    *(uint8_t *)(fake + 0x0ABBE2E0u) = 1u;
    CHECK(!rvi_sc_tick(260000u, &emit, &wd_tripped) && !wd_tripped && rvi_sc_is_active(),
          "rvi_sc_tick e0=1 keeps watchdog alive indefinitely");
    rvi_sc_get_stats(&st, false);
    CHECK(st.stalled_fc == 0u, "live rvi_sc_tick resets stalled_fc to 0");
    t_gt->frame_count += 7u;
    *(uint8_t *)(fake + 0x0ABBE2E0u) = 0u;
    CHECK(!rvi_sc_tick(264999u, &emit, &wd_tripped) && !wd_tripped && rvi_sc_is_active(),
          "rvi_sc_tick stays active at 4999ms unpaused");
    rvi_sc_get_stats(&st, false);
    CHECK(st.stalled_fc == 0u, "alive rvi_sc_tick keeps stalled_fc == 0");
    t_gt->frame_count += 4u;
    CHECK(rvi_sc_tick(265000u, &emit, &wd_tripped) && wd_tripped && emit &&
          !rvi_sc_is_active() && rvi_sc_is_wd_latched() && rvi_sc_last_stalled_fc() == 4u,
          "rvi_sc_tick trips at exact 5000ms unpaused, latches wd and stalled_fc=4");
    /* Large backward clock rewind (>1000ms) fails open cleanly. */
    memset(&cmd, 0, sizeof(cmd));
    cmd.has_active = true; cmd.active = false;
    CHECK(rvi_sc_apply_cmd(&cmd, 265010u, &emit), "clear latch for rewind test");
    cmd.active = true;
    CHECK(rvi_sc_apply_cmd(&cmd, 270000u, &emit) && rvi_sc_is_active(), "re-activate for rewind test");
    CHECK(rvi_sc_main_watchdog_at(268000u) && !rvi_sc_is_active() && rvi_sc_is_wd_latched(),
          "large backward clock rewind (>1000ms) fails open and latches");

    /* Clean byte-exact uninstall restores ALL 100 sites */
    CHECK(rvi_sc_uninstall(false) && !rvi_sc_is_installed(), "clean uninstall succeeds and frees cave");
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

    /* Re-install and tamper one div_guard site -> uninstall refuses to overwrite foreign hook! */
    VirtualProtect(fake + 0x02226040u, 16u, PAGE_READWRITE, &oldp);
    memcpy(fake + 0x02226040u, T_SIG_STEP, sizeof(T_SIG_STEP));
    CHECK(rvi_sc_init_at(fake, RVI_SC_EXPECTED_IMAGE_SIZE), "re-install succeeds for div_guard tamper test");
    uint8_t foreign_dg[8] = { 0xE9, 0x55, 0x66, 0x77, 0x88, 0x90, 0x90, 0x90 };
    memcpy(fake + T_DIV_GUARD[0].rva, foreign_dg, 8u);
    CHECK(!rvi_sc_uninstall(false) && strcmp(rvi_sc_last_err(), "uninstall_site_tampered") == 0,
          "div_guard tamper triggers uninstall_site_tampered and pins cave");
    CHECK(memcmp(fake + T_DIV_GUARD[0].rva, foreign_dg, 8u) == 0,
          "tampered div_guard foreign hook preserved untouched");
    CHECK(memcmp(fake + T_DIV_GUARD[1].rva, T_DIV_GUARD[1].bytes, T_DIV_GUARD[1].len) == 0 &&
          memcmp(fake + T_CAM_BLEND[0].rva, T_CAM_BLEND[0].bytes, 8u) == 0 &&
          memcmp(fake + T_CALLS[0].call_rva, T_CALLS[0].call, 5u) == 0 &&
          memcmp(fake + 0x02226927u, T_SIG_DIV, 10u) == 0,
          "untouched div_guard/cam_blend/call/div sites still restored cleanly");

    VirtualFree(fake, 0u, MEM_RELEASE);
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

int main(void) {
    test_pe_and_site_verification();
    test_rel32_and_stub_encodings_and_live_exec();
    test_timer_freeze_watchdog_and_clamping();
    test_json_cmd_and_stats_format();
    test_runtime_lifecycle_mask_and_tamper_restore();
    test_cas_restore_and_ip_range_helper();

    printf("test_splitclock: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail == 0) ? 0 : 1;
}
