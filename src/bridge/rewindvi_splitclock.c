#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <tlhelp32.h>

#include "rewindvi_splitclock.h"

#include <string.h>

/*
 * Zero-Pause Split-Clock engine for game_scarlett_master.exe (build 1794606036).
 *
 * Verified read-only against D:\Games\Grand Theft Auto VI\game_scarlett_master.exe:
 *   - COFF TimeDateStamp: 0x6AF783D4, SizeOfImage: 184995840 (0x0B06D000), PE32+ AMD64
 *   - fwTimer::StepTimer @ 0x2226040 (ms +0x00, frameCount +0x04, prev_ms +0x08,
 *                                     dt +0x0C, dt_ms +0x10, inv_dt +0x14, frac_ms +0x18)
 *   - fwTimer::Update    @ 0x22264D0
 *   - 5 E8 rel32 call sites (slots 0..3 frozen by default mask 0x0F; slot 4 = probe bit):
 *       0: 0x2226759 -> 0x0ABBEF40 (GAME_TIMER)
 *       1: 0x222677D -> 0x074FA558
 *       2: 0x222679C -> 0x0A943768 (ns_timer)
 *       3: 0x22267B3 -> 0x0856C6B4
 *       4: 0x222670B -> 0x0AB5D010 (probe bit 0x10)
 *   - Safe-div leaf stub @ 0x2226927..0x2226931 (10 B, prevents +INF on 0.0f/-0.0f/subnormals)
 *   - ALL 16 eff_ts (0x06DF5B80) .text writers stubbed (full PE scan; 0 unstubbed):
 *       13x 8 B vmovss (xmm8/xmm0/xmm1), 1x 6 B mov [rip],eax, 2x 10 B mov [rip],1.0f.
 *       0:  0x022266AD (8 B,  xmm8, fwTimer::Update)
 *       1:  0x03E95835 (8 B,  xmm0, SET_TIME_SCALE)
 *       2:  0x022593E4 (8 B,  xmm0)
 *       3:  0x04C3F1ED (8 B,  xmm0)
 *       4:  0x00C4A939 (8 B,  xmm0, vminss clamp, cross-cacheline)
 *       5:  0x00F521E7 (8 B,  xmm0)
 *       6:  0x00F88E79 (8 B,  xmm0, cross-cacheline)
 *       7:  0x01D5D70E (8 B,  xmm0, vminss clamp)
 *       8:  0x01F68FDD (8 B,  xmm1, loop store)
 *       9:  0x02108EBD (8 B,  xmm0, vmaxss clamp, cross-cacheline)
 *       10: 0x022594A4 (8 B,  xmm0, vminss clamp, sister to #2)
 *       11: 0x0289D507 (8 B,  xmm0, vminss clamp)
 *       12: 0x04C3F13F (8 B,  xmm0, vminss clamp, sister to #3, cross-cacheline)
 *       13: 0x05A5524E (6 B,  mov [rip], eax; init helper @ 0x05A55240)
 *       14: 0x00BB87A7 (10 B, mov [rip], 1.0f; caller 0x0283ACDA -> 0x00BB87A0)
 *       15: 0x02B1CACC (10 B, mov [rip], 1.0f; runtime reset in 0x02B1CA30)
 *   - 4 camera blend ramp ns_dt (0x0A943774) readers redirected to cam_dt (0x0A958364, 1.0x)
 *     ONLY while g_sc_frozen != 0 (0 side effects outside freeze; keeps 1st-person blend alive):
 *       0: 0x04233659 (8 B, vmovss xmm1, [0x0A943774])
 *       1: 0x0423368D (8 B, vmovss xmm0, [0x0A943774])
 *       2: 0x0423384B (8 B, vmovss xmm7, [0x0A943774])
 *       3: 0x04233A27 (8 B, vmovss xmm7, [0x0A943774])
 *   - 74 zero-dt/zero-eff_ts divide & reciprocal guard leaf stubs (scanned across ALL
 *     game_scarlett_master.exe .text; 141 candidates audited -> 74 unguarded stubbed,
 *     1 existing stub @ 0x2226927, 66 proven safe/already-guarded/non-dt):
 *       33x DIV_RIP (32 gt_dt + 1 ns_dt; TOCTOU-free frozen path), 28x DIV_REG,
 *       1x DIV_RBP (0x00856047), 12x RCPPS (vbroadcastss dt -> 0.0f across all 4 lanes).
 *       Gated strictly on g_sc_frozen != 0 (unfrozen gameplay is 100% bit-identical retail).
 *       Includes 0x04E74042 (entity vel updater), 0x01418EBD (eff_ts lerp), 0x03C5E7CF/
 *       0x004D94B3 (ns_dt), 0x00A05F95 (pre_len=5 preserves loop target 0x00A05F9E),
 *       0x00830834 (relocated CALL 0x00830BB0), 4x relocated RIP-rel tails.
 *   - 2 audio freeze gate caves (6 B each, zero game-heap writes, retail [g_audioHW+0x3CDF8] & 1):
 *       0: 0x006D8DF1 (audMixerDevice::MixFrame, mov al, [rsi+0x3CDF8])
 *       1: 0x05267E6E (silence output gate 0x05267E60, mov al, [rcx+0x3CDF8])
 *     Forces bit 0 == 1 while g_sc_audio_frozen != 0 (flipped atomically with g_sc_frozen).
 *   - 2 audio command-buffer drain-gate caves (7 B each, inside 0x043A6B40, sole caller 0x006D8DEC):
 *       0: 0x043A6BE6 (add ecx, 3; cmp eax, ecx; jb 0x043A6C62)
 *       1: 0x043A6C9F (add ecx, 3; cmp eax, ecx; jb 0x043A6D1B)
 *     Skips the +3 frame-wait while g_sc_audio_frozen != 0 so ReleaseSemaphore (0x04DAA220)
 *     never starves 0x025A582F's WaitForSingleObject(INFINITE) when Site A skips inc [rsi+0x1548].
 *   - Up to 7 optional pinned-tid timer bypass detours (shared verified 0x04F61F00 helper):
 *       0: 0x03E85810 MISC::GET_GAME_TIMER (12 B) -> (int64_t)(int32_t)sys_ms
 *       1: 0x03E857D0 MISC::_GET_GAME_TIMER_NON_SCALED_CLIPPED (12 B) -> (int64_t)(int32_t)sys_ms
 *       2: 0x03E85740 MISC::GET_FRAME_TIME (12 B) -> (uint64_t)sys_dt_f32_bits
 *       3: 0x03E87170 MISC::GET_REAL_WORLD_TIME (13 B) -> (uint64_t)(sys_ms / 1000u)
 *       4: 0x04C136E0 NETWORK::GET_NETWORK_TIME_ACCURATE (13 B) -> (int64_t)(int32_t)sys_ms
 *       5: 0x04C13730 NETWORK::GET_NETWORK_TIME (13 B) -> (int64_t)(int32_t)sys_ms
 *       6: 0x05332A70 SCRIPT::_REGISTER_SCRIPT_TIMER helper (12 B sig, 5 B patch; types 1,2,4,5,6) -> (uint64_t)sys_ms
 *     Returns live sys_ms/sys_dt ONLY when g_sc_frozen != 0, caller return address
 *     is inside game .text, and SCRIPT::GET_ID_OF_THIS_THREAD (0x04F61F00) == pinned_tid.
 *     Matches disk, teb_tls (gs:[0x1480..0x1678]+3xNOP), or call_nop4 (verified leaf target).
 *     ViceHook/RewindVI calls (outside game .text) still read exact frozen gt_ms (dgt == 0).
 *   - Pause flags (0x0ABBE2E0, 0x0ABBE2E1, 0x07446278) are read-only here, NEVER written.
 *   - Slot 0 (GAME_TIMER @ 0x0ABBEF40) always advances frame_count (+1) while frozen so
 *     ViceHook.dll @ 0x0F8A1 never stalls script thread 7. Frozen timers always write
 *     TRUE ZERO: prev_ms=ms, dt=0.0f, dt_ms=0, inv_dt=0.0f (ms/frac_ms preserved verbatim).
 *   - Live .text patching & restoration suspend all other process threads and verify
 *     every thread's Rip lies outside all target patch ranges (and cave on uninstall).
 *   - Runtime toggles are strictly atomic InterlockedExchange(&g_sc_frozen, 0/1) +
 *     eff_ts save / CAS restore (0 -> saved, never clobbering a live setter).
 */

/* ---- Verified RVAs ---- */
#define RVI_SC_RVA_STEP_TIMER      0x02226040u
#define RVI_SC_RVA_UPDATE          0x022264D0u
#define RVI_SC_RVA_PAUSE_GATE      0x02226710u
#define RVI_SC_RVA_IS_PAUSED_FN    0x04F7B6A0u
#define RVI_SC_RVA_E1_READ         0x02226729u
#define RVI_SC_RVA_SYS_TIMER_LEA   0x022267D8u
#define RVI_SC_RVA_CAM_TIMER_LEA   0x0222681Bu
#define RVI_SC_RVA_CAM_DT_STORE    0x022268AAu
#define RVI_SC_RVA_DIV_SITE        0x02226927u
#define RVI_SC_RVA_AUDIO_MIX_GATE     0x006D8DF1u
#define RVI_SC_RVA_AUDIO_SIL_GATE     0x05267E6Eu
#define RVI_SC_RVA_AUDIO_DRAIN_FN     0x043A6B40u
#define RVI_SC_RVA_AUDIO_DRAIN_0      0x043A6BE6u
#define RVI_SC_RVA_AUDIO_DRAIN_0_SKIP 0x043A6C62u
#define RVI_SC_RVA_AUDIO_DRAIN_1      0x043A6C9Fu
#define RVI_SC_RVA_AUDIO_DRAIN_1_SKIP 0x043A6D1Bu
#define RVI_SC_RVA_GET_GAME_TIMER     0x03E85810u
#define RVI_SC_RVA_NS_CLIPPED         0x03E857D0u
#define RVI_SC_RVA_GET_FRAME_TIME     0x03E85740u
#define RVI_SC_RVA_GET_REAL_WORLD     0x03E87170u
#define RVI_SC_RVA_NET_TIME_ACC       0x04C136E0u
#define RVI_SC_RVA_NET_TIME           0x04C13730u
#define RVI_SC_RVA_SCR_TIMER_HLP      0x05332A70u
#define RVI_SC_RVA_GET_THREAD_ID      0x04F61F00u

#define RVI_SC_RVA_TIMER_ABBEF40   0x0ABBEF40u
#define RVI_SC_RVA_TIMER_74FA558   0x074FA558u
#define RVI_SC_RVA_TIMER_A943768   0x0A943768u
#define RVI_SC_RVA_TIMER_856C6B4   0x0856C6B4u
#define RVI_SC_RVA_TIMER_AB5D010   0x0AB5D010u
#define RVI_SC_RVA_TIMER_SYS       0x0A943788u
#define RVI_SC_RVA_TIMER_CAM       0x0A958358u
#define RVI_SC_RVA_EFF_TS          0x06DF5B80u
#define RVI_SC_RVA_E0              0x0ABBE2E0u
#define RVI_SC_RVA_E1              0x0ABBE2E1u
#define RVI_SC_RVA_SYS_PAUSE       0x07446278u
#define RVI_SC_RVA_NS_DT           0x0A943774u
#define RVI_SC_RVA_CAM_DT          0x0A958364u
#define RVI_SC_RVA_SYS_DT          0x0A943794u

#define RVI_SC_JSON_MAX_INPUT      4096u
#define RVI_SC_JSON_MAX_DEPTH      16

/* ---- Byte-exact signatures from game_scarlett_master.exe ---- */
static const uint8_t SIG_STEP_PROLOGUE[16] = {
    0x45, 0x84, 0xC9, 0x74, 0x51, 0xC5, 0xFA, 0x10,
    0x1D, 0x73, 0x3E, 0xF3, 0x03, 0x80, 0x3D, 0x6C
};

static const uint8_t SIG_UPDATE_PROLOGUE[19] = {
    0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x70, 0xC5,
    0x78, 0x29, 0x4C, 0x24, 0x60, 0xC5, 0x78, 0x29,
    0x44, 0x24, 0x50
};

static const uint8_t SIG_PAUSE_GATE[12] = {
    0x40, 0x8A, 0x3D, 0xC9, 0x7B, 0x99, 0x08, 0x40,
    0x84, 0xFF, 0x75, 0x09
};

static const uint8_t SIG_IS_PAUSED_FN[11] = {
    0x80, 0x3D, 0xD1, 0xAB, 0x4C, 0x02, 0x00, 0x0F,
    0x95, 0xC0, 0xC3
};

static const uint8_t SIG_E1_READ[6] = {
    0x8A, 0x05, 0xB2, 0x7B, 0x99, 0x08
};

static const uint8_t SIG_SYS_TIMER_LEA[7] = {
    0x48, 0x8D, 0x0D, 0xA9, 0xCF, 0x71, 0x08
};

static const uint8_t SIG_CAM_TIMER_LEA[7] = {
    0x48, 0x8D, 0x0D, 0x36, 0x1B, 0x73, 0x08
};

static const uint8_t SIG_CAM_DT_STORE[8] = {
    0xC5, 0xFA, 0x11, 0x05, 0xB2, 0x1A, 0x73, 0x08
};

static const uint8_t SIG_DIV_SITE[10] = {
    0xC5, 0xCA, 0x5E, 0xC0, 0xC5, 0xF8, 0x28, 0x74,
    0x24, 0x30
};

static const uint8_t SIG_AUDIO_MIX_GATE[10] = {
    0x8A, 0x86, 0xF8, 0xCD, 0x03, 0x00, 0xA8, 0x01,
    0x74, 0x4B
};

static const uint8_t SIG_AUDIO_SIL_GATE[8] = {
    0x8A, 0x81, 0xF8, 0xCD, 0x03, 0x00, 0x24, 0x01
};

/* Retail 0x043A6B40 entry prologue (19 B); hooked at entry by Tequila LARP_AUDIO_RING_8=1. */
static const uint8_t SIG_AUDIO_DRAIN_FN[19] = {
    0x41, 0x57, 0x41, 0x56, 0x56, 0x57, 0x53, 0x48,
    0x83, 0xEC, 0x40, 0x66, 0x83, 0x3D, 0x05, 0x2E,
    0x74, 0x05, 0x00
};

/* add ecx, 3; cmp eax, ecx; jb +0x75; mov rax, [rbx]; test rax, rax */
static const uint8_t SIG_AUDIO_DRAIN[13] = {
    0x83, 0xC1, 0x03, 0x39, 0xC8, 0x72, 0x75,
    0x48, 0x8B, 0x03, 0x48, 0x85, 0xC0
};

static const uint8_t SIG_GET_GAME_TIMER[12] = {
    0x56, 0x48, 0x83, 0xEC, 0x20, 0x83, 0x79, 0x10,
    0x00, 0x48, 0x89, 0xCE
};

static const uint8_t SIG_NATIVE_13B[13] = {
    0x56, 0x57, 0x48, 0x83, 0xEC, 0x28, 0x83, 0x79,
    0x10, 0x00, 0x48, 0x89, 0xCE
};

/* Verify full 12 B prologue; patch ONLY first 5 B (push rsi; sub rsp, 0x30) so ja +0x69 is never relocated. */
static const uint8_t SIG_SCR_TIMER_HLP[12] = {
    0x56, 0x48, 0x83, 0xEC, 0x30, 0xFF, 0xC9, 0x83,
    0xF9, 0x07, 0x77, 0x69
};

typedef struct rvi_sc_tid_hook_spec {
    uint32_t       rva;
    uint8_t        sig_len;
    uint8_t        patch_len;
    const uint8_t *sig;
    const char    *name;
    const char    *err_sig;
} rvi_sc_tid_hook_spec;

static const rvi_sc_tid_hook_spec SC_TID_SPECS[RVI_SC_TID_HOOK_COUNT] = {
    { RVI_SC_RVA_GET_GAME_TIMER, 12u, 12u, SIG_GET_GAME_TIMER, "gt",      "sig_get_game_timer" },
    { RVI_SC_RVA_NS_CLIPPED,     12u, 12u, SIG_GET_GAME_TIMER, "ns",      "sig_ns_clipped"     },
    { RVI_SC_RVA_GET_FRAME_TIME, 12u, 12u, SIG_GET_GAME_TIMER, "ft",      "sig_get_frame_time" },
    { RVI_SC_RVA_GET_REAL_WORLD, 13u, 13u, SIG_NATIVE_13B,     "rwt",     "sig_get_real_world" },
    { RVI_SC_RVA_NET_TIME_ACC,   13u, 13u, SIG_NATIVE_13B,     "net_acc", "sig_net_time_acc"   },
    { RVI_SC_RVA_NET_TIME,       13u, 13u, SIG_NATIVE_13B,     "net",     "sig_net_time"       },
    { RVI_SC_RVA_SCR_TIMER_HLP,  12u,  5u, SIG_SCR_TIMER_HLP,  "scr_tmr", "sig_scr_timer_hlp"  }
};

static const uint8_t SIG_GET_THREAD_ID[42] = {
    0x65, 0x48, 0x8B, 0x04, 0x25, 0x58, 0x00, 0x00,
    0x00, 0x48, 0x8B, 0x00, 0x48, 0x8B, 0x90, 0x78,
    0x14, 0x00, 0x00, 0x31, 0xC0, 0x48, 0x85, 0xD2,
    0x75, 0x03, 0x89, 0x01, 0xC3, 0x48, 0x8B, 0x42,
    0x08, 0x8B, 0x80, 0x48, 0x03, 0x00, 0x00, 0x89,
    0x01, 0xC3
};

typedef struct rvi_sc_audio_gate_spec {
    uint32_t       rva;
    const uint8_t *sig;
    size_t         sig_len;
    const char    *err_sig;
} rvi_sc_audio_gate_spec;

static const rvi_sc_audio_gate_spec SC_AUDIO_SPECS[RVI_SC_AUDIO_GATE_COUNT] = {
    { RVI_SC_RVA_AUDIO_MIX_GATE, SIG_AUDIO_MIX_GATE, sizeof(SIG_AUDIO_MIX_GATE), "sig_audio_mix_gate" },
    { RVI_SC_RVA_AUDIO_SIL_GATE, SIG_AUDIO_SIL_GATE, sizeof(SIG_AUDIO_SIL_GATE), "sig_audio_sil_gate" }
};

typedef struct rvi_sc_audio_drain_spec {
    uint32_t       rva;
    uint32_t       skip_rva;
    const uint8_t *sig;
    size_t         sig_len;
    const char    *err_sig;
} rvi_sc_audio_drain_spec;

static const rvi_sc_audio_drain_spec SC_AUDIO_DRAIN_SPECS[RVI_SC_AUDIO_DRAIN_COUNT] = {
    { RVI_SC_RVA_AUDIO_DRAIN_0, RVI_SC_RVA_AUDIO_DRAIN_0_SKIP, SIG_AUDIO_DRAIN, sizeof(SIG_AUDIO_DRAIN), "sig_audio_drain_0" },
    { RVI_SC_RVA_AUDIO_DRAIN_1, RVI_SC_RVA_AUDIO_DRAIN_1_SKIP, SIG_AUDIO_DRAIN, sizeof(SIG_AUDIO_DRAIN), "sig_audio_drain_1" }
};

typedef struct rvi_sc_call_spec {
    uint32_t    lea_rva;
    uint32_t    call_rva;
    uint32_t    timer_rva;
    uint8_t     lea_bytes[7];
    uint8_t     call_bytes[5];
    const char *err_lea;
    const char *err_call;
    const char *err_target;
} rvi_sc_call_spec;

static const rvi_sc_call_spec SC_CALL_SPECS[RVI_SC_TIMER_COUNT] = {
    {
        0x02226741u, 0x02226759u, RVI_SC_RVA_TIMER_ABBEF40,
        { 0x48, 0x8D, 0x0D, 0xF8, 0x87, 0x99, 0x08 },
        { 0xE8, 0xE2, 0xF8, 0xFF, 0xFF },
        "sig_call0_lea", "sig_call0_e8", "target_call0"
    },
    {
        0x02226769u, 0x0222677Du, RVI_SC_RVA_TIMER_74FA558,
        { 0x48, 0x8D, 0x0D, 0xE8, 0x3D, 0x2D, 0x05 },
        { 0xE8, 0xBE, 0xF8, 0xFF, 0xFF },
        "sig_call1_lea", "sig_call1_e8", "target_call1"
    },
    {
        0x0222678Au, 0x0222679Cu, RVI_SC_RVA_TIMER_A943768,
        { 0x48, 0x8D, 0x0D, 0xD7, 0xCF, 0x71, 0x08 },
        { 0xE8, 0x9F, 0xF8, 0xFF, 0xFF },
        "sig_call2_lea", "sig_call2_e8", "target_call2"
    },
    {
        0x022267A1u, 0x022267B3u, RVI_SC_RVA_TIMER_856C6B4,
        { 0x48, 0x8D, 0x0D, 0x0C, 0x5F, 0x34, 0x06 },
        { 0xE8, 0x88, 0xF8, 0xFF, 0xFF },
        "sig_call3_lea", "sig_call3_e8", "target_call3"
    },
    {
        0x022266F3u, 0x0222670Bu, RVI_SC_RVA_TIMER_AB5D010,
        { 0x48, 0x8D, 0x0D, 0x16, 0x69, 0x93, 0x08 },
        { 0xE8, 0x30, 0xF9, 0xFF, 0xFF },
        "sig_call4_lea", "sig_call4_e8", "target_call4"
    }
};

enum {
    RVI_SC_EFF_VMOVSS    = 0,
    RVI_SC_EFF_MOV_EAX   = 1,
    RVI_SC_EFF_MOV_IMM32 = 2
};

typedef struct rvi_sc_eff_spec {
    uint32_t    rva;
    uint8_t     len;
    uint8_t     kind;
    uint8_t     disp_off;
    uint8_t     bytes[10];
    const char *err_sig;
    const char *err_target;
} rvi_sc_eff_spec;

static const rvi_sc_eff_spec SC_EFF_SPECS[RVI_SC_EFF_TS_WRITER_COUNT] = {
    { 0x022266ADu,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0x7A, 0x11, 0x05, 0xCB, 0xF4, 0xBC, 0x04 },             "sig_eff_ts_0",  "target_eff_ts_0"  },
    { 0x03E95835u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x43, 0x03, 0xF6, 0x02 },             "sig_eff_ts_1",  "target_eff_ts_1"  },
    { 0x022593E4u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x94, 0xC7, 0xB9, 0x04 },             "sig_eff_ts_2",  "target_eff_ts_2"  },
    { 0x04C3F1EDu,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x8B, 0x69, 0x1B, 0x02 },             "sig_eff_ts_3",  "target_eff_ts_3"  },
    { 0x00C4A939u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x3F, 0xB2, 0x1A, 0x06 },             "sig_eff_ts_4",  "target_eff_ts_4"  },
    { 0x00F521E7u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x91, 0x39, 0xEA, 0x05 },             "sig_eff_ts_5",  "target_eff_ts_5"  },
    { 0x00F88E79u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0xFF, 0xCC, 0xE6, 0x05 },             "sig_eff_ts_6",  "target_eff_ts_6"  },
    { 0x01D5D70Eu,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x6A, 0x84, 0x09, 0x05 },             "sig_eff_ts_7",  "target_eff_ts_7"  },
    { 0x01F68FDDu,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x0D, 0x9B, 0xCB, 0xE8, 0x04 },             "sig_eff_ts_8",  "target_eff_ts_8"  },
    { 0x02108EBDu,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0xBB, 0xCC, 0xCE, 0x04 },             "sig_eff_ts_9",  "target_eff_ts_9"  },
    { 0x022594A4u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0xD4, 0xC6, 0xB9, 0x04 },             "sig_eff_ts_10", "target_eff_ts_10" },
    { 0x0289D507u,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x71, 0x86, 0x55, 0x04 },             "sig_eff_ts_11", "target_eff_ts_11" },
    { 0x04C3F13Fu,  8u, RVI_SC_EFF_VMOVSS,    4u, { 0xC5, 0xFA, 0x11, 0x05, 0x39, 0x6A, 0x1B, 0x02 },             "sig_eff_ts_12", "target_eff_ts_12" },
    { 0x05A5524Eu,  6u, RVI_SC_EFF_MOV_EAX,   2u, { 0x89, 0x05, 0x2C, 0x09, 0x3A, 0x01 },                         "sig_eff_ts_13", "target_eff_ts_13" },
    { 0x00BB87A7u, 10u, RVI_SC_EFF_MOV_IMM32, 2u, { 0xC7, 0x05, 0xCF, 0xD3, 0x23, 0x06, 0x00, 0x00, 0x80, 0x3F }, "sig_eff_ts_14", "target_eff_ts_14" },
    { 0x02B1CACCu, 10u, RVI_SC_EFF_MOV_IMM32, 2u, { 0xC7, 0x05, 0xAA, 0x90, 0x2D, 0x04, 0x00, 0x00, 0x80, 0x3F }, "sig_eff_ts_15", "target_eff_ts_15" }
};

typedef struct rvi_sc_cam_blend_spec {
    uint32_t    rva;
    uint8_t     bytes[8];
    const char *err_sig;
    const char *err_target;
} rvi_sc_cam_blend_spec;

static const rvi_sc_cam_blend_spec SC_CAM_BLEND_SPECS[RVI_SC_CAM_BLEND_COUNT] = {
    { 0x04233659u, { 0xC5, 0xFA, 0x10, 0x0D, 0x13, 0x01, 0x71, 0x06 }, "sig_cam_blend_0", "target_cam_blend_0" },
    { 0x0423368Du, { 0xC5, 0xFA, 0x10, 0x05, 0xDF, 0x00, 0x71, 0x06 }, "sig_cam_blend_1", "target_cam_blend_1" },
    { 0x0423384Bu, { 0xC5, 0xFA, 0x10, 0x3D, 0x21, 0xFF, 0x70, 0x06 }, "sig_cam_blend_2", "target_cam_blend_2" },
    { 0x04233A27u, { 0xC5, 0xFA, 0x10, 0x3D, 0x45, 0xFD, 0x70, 0x06 }, "sig_cam_blend_3", "target_cam_blend_3" }
};

enum {
    RVI_SC_DG_DIV_REG = 0,
    RVI_SC_DG_DIV_RIP = 1,
    RVI_SC_DG_DIV_RBP = 2,
    RVI_SC_DG_RCPPS   = 3
};

enum {
    RVI_SC_TAIL_RAW  = 0,
    RVI_SC_TAIL_CALL = 1,
    RVI_SC_TAIL_RIP  = 2
};

typedef struct rvi_sc_div_guard_spec {
    uint32_t rva;
    uint8_t  len;
    uint8_t  pre_len;
    uint8_t  div_len;
    uint8_t  kind;
    uint8_t  dst;
    uint8_t  src1;
    uint8_t  src2;
    uint32_t mem_rva;
    uint8_t  tail_kind;
    uint8_t  tail_disp_off;
    uint32_t tail_tgt_rva;
    uint8_t  bytes[RVI_SC_DIV_GUARD_MAX_LEN];
} rvi_sc_div_guard_spec;

static const rvi_sc_div_guard_spec SC_DIV_GUARD_SPECS[RVI_SC_DIV_GUARD_COUNT] = {
    { 0x002C3B65u,  8u, 0u, 4u, RVI_SC_DG_DIV_REG ,  3u,  1u,  2u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0xDA, 0xC5, 0x78, 0x2E, 0xC3 } }, /* reg_002C3B65 */
    { 0x002C3DF5u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  9u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x7A, 0x5E, 0x0D, 0x4F, 0xB1, 0x8F, 0x0A } }, /* gt_dt_002C3DF5 */
    { 0x002D12E3u,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  1u,  1u, 12u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x72, 0x5E, 0xCC } }, /* reg_002D12E3 */
    { 0x002D1ECCu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  2u,  2u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xEA, 0x5E, 0x15, 0x78, 0xD0, 0x8E, 0x0A } }, /* gt_dt_002D1ECC */
    { 0x00326EC5u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x7F, 0x80, 0x89, 0x0A } }, /* gt_dt_00326EC5 */
    { 0x003622DAu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0x6A, 0xCC, 0x85, 0x0A } }, /* gt_dt_003622DA */
    { 0x004D94B3u, 12u, 0u, 4u, RVI_SC_DG_DIV_REG ,  8u,  0u,  7u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x7A, 0x5E, 0xC7, 0xC5, 0x7A, 0x11, 0x83, 0x94, 0x00, 0x00, 0x00 } }, /* reg_ns_004D94B3 */
    { 0x00750F87u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xBD, 0xDF, 0x46, 0x0A } }, /* gt_dt_00750F87 */
    { 0x00779814u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  6u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x35, 0x30, 0x57, 0x44, 0x0A } }, /* gt_dt_00779814 */
    { 0x007799E5u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  2u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x15, 0x5F, 0x55, 0x44, 0x0A } }, /* gt_dt_007799E5 */
    { 0x00830834u,  9u, 0u, 4u, RVI_SC_DG_DIV_REG ,  9u,  0u,  6u, 0x00000000u, RVI_SC_TAIL_CALL, 1u, 0x00830BB0u, { 0xC5, 0x7A, 0x5E, 0xCE, 0xE8, 0x73, 0x03, 0x00, 0x00 } }, /* reg_00830834 */
    { 0x00830DC1u,  9u, 0u, 4u, RVI_SC_DG_DIV_REG , 11u,  7u,  6u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x42, 0x5E, 0xDE, 0xC4, 0x41, 0x32, 0x5C, 0xEA } }, /* ip_00830DC1 */
    { 0x00856047u,  8u, 0u, 8u, RVI_SC_DG_DIV_RBP ,  0u, 12u,  0u, 0x00000CD4u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x9A, 0x5E, 0x85, 0xD4, 0x0C, 0x00, 0x00 } }, /* ip_rbp_00856047 */
    { 0x00A05F95u,  9u, 5u, 4u, RVI_SC_DG_DIV_REG ,  7u,  0u,  6u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xBB, 0x63, 0x00, 0x00, 0x00, 0xC5, 0xFA, 0x5E, 0xFE } }, /* reg_00A05F9A */
    { 0x00BE2B5Fu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0xE5, 0xC3, 0xFD, 0x09 } }, /* gt_dt_00BE2B5F */
    { 0x00D8DFC6u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0x7E, 0x0F, 0xE3, 0x09 } }, /* gt_dt_00D8DFC6 */
    { 0x010E5A83u,  9u, 0u, 4u, RVI_SC_DG_DIV_REG , 12u, 12u,  7u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x1A, 0x5E, 0xE7, 0xC4, 0x42, 0x61, 0xBC, 0xDA } }, /* reg_010E5A83 */
    { 0x0113A6D7u,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  3u,  2u,  2u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xDA, 0xC4, 0xE2, 0x61, 0xBA, 0xE2 } }, /* rcp_0113A6D7 */
    { 0x0113AAD3u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0x71, 0x44, 0xA8, 0x09 } }, /* gt_dt_0113AAD3 */
    { 0x0137ECAFu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0x95, 0x02, 0x84, 0x09 } }, /* gt_dt_0137ECAF */
    { 0x01418EBDu,  9u, 0u, 4u, RVI_SC_DG_DIV_REG ,  0u,  6u,  3u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xCA, 0x5E, 0xC3, 0xC5, 0xFA, 0x58, 0x46, 0x18 } }, /* eff_lerp_01418EBD XCL */
    { 0x014A785Du,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  0u,  0u,  8u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC0 } }, /* reg_014A785D */
    { 0x014A78A9u,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  1u,  9u,  8u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x32, 0x5E, 0xC8 } }, /* reg_014A78A9 */
    { 0x0172A6B1u,  5u, 0u, 5u, RVI_SC_DG_RCPPS   ,  0u, 14u, 14u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x78, 0x53, 0xC6 } }, /* rcp_0172A6B1 */
    { 0x0172AB78u,  8u, 0u, 4u, RVI_SC_DG_DIV_REG ,  7u,  0u,  6u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0xFE, 0xC5, 0xF0, 0x59, 0xC1 } }, /* reg_0172AB78 */
    { 0x0185E3E8u,  8u, 0u, 4u, RVI_SC_DG_DIV_REG ,  1u,  1u,  0u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0xC8, 0xC5, 0xF8, 0x57, 0xC0 } }, /* mul_0185E3E8 */
    { 0x01ACB4FAu,  8u, 0u, 4u, RVI_SC_DG_RCPPS   ,  2u,  1u,  1u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0xC5, 0xF8, 0x5C, 0x07 } }, /* rcp_01ACB4FA XCL */
    { 0x020769A4u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xA0, 0x85, 0xB4, 0x08 } }, /* gt_dt_020769A4 */
    { 0x02090715u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x2F, 0xE8, 0xB2, 0x08 } }, /* gt_dt_02090715 */
    { 0x02090E89u,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  2u,  1u,  1u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0xC4, 0xE2, 0x69, 0xBA, 0xD9 } }, /* rcp_02090E89 */
    { 0x02094EFEu, 13u, 0u, 4u, RVI_SC_DG_DIV_REG ,  2u,  0u,  6u, 0x00000000u, RVI_SC_TAIL_RIP , 5u, 0x05FC6F10u, { 0xC5, 0xFA, 0x5E, 0xD6, 0xC4, 0xE2, 0x79, 0x18, 0x0D, 0x05, 0x20, 0xF3, 0x03 } }, /* reg_02094EFE XCL */
    { 0x025022F5u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0x4F, 0xCC, 0x6B, 0x08 } }, /* gt_dt_025022F5 */
    { 0x02548854u,  9u, 0u, 4u, RVI_SC_DG_DIV_REG ,  0u,  0u,  2u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0xC2, 0xC4, 0xE2, 0x79, 0x18, 0xC0 } }, /* mul_02548854 */
    { 0x02C94EACu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  7u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x3D, 0x98, 0xA0, 0xF2, 0x07 } }, /* gt_dt_02C94EAC */
    { 0x02E17FCCu,  9u, 0u, 4u, RVI_SC_DG_DIV_REG ,  0u,  3u,  0u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xE2, 0x5E, 0xC0, 0xC4, 0xE2, 0x71, 0xB9, 0x01 } }, /* reg_02E17FCC */
    { 0x030A69AFu,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  1u,  1u, 11u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x72, 0x5E, 0xCB } }, /* reg_030A69AF */
    { 0x0334FD23u,  9u, 0u, 4u, RVI_SC_DG_DIV_REG ,  1u,  1u,  2u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0xCA, 0xC4, 0xC1, 0x30, 0x59, 0xD1 } }, /* mul_0334FD23 */
    { 0x0339BA9Cu,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  2u,  1u,  1u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0x48, 0x89, 0x44, 0x24, 0x38 } }, /* rcp_0339BA9C */
    { 0x034CB251u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xF3, 0x3C, 0x6F, 0x07 } }, /* gt_dt_034CB251 */
    { 0x034D59F9u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x0D, 0x4B, 0x95, 0x6E, 0x07 } }, /* gt_dt_034D59F9 XCL */
    { 0x035F5297u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0xAD, 0x9C, 0x5C, 0x07 } }, /* gt_dt_035F5297 */
    { 0x03646428u,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  0u,  0u,  8u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC0 } }, /* reg_03646428 */
    { 0x0364645Du,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  1u, 10u,  8u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x2A, 0x5E, 0xC8 } }, /* reg_0364645D */
    { 0x036464D9u, 13u, 0u, 4u, RVI_SC_DG_DIV_REG ,  2u,  3u,  6u, 0x00000000u, RVI_SC_TAIL_RIP , 5u, 0x05FC6F10u, { 0xC5, 0xE2, 0x5E, 0xD6, 0xC4, 0xE2, 0x79, 0x18, 0x1D, 0x2A, 0x0A, 0x98, 0x02 } }, /* ip_036464D9 */
    { 0x0370225Au,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xEA, 0xCC, 0x4B, 0x07 } }, /* gt_dt_0370225A */
    { 0x037D778Au,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xBA, 0x77, 0x3E, 0x07 } }, /* gt_dt_037D778A */
    { 0x0396D9B5u,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  1u,  0u,  0u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xC8, 0xC4, 0xE2, 0x71, 0xBA, 0xD0 } }, /* rcp_0396D9B5 */
    { 0x0396DB99u,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  1u,  0u,  0u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xC8, 0xC4, 0xE2, 0x71, 0xBA, 0xD0 } }, /* rcp_0396DB99 */
    { 0x03A4A84Bu, 12u, 0u, 4u, RVI_SC_DG_DIV_REG ,  0u,  0u,  7u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0xC7, 0xC5, 0xFA, 0x11, 0x86, 0x48, 0x08, 0x00, 0x00 } }, /* reg_03A4A84B */
    { 0x03A4C12Au,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  0u,  0u, 12u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC4 } }, /* mul_03A4C12A */
    { 0x03AF1D53u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xF1, 0xD1, 0x0C, 0x07 } }, /* gt_dt_03AF1D53 */
    { 0x03AF54D8u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x6C, 0x9A, 0x0C, 0x07 } }, /* gt_dt_03AF54D8 */
    { 0x03AF567Bu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  1u,  1u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF2, 0x5E, 0x0D, 0xC9, 0x98, 0x0C, 0x07 } }, /* gt_dt_03AF567B XCL */
    { 0x03C5E7CFu,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0A943774u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x9D, 0x4F, 0xCE, 0x06 } }, /* ns_dt_03C5E7CF */
    { 0x03C9DE35u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x0F, 0x11, 0xF2, 0x06 } }, /* gt_dt_03C9DE35 */
    { 0x03D0551Du, 12u, 0u, 4u, RVI_SC_DG_DIV_REG ,  0u,  0u,  1u, 0x00000000u, RVI_SC_TAIL_RIP , 4u, 0x06159E20u, { 0xC5, 0xFA, 0x5E, 0xC1, 0xC5, 0xFA, 0x10, 0x0D, 0xF7, 0x48, 0x45, 0x02 } }, /* mul_03D0551D */
    { 0x03D08360u,  5u, 0u, 5u, RVI_SC_DG_RCPPS   ,  1u,  8u,  8u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x78, 0x53, 0xC8 } }, /* rcp_03D08360 */
    { 0x042E0FC6u, 10u, 0u, 4u, RVI_SC_DG_RCPPS   ,  1u,  6u,  6u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xCE, 0xC5, 0xF8, 0x28, 0x44, 0x24, 0x20 } }, /* rcp_042E0FC6 */
    { 0x042E1B2Du,  8u, 0u, 4u, RVI_SC_DG_RCPPS   ,  3u,  4u,  4u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xDC, 0xC5, 0xF0, 0x59, 0xCA } }, /* ip_rcp_042E1B2D */
    { 0x046CC482u,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  2u,  1u,  1u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD1, 0xC4, 0xC2, 0x69, 0xAA, 0xCB } }, /* rcp_046CC482 */
    { 0x046CC720u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x24, 0x28, 0x4F, 0x06 } }, /* gt_dt_046CC720 */
    { 0x046CC86Cu, 13u, 0u, 4u, RVI_SC_DG_DIV_REG ,  2u,  2u,  3u, 0x00000000u, RVI_SC_TAIL_RIP , 5u, 0x05FC6F08u, { 0xC5, 0xEA, 0x5E, 0xD3, 0xC4, 0xE2, 0x79, 0xB9, 0x15, 0x8F, 0xA6, 0x8F, 0x01 } }, /* reg_046CC86C */
    { 0x046E0F45u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  6u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x35, 0xFF, 0xDF, 0x4D, 0x06 } }, /* gt_dt_046E0F45 */
    { 0x04DD39C1u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x83, 0xB5, 0xDE, 0x05 } }, /* gt_dt_04DD39C1 */
    { 0x04E74042u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x02, 0xAF, 0xD4, 0x05 } }, /* gt_dt_04E74042 */
    { 0x04FC3B75u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xCF, 0xB3, 0xBF, 0x05 } }, /* gt_dt_04FC3B75 */
    { 0x05056EE4u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x60, 0x80, 0xB6, 0x05 } }, /* gt_dt_05056EE4 */
    { 0x050A13A1u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0xA3, 0xDB, 0xB1, 0x05 } }, /* gt_dt_050A13A1 */
    { 0x050C658Fu,  9u, 0u, 4u, RVI_SC_DG_DIV_REG , 10u,  9u,  6u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0x32, 0x5E, 0xD6, 0xC5, 0xE8, 0xC6, 0xD0, 0xD8 } }, /* reg_050C658F */
    { 0x0527F59Au,  5u, 0u, 5u, RVI_SC_DG_DIV_REG ,  0u,  0u,  8u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC4, 0xC1, 0x7A, 0x5E, 0xC0 } }, /* reg_0527F59A */
    { 0x05299AA0u,  9u, 0u, 4u, RVI_SC_DG_DIV_REG ,  0u,  3u,  0u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xE2, 0x5E, 0xC0, 0xC5, 0xFA, 0x10, 0x59, 0x20 } }, /* reg_05299AA0 */
    { 0x05325656u,  9u, 0u, 4u, RVI_SC_DG_RCPPS   ,  2u,  0u,  0u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xF8, 0x53, 0xD0, 0xC4, 0xE2, 0x69, 0xBA, 0xD8 } }, /* ip_rcp_05325656 */
    { 0x055602F6u,  8u, 0u, 8u, RVI_SC_DG_DIV_RIP ,  0u,  0u,  0u, 0x0ABBEF4Cu, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xFA, 0x5E, 0x05, 0x4E, 0xEC, 0x65, 0x05 } }, /* gt_dt_055602F6 */
    { 0x05E8A23Eu,  8u, 0u, 4u, RVI_SC_DG_DIV_REG ,  5u,  2u,  6u, 0x00000000u, RVI_SC_TAIL_RAW , 0u, 0x00000000u, { 0xC5, 0xEA, 0x5E, 0xEE, 0xC5, 0xE8, 0x57, 0xD2 } }  /* reg_05E8A23E XCL */
};

/* ---- Little-endian read/write helpers ---- */
static uint16_t sc_rd_u16(const uint8_t *p) {
    uint16_t v = 0u;
    memcpy(&v, p, sizeof(v));
    return v;
}

static uint32_t sc_rd_u32(const uint8_t *p) {
    uint32_t v = 0u;
    memcpy(&v, p, sizeof(v));
    return v;
}

static int32_t sc_rd_i32(const uint8_t *p) {
    int32_t v = 0;
    memcpy(&v, p, sizeof(v));
    return v;
}

static void sc_wr_u32(uint8_t *p, uint32_t v) {
    memcpy(p, &v, sizeof(v));
}

static void sc_wr_i32(uint8_t *p, int32_t v) {
    memcpy(p, &v, sizeof(v));
}

static void sc_wr_u64(uint8_t *p, uint64_t v) {
    memcpy(p, &v, sizeof(v));
}

static bool sc_range_ok(size_t image_size, size_t off, size_t len) {
    return off <= image_size && len <= (image_size - off);
}

static uint8_t *sc_rip_target(uint8_t *base, size_t image_size, size_t insn_rva, size_t disp_off, size_t insn_len) {
    if (!sc_range_ok(image_size, insn_rva, insn_len)) {
        return NULL;
    }
    if (disp_off + 4u > insn_len) {
        return NULL;
    }
    int32_t disp = sc_rd_i32(base + insn_rva + disp_off);
    size_t next_rva = insn_rva + insn_len;
    intptr_t tgt = (intptr_t)next_rva + (intptr_t)disp;
    if (tgt < 0 || (size_t)tgt >= image_size) {
        return NULL;
    }
    return base + (size_t)tgt;
}

/* ---- Pure unit-testable functions ---- */

bool rvi_sc_rel32_fits(uintptr_t src_next, uintptr_t dst, int32_t *out_rel32) {
    intptr_t diff = 0;
    if (dst >= src_next) {
        uintptr_t d = dst - src_next;
        if (d > (uintptr_t)INT32_MAX) {
            return false;
        }
        diff = (intptr_t)d;
    } else {
        uintptr_t d = src_next - dst;
        if (d > (uintptr_t)INT32_MAX + 1u) {
            return false;
        }
        diff = -(intptr_t)d;
    }
    if (out_rel32) {
        *out_rel32 = (int32_t)diff;
    }
    return true;
}

static bool sc_is_finite_f32(float v) {
    uint32_t bits = 0u;
    memcpy(&bits, &v, sizeof(bits));
    return (bits & 0x7F800000u) != 0x7F800000u;
}

float rvi_sc_clamp_eff_ts(float v) {
    if (!sc_is_finite_f32(v) || v < 0.0f || v > 10.0f) {
        return 1.0f;
    }
    return v;
}

float rvi_sc_sanitize_saved_eff_ts(float cur) {
    if (!sc_is_finite_f32(cur) || cur <= 0.0f || cur > 10.0f) {
        return 1.0f;
    }
    return cur;
}

static rvi_sc_layout         g_sc_layout;

void rvi_sc_apply_frozen_timer(rvi_sc_timer_fields *t, bool freeze_fc) {
    if (!t) {
        return;
    }
    /* Zero auto-thaw timeout: stays frozen until explicit thaw/exit/panic/unload/detach.
     * Slot 0 (GAME_TIMER) must always advance frame_count (+1) so ViceHook @ 0x0F8A1
     * never skips script thread 7 ticks. */
    if (g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER] &&
        t == (rvi_sc_timer_fields *)g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER]) {
        freeze_fc = false;
    }
    t->prev_ms = t->ms;
    if (!freeze_fc) {
        t->frame_count += 1u;
    }
    t->dt = 0.0f;
    t->dt_ms = 0u;
    t->inv_dt = 0.0f;
    /* t->ms and t->frac_ms are intentionally preserved verbatim while frozen. */
}

bool rvi_sc_is_accepted_image_size(uint32_t size_of_image) {
    return size_of_image == RVI_SC_EXPECTED_IMAGE_SIZE ||
           size_of_image == RVI_SC_TEQUILA_IMAGE_SIZE;
}

const char *rvi_sc_classify_launcher(uint32_t pe_size_of_image, size_t mapped_size) {
    if (pe_size_of_image == RVI_SC_TEQUILA_IMAGE_SIZE &&
        mapped_size >= (size_t)RVI_SC_TEQUILA_IMAGE_SIZE) {
        return "tequila_0b073000";
    }
    if (pe_size_of_image == RVI_SC_EXPECTED_IMAGE_SIZE) {
        if (mapped_size > (size_t)RVI_SC_EXPECTED_IMAGE_SIZE) {
            return "tequila_compat";
        }
        if (mapped_size == (size_t)RVI_SC_EXPECTED_IMAGE_SIZE) {
            return "vodka_0b06d000";
        }
    }
    return "unknown";
}

uint8_t rvi_sc_match_audio_drain_fn(const uint8_t *bytes, size_t len) {
    if (!bytes || len < sizeof(SIG_AUDIO_DRAIN_FN)) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_SKIPPED;
    }
    if (memcmp(bytes, SIG_AUDIO_DRAIN_FN, sizeof(SIG_AUDIO_DRAIN_FN)) == 0) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL;
    }
    /* Standard x64 entry jump detours (e.g. Tequila LARP_AUDIO_RING_8=1 replacing 0x043A6B40). */
    if (bytes[0] == 0xE9u || bytes[0] == 0xEBu) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC;
    }
    if (bytes[0] == 0xFFu && bytes[1] == 0x25u) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC;
    }
    if (bytes[0] == 0x48u && bytes[1] == 0xB8u &&
        ((bytes[10] == 0xFFu && bytes[11] == 0xE0u) ||
         (bytes[10] == 0x50u && bytes[11] == 0xC3u))) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC;
    }
    if (bytes[0] == 0x49u &&
        ((bytes[1] == 0xBBu && bytes[10] == 0x41u && bytes[11] == 0xFFu && bytes[12] == 0xE3u) ||
         (bytes[1] == 0xBAu && bytes[10] == 0x41u && bytes[11] == 0xFFu && bytes[12] == 0xE2u))) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC;
    }
    if (bytes[0] == 0x50u && bytes[1] == 0x48u && bytes[2] == 0xB8u &&
        bytes[11] == 0x48u && bytes[12] == 0x87u && bytes[13] == 0x04u &&
        bytes[14] == 0x24u && bytes[15] == 0xC3u) {
        return (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC;
    }
    return (uint8_t)RVI_SC_AUDIO_DRAIN_SKIPPED;
}

bool rvi_sc_verify_pe(const uint8_t *base, size_t image_size, const char **out_err) {
    if (out_err) *out_err = NULL;
    if (!base || image_size < 0x1000u) {
        if (out_err) *out_err = "pe_truncated";
        return false;
    }
    if (base[0] != 'M' || base[1] != 'Z') {
        if (out_err) *out_err = "pe_bad_mz";
        return false;
    }
    uint32_t e_lfanew = sc_rd_u32(base + 0x3Cu);
    /* Signature (4) + COFF header (20) + PE32+ optional header minimum through SizeOfImage (60). */
    if (!sc_range_ok(image_size, (size_t)e_lfanew, 4u + 20u + 60u)) {
        if (out_err) *out_err = "pe_truncated";
        return false;
    }
    const uint8_t *nt = base + e_lfanew;
    if (nt[0] != 'P' || nt[1] != 'E' || nt[2] != 0 || nt[3] != 0) {
        if (out_err) *out_err = "pe_bad_sig";
        return false;
    }
    const uint8_t *coff = nt + 4u;
    uint16_t machine = sc_rd_u16(coff + 0u);
    uint32_t timestamp = sc_rd_u32(coff + 4u);
    uint16_t opt_size = sc_rd_u16(coff + 16u);
    if (machine != 0x8664u) {
        if (out_err) *out_err = "pe_bad_machine";
        return false;
    }
    if (opt_size < 60u || !sc_range_ok(image_size, (size_t)e_lfanew + 24u, (size_t)opt_size)) {
        if (out_err) *out_err = "pe_truncated";
        return false;
    }
    const uint8_t *opt = coff + 20u;
    uint16_t magic = sc_rd_u16(opt + 0u);
    if (magic != 0x020Bu) {
        if (out_err) *out_err = "pe_not_pe32plus";
        return false;
    }
    uint32_t size_of_image = sc_rd_u32(opt + 56u);
    if (timestamp != RVI_SC_EXPECTED_TIMESTAMP) {
        if (out_err) *out_err = "pe_timestamp_mismatch";
        return false;
    }
    if (!rvi_sc_is_accepted_image_size(size_of_image) ||
        image_size < (size_t)size_of_image) {
        if (out_err) *out_err = "pe_size_mismatch";
        return false;
    }
    return true;
}

/* ---- Diagnostic hex-dump & module metadata buffers (zero heap allocs) ---- */
static char               g_sc_last_err_hex[RVI_SC_ERR_HEX_CAP];
static uint32_t           g_sc_last_err_rva = 0u;
static char               g_sc_tid_skip_reason[RVI_SC_TID_HOOK_COUNT][36];
static char               g_sc_tid_dump_hex[RVI_SC_TID_HOOK_COUNT][RVI_SC_DUMP_HEX_CAP];
static char               g_sc_gt_tid_target_dump_hex[RVI_SC_DUMP_HEX_CAP];
static rvi_sc_module_diag g_sc_mod_diag = { 0u, 0u, 0u, 0u, "none", "unknown", "skipped", "" };

static void sc_clear_diags(void) {
    g_sc_last_err_hex[0] = '\0';
    g_sc_last_err_rva = 0u;
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        g_sc_tid_skip_reason[i][0] = '\0';
        g_sc_tid_dump_hex[i][0] = '\0';
    }
    g_sc_gt_tid_target_dump_hex[0] = '\0';
}

static void sc_format_hex_bytes(const uint8_t *src, size_t len, char *dst, size_t dst_cap) {
    static const char HEX[] = "0123456789abcdef";
    if (!dst || dst_cap == 0u) {
        return;
    }
    size_t max_bytes = (dst_cap - 1u) / 2u;
    if (len > max_bytes) {
        len = max_bytes;
    }
    size_t p = 0u;
    for (size_t i = 0u; i < len; ++i) {
        uint8_t b = src[i];
        dst[p++] = HEX[(b >> 4u) & 0x0Fu];
        dst[p++] = HEX[b & 0x0Fu];
    }
    dst[p] = '\0';
}

static size_t sc_safe_dump_len(size_t image_size, size_t rva, size_t sig_len, size_t want_len) {
    if (rva >= image_size) {
        return 0u;
    }
    size_t rem_img = image_size - rva;
    size_t n = (want_len < rem_img) ? want_len : rem_img;
    /* Keep dump within the committed 4 KiB page (or sig_len if longer) on sparse test images. */
    size_t rem_page = 0x1000u - (rva & 0xFFFu);
    size_t safe_cap = (sig_len > rem_page) ? sig_len : rem_page;
    if (n > safe_cap) {
        n = safe_cap;
    }
    return n;
}

static void sc_record_sig_err(
    const uint8_t *base,
    size_t         image_size,
    uint32_t       rva,
    size_t         sig_len,
    const char    *err,
    const char   **out_err
) {
    g_sc_last_err_rva = rva;
    g_sc_last_err_hex[0] = '\0';
    if (base && sc_range_ok(image_size, (size_t)rva, sig_len)) {
        size_t dn = sc_safe_dump_len(image_size, (size_t)rva, sig_len, 16u);
        sc_format_hex_bytes(base + rva, dn, g_sc_last_err_hex, sizeof(g_sc_last_err_hex));
    }
    if (out_err) *out_err = err;
}

static void sc_record_tid_skip(
    uint32_t       idx,
    const uint8_t *base,
    size_t         image_size,
    uint32_t       rva,
    size_t         sig_len,
    size_t         want_dump,
    const char    *reason,
    const uint8_t *tgt_bytes,
    size_t         tgt_len
) {
    if (idx >= RVI_SC_TID_HOOK_COUNT) {
        return;
    }
    size_t rlen = reason ? strlen(reason) : 0u;
    if (rlen >= sizeof(g_sc_tid_skip_reason[idx])) {
        rlen = sizeof(g_sc_tid_skip_reason[idx]) - 1u;
    }
    if (rlen > 0u) {
        memcpy(g_sc_tid_skip_reason[idx], reason, rlen);
    }
    g_sc_tid_skip_reason[idx][rlen] = '\0';
    g_sc_tid_dump_hex[idx][0] = '\0';
    if (base && sc_range_ok(image_size, (size_t)rva, sig_len)) {
        size_t dn = sc_safe_dump_len(image_size, (size_t)rva, sig_len, want_dump);
        sc_format_hex_bytes(base + rva, dn, g_sc_tid_dump_hex[idx], sizeof(g_sc_tid_dump_hex[idx]));
    }
    if (idx == RVI_SC_TH_GT) {
        g_sc_gt_tid_target_dump_hex[0] = '\0';
        if (tgt_bytes && tgt_len > 0u) {
            size_t tn = (tgt_len > RVI_SC_TARGET_MAX_LEN) ? RVI_SC_TARGET_MAX_LEN : tgt_len;
            sc_format_hex_bytes(tgt_bytes, tn, g_sc_gt_tid_target_dump_hex, sizeof(g_sc_gt_tid_target_dump_hex));
        }
    }
}

static bool sc_live_target_probe(
    uintptr_t target_va,
    uint8_t  *out_bytes,
    size_t    max_len,
    size_t   *out_len,
    void     *ctx
) {
    (void)ctx;
    if (out_len) *out_len = 0u;
    if (target_va < 0x10000u || !out_bytes || max_len == 0u || !out_len) {
        return false;
    }
    MEMORY_BASIC_INFORMATION mbi;
    memset(&mbi, 0, sizeof(mbi));
    if (VirtualQuery((LPCVOID)target_va, &mbi, sizeof(mbi)) != sizeof(mbi)) {
        return false;
    }
    if (mbi.State != MEM_COMMIT) {
        return false;
    }
    if ((mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS)) != 0u) {
        return false;
    }
    const DWORD exec_mask = PAGE_EXECUTE | PAGE_EXECUTE_READ |
                            PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY;
    if ((mbi.Protect & exec_mask) == 0u) {
        return false;
    }
    uintptr_t reg_base = (uintptr_t)mbi.BaseAddress;
    if (target_va < reg_base) {
        return false;
    }
    size_t off = (size_t)(target_va - reg_base);
    if (off >= mbi.RegionSize) {
        return false;
    }
    size_t avail = mbi.RegionSize - off;
    size_t n = (avail < max_len) ? avail : max_len;
    memcpy(out_bytes, (const void *)target_va, n);
    *out_len = n;
    return true;
}

bool rvi_sc_compute_call_rel32_target(uintptr_t site_va, int32_t rel32, uintptr_t *out_target) {
    if (out_target) *out_target = 0u;
    if (site_va > UINTPTR_MAX - 5u) {
        return false;
    }
    uintptr_t next_ip = site_va + 5u;
    uintptr_t tgt = 0u;
    if (rel32 >= 0) {
        uintptr_t d = (uintptr_t)(uint32_t)rel32;
        if (d > UINTPTR_MAX - next_ip) {
            return false;
        }
        tgt = next_ip + d;
    } else {
        uintptr_t d = (uintptr_t)(-(int64_t)rel32);
        if (d > next_ip) {
            return false;
        }
        tgt = next_ip - d;
    }
    if (tgt < 0x10000u) {
        return false;
    }
    if (out_target) *out_target = tgt;
    return true;
}

bool rvi_sc_verify_call_hook_target(const uint8_t *tgt_bytes, size_t tgt_len, uint32_t *out_tls_slot) {
    if (out_tls_slot) *out_tls_slot = 0u;
    if (!tgt_bytes || tgt_len < 10u) {
        return false;
    }
    /* Strict pre-execution leaf allowlist (max 32 B scanned; zero push/pop/call/jmp/syscall/int;
     * never touches rcx or rsp, because 0x04F61F00 holds out_tid pointer in rcx;
     * caller 0x04F61F09 still executes `48 8B 00` = `mov rax, [rax]`, so tgt MUST return
     * `&TlsArray[slot]` and NEVER dereference `[rax]`, and NEVER return TEB.TlsSlots[slot]):
     *   Pattern 1 (10 B): mov rax, gs:[0x58]; ret
     *   Pattern 2 (off == 0x58 only):
     *     2a (14 B): mov rax, gs:[0x58]; lea rax, [rax+disp8]; ret   (0x00..0x78, 8-B aligned; signed disp8!)
     *     2b (17 B): mov rax, gs:[0x58]; lea rax, [rax+disp32]; ret  (0x00..0x1F8, 8-B aligned) */
    static const uint8_t TEB_MOV_PREFIX[5] = { 0x65u, 0x48u, 0x8Bu, 0x04u, 0x25u };
    if (memcmp(tgt_bytes, TEB_MOV_PREFIX, sizeof(TEB_MOV_PREFIX)) != 0) {
        return false;
    }
    uint32_t off = sc_rd_u32(tgt_bytes + 5u);
    if (off != 0x58u) {
        return false;
    }
    if (tgt_bytes[9] == 0xC3u) {
        return true;
    }
    if (tgt_len < 14u) {
        return false;
    }
    if (tgt_bytes[9] != 0x48u || tgt_bytes[10] != 0x8Du) {
        return false;
    }
    if (tgt_bytes[11] == 0x40u && tgt_bytes[13] == 0xC3u) {
        uint8_t disp8 = tgt_bytes[12];
        if (disp8 <= 0x78u && (disp8 & 7u) == 0u) {
            if (out_tls_slot) *out_tls_slot = (uint32_t)(disp8 >> 3u);
            return true;
        }
        return false;
    }
    if (tgt_bytes[11] == 0x80u && tgt_len >= 17u && tgt_bytes[16] == 0xC3u) {
        uint32_t disp32 = sc_rd_u32(tgt_bytes + 12u);
        if (disp32 <= 0x1F8u && (disp32 & 7u) == 0u) {
            if (out_tls_slot) *out_tls_slot = disp32 >> 3u;
            return true;
        }
        return false;
    }
    return false;
}

uint8_t rvi_sc_match_get_thread_id(const uint8_t *bytes, size_t len, uint32_t *out_tls_slot) {
    if (out_tls_slot) *out_tls_slot = 0u;
    if (!bytes || len < sizeof(SIG_GET_THREAD_ID)) {
        return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
    }
    /* 1. Exact 42-byte disk form (mov rax, gs:[0x58]; mov rax, [rax]; 30 B tail). */
    if (memcmp(bytes, SIG_GET_THREAD_ID, sizeof(SIG_GET_THREAD_ID)) == 0) {
        return (uint8_t)RVI_SC_GT_MODE_DISK;
    }
    /* 2. Direct TEB TlsSlots rewritten form:
     *    [0..11]:  65 48 8B 04 25 <u32 off> 90 90 90 (mov rax, gs:[off]; 3x NOP)
     *              with off in [0x1480, 0x1678] and (off & 7) == 0 (TlsSlots[0..63])
     *    [12..41]: verbatim 30-byte tail from SIG_GET_THREAD_ID[12..41]. */
    static const uint8_t TEB_MOV_PREFIX[5] = { 0x65u, 0x48u, 0x8Bu, 0x04u, 0x25u };
    if (memcmp(bytes, TEB_MOV_PREFIX, sizeof(TEB_MOV_PREFIX)) == 0 &&
        bytes[9] == 0x90u && bytes[10] == 0x90u && bytes[11] == 0x90u &&
        memcmp(bytes + 12u, SIG_GET_THREAD_ID + 12u, sizeof(SIG_GET_THREAD_ID) - 12u) == 0) {
        uint32_t off = sc_rd_u32(bytes + 5u);
        if (off >= 0x1480u && off <= 0x1678u && (off & 7u) == 0u) {
            if (out_tls_slot) *out_tls_slot = (off - 0x1480u) >> 3u;
            return (uint8_t)RVI_SC_GT_MODE_TEB_TLS;
        }
    }
    return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
}

uint8_t rvi_sc_match_get_thread_id_ex(
    const uint8_t         *bytes,
    size_t                 len,
    uintptr_t              site_va,
    rvi_sc_target_probe_fn probe,
    void                  *probe_ctx,
    uint32_t              *out_tls_slot,
    const char           **out_skip_reason,
    uint8_t               *out_tgt_bytes,
    size_t                 out_tgt_cap,
    size_t                *out_tgt_len
) {
    if (out_tls_slot) *out_tls_slot = 0u;
    if (out_skip_reason) *out_skip_reason = NULL;
    if (out_tgt_len) *out_tgt_len = 0u;

    uint8_t base_mode = rvi_sc_match_get_thread_id(bytes, len, out_tls_slot);
    if (base_mode != (uint8_t)RVI_SC_GT_MODE_SKIPPED) {
        return base_mode;
    }
    if (!bytes || len < sizeof(SIG_GET_THREAD_ID)) {
        if (out_skip_reason) *out_skip_reason = "sig_get_thread_id_oob";
        return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
    }
    /* 3. Live call-hook form: E8 <rel32> 0F 1F 40 00 + verbatim 33 B SIG_GET_THREAD_ID[9..41]. */
    if (bytes[0] == 0xE8u &&
        bytes[5] == 0x0Fu && bytes[6] == 0x1Fu && bytes[7] == 0x40u && bytes[8] == 0x00u &&
        memcmp(bytes + 9u, SIG_GET_THREAD_ID + 9u, sizeof(SIG_GET_THREAD_ID) - 9u) == 0) {
        uintptr_t target = 0u;
        if (!rvi_sc_compute_call_rel32_target(site_va, sc_rd_i32(bytes + 1u), &target)) {
            if (out_skip_reason) *out_skip_reason = "sig_get_thread_id_target_addr";
            return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
        }
        if (!probe) {
            if (out_skip_reason) *out_skip_reason = "sig_get_thread_id_target_prot";
            return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
        }
        uint8_t tgt_buf[RVI_SC_TARGET_MAX_LEN];
        size_t tgt_len = 0u;
        bool probe_ok = probe(target, tgt_buf, sizeof(tgt_buf), &tgt_len, probe_ctx);
        if (tgt_len > sizeof(tgt_buf)) {
            tgt_len = sizeof(tgt_buf);
        }
        if (out_tgt_bytes && out_tgt_cap > 0u && tgt_len > 0u) {
            size_t cn = (tgt_len < out_tgt_cap) ? tgt_len : out_tgt_cap;
            memcpy(out_tgt_bytes, tgt_buf, cn);
            if (out_tgt_len) *out_tgt_len = cn;
        }
        if (!probe_ok) {
            if (out_skip_reason) *out_skip_reason = "sig_get_thread_id_target_prot";
            return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
        }
        uint32_t slot = 0u;
        if (!rvi_sc_verify_call_hook_target(tgt_buf, tgt_len, &slot)) {
            if (out_skip_reason) *out_skip_reason = "sig_get_thread_id_target";
            return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
        }
        if (out_tls_slot) *out_tls_slot = slot;
        return (uint8_t)RVI_SC_GT_MODE_CALL_HOOK;
    }
    if (out_skip_reason) *out_skip_reason = "sig_get_thread_id";
    return (uint8_t)RVI_SC_GT_MODE_SKIPPED;
}

bool rvi_sc_verify_pe_and_sites_ex(
    uint8_t               *base,
    size_t                 image_size,
    rvi_sc_target_probe_fn probe,
    void                  *probe_ctx,
    rvi_sc_layout         *out,
    const char           **out_err
) {
    if (out_err) *out_err = NULL;
    sc_clear_diags();
    if (!out) {
        if (out_err) *out_err = "bad_arg";
        return false;
    }
    memset(out, 0, sizeof(*out));
    if (!rvi_sc_verify_pe(base, image_size, out_err)) {
        return false;
    }

    if (!sc_range_ok(image_size, RVI_SC_RVA_STEP_TIMER, sizeof(SIG_STEP_PROLOGUE)) ||
        memcmp(base + RVI_SC_RVA_STEP_TIMER, SIG_STEP_PROLOGUE, sizeof(SIG_STEP_PROLOGUE)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_STEP_TIMER, sizeof(SIG_STEP_PROLOGUE), "sig_step_prologue", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_UPDATE, sizeof(SIG_UPDATE_PROLOGUE)) ||
        memcmp(base + RVI_SC_RVA_UPDATE, SIG_UPDATE_PROLOGUE, sizeof(SIG_UPDATE_PROLOGUE)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_UPDATE, sizeof(SIG_UPDATE_PROLOGUE), "sig_update_prologue", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_PAUSE_GATE, sizeof(SIG_PAUSE_GATE)) ||
        memcmp(base + RVI_SC_RVA_PAUSE_GATE, SIG_PAUSE_GATE, sizeof(SIG_PAUSE_GATE)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_PAUSE_GATE, sizeof(SIG_PAUSE_GATE), "sig_pause_gate", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_E1_READ, sizeof(SIG_E1_READ)) ||
        memcmp(base + RVI_SC_RVA_E1_READ, SIG_E1_READ, sizeof(SIG_E1_READ)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_E1_READ, sizeof(SIG_E1_READ), "sig_e1_read", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_IS_PAUSED_FN, sizeof(SIG_IS_PAUSED_FN)) ||
        memcmp(base + RVI_SC_RVA_IS_PAUSED_FN, SIG_IS_PAUSED_FN, sizeof(SIG_IS_PAUSED_FN)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_IS_PAUSED_FN, sizeof(SIG_IS_PAUSED_FN), "sig_is_paused_fn", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_SYS_TIMER_LEA, sizeof(SIG_SYS_TIMER_LEA)) ||
        memcmp(base + RVI_SC_RVA_SYS_TIMER_LEA, SIG_SYS_TIMER_LEA, sizeof(SIG_SYS_TIMER_LEA)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_SYS_TIMER_LEA, sizeof(SIG_SYS_TIMER_LEA), "sig_sys_timer_lea", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_CAM_TIMER_LEA, sizeof(SIG_CAM_TIMER_LEA)) ||
        memcmp(base + RVI_SC_RVA_CAM_TIMER_LEA, SIG_CAM_TIMER_LEA, sizeof(SIG_CAM_TIMER_LEA)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_CAM_TIMER_LEA, sizeof(SIG_CAM_TIMER_LEA), "sig_cam_timer_lea", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_CAM_DT_STORE, sizeof(SIG_CAM_DT_STORE)) ||
        memcmp(base + RVI_SC_RVA_CAM_DT_STORE, SIG_CAM_DT_STORE, sizeof(SIG_CAM_DT_STORE)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_CAM_DT_STORE, sizeof(SIG_CAM_DT_STORE), "sig_cam_dt_store", out_err);
        return false;
    }
    if (!sc_range_ok(image_size, RVI_SC_RVA_DIV_SITE, sizeof(SIG_DIV_SITE)) ||
        memcmp(base + RVI_SC_RVA_DIV_SITE, SIG_DIV_SITE, sizeof(SIG_DIV_SITE)) != 0) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_DIV_SITE, sizeof(SIG_DIV_SITE), "sig_div_site", out_err);
        return false;
    }

    uint8_t *step_fn = base + RVI_SC_RVA_STEP_TIMER;
    uint8_t *e0_ptr = sc_rip_target(base, image_size, RVI_SC_RVA_PAUSE_GATE, 3u, 7u);
    uint8_t *e1_ptr = sc_rip_target(base, image_size, RVI_SC_RVA_E1_READ, 2u, 6u);
    uint8_t *sys_pause_ptr = sc_rip_target(base, image_size, RVI_SC_RVA_IS_PAUSED_FN, 2u, 7u);
    uint8_t *sys_timer_ptr = sc_rip_target(base, image_size, RVI_SC_RVA_SYS_TIMER_LEA, 3u, 7u);
    uint8_t *cam_timer_ptr = sc_rip_target(base, image_size, RVI_SC_RVA_CAM_TIMER_LEA, 3u, 7u);
    uint8_t *cam_dt_ptr = sc_rip_target(base, image_size, RVI_SC_RVA_CAM_DT_STORE, 4u, 8u);

    if (e0_ptr != base + RVI_SC_RVA_E0 ||
        e1_ptr != base + RVI_SC_RVA_E1 ||
        sys_pause_ptr != base + RVI_SC_RVA_SYS_PAUSE ||
        sys_timer_ptr != base + RVI_SC_RVA_TIMER_SYS ||
        cam_timer_ptr != base + RVI_SC_RVA_TIMER_CAM ||
        cam_dt_ptr != base + RVI_SC_RVA_CAM_DT ||
        cam_dt_ptr != cam_timer_ptr + 0x0Cu) {
        if (out_err) *out_err = "target_globals_mismatch";
        return false;
    }

    for (size_t i = 0u; i < RVI_SC_TIMER_COUNT; ++i) {
        const rvi_sc_call_spec *sp = &SC_CALL_SPECS[i];
        if (!sc_range_ok(image_size, sp->lea_rva, sizeof(sp->lea_bytes)) ||
            memcmp(base + sp->lea_rva, sp->lea_bytes, sizeof(sp->lea_bytes)) != 0) {
            sc_record_sig_err(base, image_size, sp->lea_rva, sizeof(sp->lea_bytes), sp->err_lea, out_err);
            return false;
        }
        if (!sc_range_ok(image_size, sp->call_rva, sizeof(sp->call_bytes)) ||
            memcmp(base + sp->call_rva, sp->call_bytes, sizeof(sp->call_bytes)) != 0) {
            sc_record_sig_err(base, image_size, sp->call_rva, sizeof(sp->call_bytes), sp->err_call, out_err);
            return false;
        }
        uint8_t *timer_ptr = sc_rip_target(base, image_size, sp->lea_rva, 3u, 7u);
        uint8_t *callee = sc_rip_target(base, image_size, sp->call_rva, 1u, 5u);
        if (timer_ptr != base + sp->timer_rva || callee != step_fn) {
            if (out_err) *out_err = sp->err_target;
            return false;
        }
        out->timers[i] = timer_ptr;
        out->call_sites[i] = base + sp->call_rva;
    }

    uint8_t *eff_ts_ptr = NULL;
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT; ++i) {
        const rvi_sc_eff_spec *es = &SC_EFF_SPECS[i];
        if (!sc_range_ok(image_size, es->rva, (size_t)es->len) ||
            memcmp(base + es->rva, es->bytes, (size_t)es->len) != 0) {
            sc_record_sig_err(base, image_size, es->rva, (size_t)es->len, es->err_sig, out_err);
            return false;
        }
        uint8_t *tgt = sc_rip_target(base, image_size, es->rva, (size_t)es->disp_off, (size_t)es->len);
        if (tgt != base + RVI_SC_RVA_EFF_TS || (eff_ts_ptr != NULL && tgt != eff_ts_ptr)) {
            if (out_err) *out_err = es->err_target;
            return false;
        }
        eff_ts_ptr = tgt;
        out->eff_ts_sites[i] = base + es->rva;
        out->eff_ts_len[i] = es->len;
    }

    uint8_t *ns_dt_ptr = out->timers[RVI_SC_SLOT_NS_TIMER] + 0x0Cu;
    if (ns_dt_ptr != base + RVI_SC_RVA_NS_DT) {
        if (out_err) *out_err = "target_globals_mismatch";
        return false;
    }
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT; ++i) {
        const rvi_sc_cam_blend_spec *cs = &SC_CAM_BLEND_SPECS[i];
        if (!sc_range_ok(image_size, cs->rva, 8u) ||
            memcmp(base + cs->rva, cs->bytes, 8u) != 0) {
            sc_record_sig_err(base, image_size, cs->rva, 8u, cs->err_sig, out_err);
            return false;
        }
        uint8_t *tgt = sc_rip_target(base, image_size, cs->rva, 4u, 8u);
        if (tgt != ns_dt_ptr) {
            if (out_err) *out_err = cs->err_target;
            return false;
        }
        out->cam_blend_sites[i] = base + cs->rva;
    }

    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT; ++i) {
        const rvi_sc_div_guard_spec *gs = &SC_DIV_GUARD_SPECS[i];
        if (gs->len < 5u || gs->len > RVI_SC_DIV_GUARD_MAX_LEN ||
            (size_t)gs->pre_len + (size_t)gs->div_len > (size_t)gs->len ||
            gs->dst >= 16u || gs->src1 >= 16u || gs->src2 >= 16u) {
            if (out_err) *out_err = "sig_div_guard_spec";
            return false;
        }
        if (!sc_range_ok(image_size, gs->rva, (size_t)gs->len) ||
            memcmp(base + gs->rva, gs->bytes, (size_t)gs->len) != 0) {
            sc_record_sig_err(base, image_size, gs->rva, (size_t)gs->len, "sig_div_guard", out_err);
            return false;
        }
        if (gs->kind == RVI_SC_DG_DIV_RIP) {
            uint8_t *mem_tgt = sc_rip_target(base, image_size, gs->rva + gs->pre_len, 4u, (size_t)gs->div_len);
            if (mem_tgt != base + gs->mem_rva ||
                (gs->mem_rva != 0x0ABBEF4Cu && gs->mem_rva != RVI_SC_RVA_NS_DT)) {
                if (out_err) *out_err = "target_div_guard";
                return false;
            }
        } else if (gs->kind == RVI_SC_DG_DIV_RBP) {
            if (gs->div_len != 8u || gs->bytes[gs->pre_len + 3u] != 0x85u ||
                sc_rd_u32(gs->bytes + gs->pre_len + 4u) != gs->mem_rva) {
                if (out_err) *out_err = "target_div_guard";
                return false;
            }
        }
        if (gs->tail_kind == RVI_SC_TAIL_CALL) {
            size_t tail_off = (size_t)gs->pre_len + (size_t)gs->div_len;
            size_t tail_len = (size_t)gs->len - tail_off;
            if (tail_len != 5u || gs->bytes[tail_off] != 0xE8u ||
                sc_rip_target(base, image_size, gs->rva + tail_off, 1u, 5u) != base + gs->tail_tgt_rva) {
                if (out_err) *out_err = "target_div_guard_tail";
                return false;
            }
        } else if (gs->tail_kind == RVI_SC_TAIL_RIP) {
            size_t tail_off = (size_t)gs->pre_len + (size_t)gs->div_len;
            size_t tail_len = (size_t)gs->len - tail_off;
            if ((size_t)gs->tail_disp_off + 4u != tail_len ||
                sc_rip_target(base, image_size, gs->rva + tail_off, (size_t)gs->tail_disp_off, tail_len) != base + gs->tail_tgt_rva) {
                if (out_err) *out_err = "target_div_guard_tail";
                return false;
            }
        }
        out->div_guard_sites[i] = base + gs->rva;
        out->div_guard_len[i] = gs->len;
    }

    out->base = base;
    out->image_size = image_size;
    out->step_timer_fn = step_fn;
    out->div_site = base + RVI_SC_RVA_DIV_SITE;
    out->eff_ts_ptr = eff_ts_ptr;
    out->e0_ptr = e0_ptr;
    out->e1_ptr = e1_ptr;
    out->sys_pause_ptr = sys_pause_ptr;
    out->ns_dt_ptr = ns_dt_ptr;
    out->cam_dt_ptr = cam_dt_ptr;
    out->sys_dt_ptr = sys_timer_ptr + 0x0Cu;
    out->sys_timer_ms_ptr = sys_timer_ptr;

    /* Extract .text bounds dynamically from PE section headers. */
    {
        uint32_t e_lfanew = sc_rd_u32(base + 0x3Cu);
        uint16_t num_secs = sc_rd_u16(base + e_lfanew + 6u);
        uint16_t opt_size = sc_rd_u16(base + e_lfanew + 20u);
        size_t sec_off = (size_t)e_lfanew + 24u + (size_t)opt_size;
        bool found_text = false;
        if (num_secs > 0u && sc_range_ok(image_size, sec_off, (size_t)num_secs * 40u)) {
            for (uint16_t si = 0u; si < num_secs; ++si) {
                const uint8_t *sh = base + sec_off + (size_t)si * 40u;
                if (memcmp(sh, ".text\0\0\0", 8u) == 0) {
                    uint32_t vsz = sc_rd_u32(sh + 8u);
                    uint32_t va  = sc_rd_u32(sh + 12u);
                    if (va >= 0x1000u && vsz > 0u && sc_range_ok(image_size, (size_t)va, (size_t)vsz)) {
                        out->text_start = (uintptr_t)(base + va);
                        out->text_end   = (uintptr_t)(base + va + vsz);
                        found_text = true;
                    }
                    break;
                }
            }
        }
        if (!found_text) {
            if (out_err) *out_err = "pe_no_text_sec";
            return false;
        }
    }

    for (size_t i = 0u; i < RVI_SC_AUDIO_GATE_COUNT; ++i) {
        const rvi_sc_audio_gate_spec *as = &SC_AUDIO_SPECS[i];
        if (!sc_range_ok(image_size, as->rva, as->sig_len) ||
            memcmp(base + as->rva, as->sig, as->sig_len) != 0) {
            sc_record_sig_err(base, image_size, as->rva, as->sig_len, as->err_sig, out_err);
            return false;
        }
        out->audio_gate_sites[i] = base + as->rva;
    }

    if (!sc_range_ok(image_size, RVI_SC_RVA_AUDIO_DRAIN_FN, sizeof(SIG_AUDIO_DRAIN_FN))) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_AUDIO_DRAIN_FN, sizeof(SIG_AUDIO_DRAIN_FN), "sig_audio_drain_fn", out_err);
        return false;
    }
    uint8_t drain_mode = rvi_sc_match_audio_drain_fn(
        base + RVI_SC_RVA_AUDIO_DRAIN_FN, sizeof(SIG_AUDIO_DRAIN_FN));
    if (drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_SKIPPED) {
        sc_record_sig_err(base, image_size, RVI_SC_RVA_AUDIO_DRAIN_FN, sizeof(SIG_AUDIO_DRAIN_FN), "sig_audio_drain_fn", out_err);
        return false;
    }
    out->audio_drain_mode = drain_mode;

    if (drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL) {
        for (size_t i = 0u; i < RVI_SC_AUDIO_DRAIN_COUNT; ++i) {
            const rvi_sc_audio_drain_spec *ds = &SC_AUDIO_DRAIN_SPECS[i];
            if (!sc_range_ok(image_size, ds->rva, ds->sig_len) ||
                memcmp(base + ds->rva, ds->sig, ds->sig_len) != 0) {
                sc_record_sig_err(base, image_size, ds->rva, ds->sig_len, ds->err_sig, out_err);
                return false;
            }
            int32_t jc_disp = (int32_t)(int8_t)ds->sig[6];
            if (ds->rva + 7u + (uint32_t)jc_disp != ds->skip_rva) {
                sc_record_sig_err(base, image_size, ds->rva, ds->sig_len, "target_audio_drain", out_err);
                return false;
            }
            out->audio_drain_sites[i] = base + ds->rva;
        }
    } else {
        /* External entry hook at 0x043A6B40 (e.g. Tequila LARP_AUDIO_RING_8=1) bypasses
         * 0x043A6BE6/0x043A6C9F and still enforces age >= 3 against [g_audioHW+0x1548].
         * Skip dead inline caves and advance [rsi+0x1548] monotonically inside Site A. */
        out->audio_drain_sites[0] = NULL;
        out->audio_drain_sites[1] = NULL;
    }

    /* Optional sites #105..#111: pinned-tid timer bypasses + shared helper (0x04F61F00).
     * Never abort the 104 core Split-Clock + Audio Freeze + Drain sites if VODKA rewrote or changed these. */
    memset(out->tid_sites, 0, sizeof(out->tid_sites));
    memset(out->tid_patch_len, 0, sizeof(out->tid_patch_len));
    out->get_thread_id_fn = NULL;
    out->gt_tid_mode = (uint8_t)RVI_SC_GT_MODE_SKIPPED;
    out->gt_tid_tls_slot = 0u;

    if (!sc_range_ok(image_size, RVI_SC_RVA_GET_THREAD_ID, sizeof(SIG_GET_THREAD_ID))) {
        sc_record_tid_skip(
            RVI_SC_TH_GT, base, image_size, RVI_SC_RVA_GET_THREAD_ID, sizeof(SIG_GET_THREAD_ID), 42u,
            "sig_get_thread_id_oob", NULL, 0u);
    } else {
        uint32_t tls_slot = 0u;
        const char *skip_reason = NULL;
        uint8_t tgt_bytes[RVI_SC_TARGET_MAX_LEN];
        size_t tgt_len = 0u;
        uint8_t mode = rvi_sc_match_get_thread_id_ex(
            base + RVI_SC_RVA_GET_THREAD_ID,
            sizeof(SIG_GET_THREAD_ID),
            (uintptr_t)(base + RVI_SC_RVA_GET_THREAD_ID),
            probe,
            probe_ctx,
            &tls_slot,
            &skip_reason,
            tgt_bytes,
            sizeof(tgt_bytes),
            &tgt_len);
        if (mode == (uint8_t)RVI_SC_GT_MODE_SKIPPED) {
            sc_record_tid_skip(
                RVI_SC_TH_GT, base, image_size, RVI_SC_RVA_GET_THREAD_ID, sizeof(SIG_GET_THREAD_ID), 42u,
                skip_reason ? skip_reason : "sig_get_thread_id", tgt_bytes, tgt_len);
        } else {
            uint32_t matched_count = 0u;
            for (uint32_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
                const rvi_sc_tid_hook_spec *ts = &SC_TID_SPECS[i];
                if (sc_range_ok(image_size, ts->rva, (size_t)ts->sig_len) &&
                    memcmp(base + ts->rva, ts->sig, (size_t)ts->sig_len) == 0) {
                    out->tid_sites[i] = base + ts->rva;
                    out->tid_patch_len[i] = ts->patch_len;
                    matched_count++;
                } else {
                    sc_record_tid_skip(i, base, image_size, ts->rva, (size_t)ts->sig_len, 16u, ts->err_sig, NULL, 0u);
                }
            }
            if (matched_count > 0u) {
                out->get_thread_id_fn = base + RVI_SC_RVA_GET_THREAD_ID;
                out->gt_tid_mode = mode;
                out->gt_tid_tls_slot = tls_slot;
            }
        }
    }
    return true;
}

bool rvi_sc_verify_pe_and_sites(
    uint8_t       *base,
    size_t         image_size,
    rvi_sc_layout *out,
    const char   **out_err
) {
    return rvi_sc_verify_pe_and_sites_ex(base, image_size, sc_live_target_probe, NULL, out, out_err);
}

static bool sc_emit_bytes(uint8_t *buf, size_t cap, size_t *pos, const uint8_t *src, size_t n) {
    if (*pos > cap || n > cap - *pos) return false;
    if (n > 0u) {
        memcpy(buf + *pos, src, n);
        *pos += n;
    }
    return true;
}

static bool sc_emit_b(uint8_t *buf, size_t cap, size_t *pos, uint8_t b) {
    if (*pos >= cap) return false;
    buf[(*pos)++] = b;
    return true;
}

static bool sc_emit_u32(uint8_t *buf, size_t cap, size_t *pos, uint32_t v) {
    if (*pos > cap || 4u > cap - *pos) return false;
    sc_wr_u32(buf + *pos, v);
    *pos += 4u;
    return true;
}

static bool sc_emit_i32(uint8_t *buf, size_t cap, size_t *pos, int32_t v) {
    if (*pos > cap || 4u > cap - *pos) return false;
    sc_wr_i32(buf + *pos, v);
    *pos += 4u;
    return true;
}

static bool sc_emit_u64(uint8_t *buf, size_t cap, size_t *pos, uint64_t v) {
    if (*pos > cap || 8u > cap - *pos) return false;
    sc_wr_u64(buf + *pos, v);
    *pos += 8u;
    return true;
}

/* vmovd eax, xmmN (N=0..15): preserves all flags & upper lanes. */
static bool sc_emit_vmovd_eax_xmm(uint8_t *buf, size_t cap, size_t *pos, uint8_t xmm) {
    if (xmm < 8u) {
        const uint8_t ins[4] = { 0xC5u, 0xF9u, 0x7Eu, (uint8_t)(0xC0u | (xmm << 3)) };
        return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
    } else {
        const uint8_t ins[5] = { 0xC4u, 0x61u, 0x79u, 0x7Eu, (uint8_t)(0xC0u | ((xmm & 7u) << 3)) };
        return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
    }
}

/* vinsertps dst, src1, dword ptr [rsp], 0x00: sets dst[31:0]=[rsp], keeps src1[127:32], zeros [255:128]. */
static bool sc_emit_vinsertps_rsp0(uint8_t *buf, size_t cap, size_t *pos, uint8_t dst, uint8_t src1) {
    uint8_t vex_r = (dst < 8u) ? 0x80u : 0x00u;
    uint8_t b1 = (uint8_t)(vex_r | 0x63u); /* X=1, B=1, mmmmm=00011 */
    uint8_t b2 = (uint8_t)((((~src1) & 0x0Fu) << 3) | 0x01u); /* W=0, vvvv=~src1, L=0, pp=01 */
    uint8_t modrm = (uint8_t)(((dst & 7u) << 3) | 0x04u); /* mod=00, rm=100 (SIB) */
    const uint8_t ins[7] = { 0xC4u, b1, b2, 0x21u, modrm, 0x24u, 0x00u };
    return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
}

/* vxorps dst, dst, dst (128-bit): zeros [127:0] and [255:128]. */
static bool sc_emit_vxorps_self(uint8_t *buf, size_t cap, size_t *pos, uint8_t dst) {
    uint8_t vvvv = (uint8_t)((((~dst) & 0x0Fu) << 3));
    uint8_t d3 = (uint8_t)(dst & 7u);
    uint8_t modrm = (uint8_t)(0xC0u | (d3 << 3) | d3);
    if (dst < 8u) {
        const uint8_t ins[4] = { 0xC5u, vvvv, 0x57u, modrm };
        return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
    } else {
        const uint8_t ins[5] = { 0xC4u, 0x41u, vvvv, 0x57u, modrm };
        return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
    }
}

/* vdivss dst, src1, dword ptr [rax] */
static bool sc_emit_vdivss_rax(uint8_t *buf, size_t cap, size_t *pos, uint8_t dst, uint8_t src1) {
    uint8_t vex_r = (dst < 8u) ? 0x80u : 0x00u;
    uint8_t b1 = (uint8_t)(vex_r | ((((~src1) & 0x0Fu) << 3)) | 0x02u);
    uint8_t modrm = (uint8_t)((dst & 7u) << 3);
    const uint8_t ins[4] = { 0xC5u, b1, 0x5Eu, modrm };
    return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
}

/* vdivss dst, src1, dword ptr [rsp] (TOCTOU-free frozen non-zero path) */
static bool sc_emit_vdivss_rsp(uint8_t *buf, size_t cap, size_t *pos, uint8_t dst, uint8_t src1) {
    uint8_t vex_r = (dst < 8u) ? 0x80u : 0x00u;
    uint8_t b1 = (uint8_t)(vex_r | ((((~src1) & 0x0Fu) << 3)) | 0x02u);
    uint8_t modrm = (uint8_t)(((dst & 7u) << 3) | 0x04u);
    const uint8_t ins[5] = { 0xC5u, b1, 0x5Eu, modrm, 0x24u };
    return sc_emit_bytes(buf, cap, pos, ins, sizeof(ins));
}

static bool sc_patch_rel8(uint8_t *buf, size_t jcc_disp_pos, size_t target_pos) {
    intptr_t diff = (intptr_t)target_pos - (intptr_t)(jcc_disp_pos + 1u);
    if (diff < -128 || diff > 127) {
        return false;
    }
    buf[jcc_disp_pos] = (uint8_t)(int8_t)diff;
    return true;
}

bool rvi_sc_should_spoof_gt(
    int32_t     frozen,
    uint32_t    pinned_tid,
    uint32_t    cur_tid,
    uintptr_t   ret_addr,
    uintptr_t   text_start,
    uintptr_t   text_end,
    const void *ctx
) {
    if (frozen == 0 || pinned_tid == 0u || cur_tid != pinned_tid || ctx == NULL) {
        return false;
    }
    if (text_end <= text_start || ret_addr < text_start || ret_addr >= text_end) {
        return false;
    }
    if (*(const int32_t *)((const uint8_t *)ctx + 0x10) < 0) {
        return false;
    }
    if (*(void *const *)((const uint8_t *)ctx + 0x08) == NULL) {
        return false;
    }
    return true;
}

bool rvi_sc_should_spoof_scr_tmr(
    int32_t   type,
    int32_t   frozen,
    uint32_t  pinned_tid,
    uint32_t  cur_tid,
    uintptr_t ret_addr,
    uintptr_t text_start,
    uintptr_t text_end
) {
    if (type != 1 && type != 2 && type != 4 && type != 5 && type != 6) {
        return false;
    }
    if (frozen == 0 || pinned_tid == 0u || cur_tid != pinned_tid) {
        return false;
    }
    if (text_end <= text_start || ret_addr < text_start || ret_addr >= text_end) {
        return false;
    }
    return true;
}

bool rvi_sc_encode_stubs(
    uint8_t                *cave,
    size_t                  cave_cap,
    uintptr_t               cave_va,
    const rvi_sc_layout    *layout,
    uintptr_t               step_detour_va,
    const uintptr_t        *tid_detour_vas,
    const volatile int32_t *frozen_flag_ptr,
    const volatile int32_t *audio_frozen_flag_ptr,
    rvi_sc_stub_offsets    *out_off,
    rvi_sc_patch_backup    *out_patches,
    const char            **out_err
) {
    if (out_err) *out_err = NULL;
    if (!cave || !layout || !frozen_flag_ptr || !audio_frozen_flag_ptr ||
        !out_off || !out_patches || step_detour_va == 0u) {
        if (out_err) *out_err = "bad_arg";
        return false;
    }
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        if (layout->tid_sites[i] != NULL) {
            if (!tid_detour_vas || tid_detour_vas[i] == 0u ||
                layout->tid_patch_len[i] < 5u ||
                layout->tid_patch_len[i] > RVI_SC_TID_PATCH_MAX_LEN) {
                if (out_err) *out_err = "bad_arg";
                return false;
            }
        }
    }
    memset(out_off, 0, sizeof(*out_off));
    memset(out_patches, 0, sizeof(*out_patches));

    /* Fixed prefix layout (all 16-byte aligned, followed by 74 div_guard + 2 audio + 2 audio_drain + up to 7 tid stubs):
     *   step_stub       : 14 B  (FF 25 00 00 00 00 <u64 detour>)
     *   div_stub        : 38 B  (off 16, catches +0.0f/-0.0f/subnormals via 0x7F800000)
     *   eff_ts_stub     : 16x leaf stubs (VMOVSS 46 B / MOV_IMM32 48 B / MOV_EAX 50 B)
     *   cam_blend_stub  : 4x leaf stubs (50 B each; loads cam_dt if frozen else ns_dt)
     *   div_guard_stub  : 74x zero-clobber leaf stubs (gated on *frozen_flag_ptr != 0)
     *   audio_gate_stub : 2x leaf stubs (32 B each; forces [reg+0x3CDF8] | 1 when audio frozen)
     *   audio_drain_stub: 2x leaf stubs (48 B pad / 41 B body; skips +3 wait when audio frozen)
     *   tid_detour_stub : up to 7x 16 B pad (14 B FF 25 00 00 00 00 <u64 tid_detour_vas[i]>)
     *   tid_orig_stub   : up to 7x 32 B pad (patch_len B prologue + E9 rel32 to tid_sites[i] + patch_len)
     */
    const size_t step_off = 0u;
    const size_t div_off  = 16u;
    const size_t div_len  = 38u;
    size_t cur = 64u;
    size_t eff_off[RVI_SC_EFF_TS_WRITER_COUNT];
    size_t eff_len[RVI_SC_EFF_TS_WRITER_COUNT];
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT; ++i) {
        size_t slen = (SC_EFF_SPECS[i].kind == RVI_SC_EFF_MOV_EAX)   ? 50u :
                      (SC_EFF_SPECS[i].kind == RVI_SC_EFF_MOV_IMM32) ? 48u : 46u;
        eff_off[i] = cur;
        eff_len[i] = slen;
        cur += (slen + 15u) & ~(size_t)15u;
    }
    const size_t cam_blend_len = 50u;
    size_t cam_blend_off[RVI_SC_CAM_BLEND_COUNT];
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT; ++i) {
        cam_blend_off[i] = cur;
        cur += (cam_blend_len + 15u) & ~(size_t)15u;
    }
    if (cave_cap < cur) {
        if (out_err) *out_err = "cave_too_small";
        return false;
    }

    memset(cave, 0xCC, cur);

    /* 1. Shared StepTimer detour trampoline: FF 25 00 00 00 00 <u64 step_detour_va> */
    {
        uint8_t *s = cave + step_off;
        s[0] = 0xFF;
        s[1] = 0x25;
        s[2] = 0x00;
        s[3] = 0x00;
        s[4] = 0x00;
        s[5] = 0x00;
        sc_wr_u64(s + 6u, (uint64_t)step_detour_va);
    }

    uintptr_t step_stub_va = cave_va + step_off;
    for (size_t i = 0u; i < RVI_SC_TIMER_COUNT; ++i) {
        uintptr_t site_va = (uintptr_t)layout->call_sites[i];
        int32_t rel = 0;
        if (!rvi_sc_rel32_fits(site_va + 5u, step_stub_va, &rel)) {
            if (out_err) *out_err = "rel32_call_overflow";
            return false;
        }
        memcpy(out_patches->call_orig[i], SC_CALL_SPECS[i].call_bytes, 5u);
        out_patches->call_patched[i][0] = 0xE8;
        sc_wr_i32(out_patches->call_patched[i] + 1u, rel);
    }

    /* 2. Safe-div leaf stub for 0x2226927..0x2226931 (10 B -> E9 rel32 + 5x NOP).
     *    Zero registers or flags clobbered; catches +0.0f, -0.0f, and all subnormals
     *    (exponent mask 0x7F800000 == 0) so vdivss never produces +/-INF.
     *
     *    00: 9C                   pushfq
     *    01: 50                   push rax
     *    02: C5 F9 7E C0          vmovd eax, xmm0
     *    06: A9 00 00 80 7F       test eax, 0x7F800000
     *    0B: 75 08                jnz .do_div (0x15)
     *    0D: C5 F8 57 C0          vxorps xmm0, xmm0, xmm0
     *    11: 58                   pop rax
     *    12: 9D                   popfq
     *    13: EB 06                jmp .after (0x1B)
     *    15: 58                   pop rax
     *    16: 9D                   popfq
     *    17: C5 CA 5E C0          vdivss xmm0, xmm6, xmm0
     *    1B: C5 F8 28 74 24 30    vmovaps xmm6, [rsp+0x30]
     *    21: E9 <rel32>           jmp (div_site + 10)
     */
    {
        uintptr_t div_site_va = (uintptr_t)layout->div_site;
        uintptr_t div_stub_va = cave_va + div_off;
        int32_t rel_to_stub = 0;
        int32_t rel_back = 0;
        if (!rvi_sc_rel32_fits(div_site_va + 5u, div_stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(div_stub_va + div_len, div_site_va + 10u, &rel_back)) {
            if (out_err) *out_err = "rel32_div_overflow";
            return false;
        }
        uint8_t *d = cave + div_off;
        static const uint8_t DIV_BODY[33] = {
            0x9C,
            0x50,
            0xC5, 0xF9, 0x7E, 0xC0,
            0xA9, 0x00, 0x00, 0x80, 0x7F,
            0x75, 0x08,
            0xC5, 0xF8, 0x57, 0xC0,
            0x58,
            0x9D,
            0xEB, 0x06,
            0x58,
            0x9D,
            0xC5, 0xCA, 0x5E, 0xC0,
            0xC5, 0xF8, 0x28, 0x74, 0x24, 0x30
        };
        memcpy(d, DIV_BODY, sizeof(DIV_BODY));
        d[33] = 0xE9;
        sc_wr_i32(d + 34u, rel_back);

        memcpy(out_patches->div_orig, SIG_DIV_SITE, 10u);
        out_patches->div_patched[0] = 0xE9;
        sc_wr_i32(out_patches->div_patched + 1u, rel_to_stub);
        memset(out_patches->div_patched + 5u, 0x90, 5u);
    }

    /* 3. ALL 16 eff_ts (0x6DF5B80) writer leaf stubs.
     *    Zero registers or flags clobbered; stores 0.0f while *frozen_flag_ptr != 0. */
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT; ++i) {
        const rvi_sc_eff_spec *es = &SC_EFF_SPECS[i];
        size_t slen = (size_t)es->len;
        uintptr_t site_va = (uintptr_t)layout->eff_ts_sites[i];
        uintptr_t stub_va = cave_va + eff_off[i];
        int32_t rel_to_stub = 0;
        int32_t rel_back = 0;
        if (!rvi_sc_rel32_fits(site_va + 5u, stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(stub_va + eff_len[i], site_va + slen, &rel_back)) {
            if (out_err) *out_err = "rel32_eff_ts_overflow";
            return false;
        }

        uint8_t *e = cave + eff_off[i];
        if (es->kind == RVI_SC_EFF_VMOVSS) {
            uint8_t vex_b1 = es->bytes[1]; /* 0x7A (xmm8) or 0xFA (xmm0/xmm1) */
            uint8_t modrm = es->bytes[3];  /* 0x05 (xmm0/xmm8) or 0x0D (xmm1) */
            if ((vex_b1 != 0x7Au && vex_b1 != 0xFAu) || (modrm != 0x05u && modrm != 0x0Du)) {
                if (out_err) *out_err = "eff_ts_bad_vex";
                return false;
            }
            uint8_t modrm_rax = (uint8_t)(modrm & 0x38u);
            e[0x00] = 0x9C;
            e[0x01] = 0x50;
            e[0x02] = 0x48;
            e[0x03] = 0xB8;
            sc_wr_u64(e + 0x04, (uint64_t)(uintptr_t)frozen_flag_ptr);
            e[0x0C] = 0x83;
            e[0x0D] = 0x38;
            e[0x0E] = 0x00;
            e[0x0F] = 0x48;
            e[0x10] = 0xB8;
            sc_wr_u64(e + 0x11, (uint64_t)(uintptr_t)layout->eff_ts_ptr);
            e[0x19] = 0x74;
            e[0x1A] = 0x08;
            e[0x1B] = 0xC7;
            e[0x1C] = 0x00;
            e[0x1D] = 0x00;
            e[0x1E] = 0x00;
            e[0x1F] = 0x00;
            e[0x20] = 0x00;
            e[0x21] = 0xEB;
            e[0x22] = 0x04;
            e[0x23] = 0xC5;
            e[0x24] = vex_b1;
            e[0x25] = 0x11;
            e[0x26] = modrm_rax;
            e[0x27] = 0x58;
            e[0x28] = 0x9D;
            e[0x29] = 0xE9;
            sc_wr_i32(e + 0x2A, rel_back);
        } else if (es->kind == RVI_SC_EFF_MOV_EAX) {
            /* 6 B: mov [rip+d], eax -> preserves eax/rcx/rax/flags (reads saved eax from [rsp+8]). */
            e[0x00] = 0x9C;
            e[0x01] = 0x50;
            e[0x02] = 0x51;
            e[0x03] = 0x48;
            e[0x04] = 0xB8;
            sc_wr_u64(e + 0x05, (uint64_t)(uintptr_t)frozen_flag_ptr);
            e[0x0D] = 0x83;
            e[0x0E] = 0x38;
            e[0x0F] = 0x00;
            e[0x10] = 0x48;
            e[0x11] = 0xB8;
            sc_wr_u64(e + 0x12, (uint64_t)(uintptr_t)layout->eff_ts_ptr);
            e[0x1A] = 0x74;
            e[0x1B] = 0x08;
            e[0x1C] = 0xC7;
            e[0x1D] = 0x00;
            e[0x1E] = 0x00;
            e[0x1F] = 0x00;
            e[0x20] = 0x00;
            e[0x21] = 0x00;
            e[0x22] = 0xEB;
            e[0x23] = 0x06;
            e[0x24] = 0x8B;
            e[0x25] = 0x4C;
            e[0x26] = 0x24;
            e[0x27] = 0x08;
            e[0x28] = 0x89;
            e[0x29] = 0x08;
            e[0x2A] = 0x59;
            e[0x2B] = 0x58;
            e[0x2C] = 0x9D;
            e[0x2D] = 0xE9;
            sc_wr_i32(e + 0x2E, rel_back);
        } else if (es->kind == RVI_SC_EFF_MOV_IMM32) {
            /* 10 B: mov dword ptr [rip+d], imm32. */
            e[0x00] = 0x9C;
            e[0x01] = 0x50;
            e[0x02] = 0x48;
            e[0x03] = 0xB8;
            sc_wr_u64(e + 0x04, (uint64_t)(uintptr_t)frozen_flag_ptr);
            e[0x0C] = 0x83;
            e[0x0D] = 0x38;
            e[0x0E] = 0x00;
            e[0x0F] = 0x48;
            e[0x10] = 0xB8;
            sc_wr_u64(e + 0x11, (uint64_t)(uintptr_t)layout->eff_ts_ptr);
            e[0x19] = 0x74;
            e[0x1A] = 0x08;
            e[0x1B] = 0xC7;
            e[0x1C] = 0x00;
            e[0x1D] = 0x00;
            e[0x1E] = 0x00;
            e[0x1F] = 0x00;
            e[0x20] = 0x00;
            e[0x21] = 0xEB;
            e[0x22] = 0x06;
            e[0x23] = 0xC7;
            e[0x24] = 0x00;
            memcpy(e + 0x25, es->bytes + 6u, 4u);
            e[0x29] = 0x58;
            e[0x2A] = 0x9D;
            e[0x2B] = 0xE9;
            sc_wr_i32(e + 0x2C, rel_back);
        } else {
            if (out_err) *out_err = "eff_ts_bad_kind";
            return false;
        }

        memcpy(out_patches->eff_ts_orig[i], es->bytes, slen);
        out_patches->eff_ts_patched[i][0] = 0xE9;
        sc_wr_i32(out_patches->eff_ts_patched[i] + 1u, rel_to_stub);
        if (slen > 5u) {
            memset(out_patches->eff_ts_patched[i] + 5u, 0x90, slen - 5u);
        }
        out_patches->eff_ts_len[i] = es->len;
    }

    /* 4. 4x camera blend ramp ns_dt reader leaf stubs (50 B each).
     *    Zero registers or flags clobbered; loads cam_dt (0x0A958364, 1.0x) while
     *    *frozen_flag_ptr != 0, otherwise original ns_dt (0x0A943774).
     *
     *    00: 9C                      pushfq
     *    01: 50                      push rax
     *    02: 48 B8 <frozen_flag_ptr> mov rax, frozen_flag_ptr
     *    0C: 83 38 00                cmp dword ptr [rax], 0
     *    0F: 74 0C                   je .unfrozen (0x1D)
     *    11: 48 B8 <cam_dt_ptr>      mov rax, cam_dt_ptr
     *    1B: EB 0A                   jmp .load (0x27)
     *    1D: 48 B8 <ns_dt_ptr>       mov rax, ns_dt_ptr
     *    27: C5 FA 10 <modrm_rax>    vmovss xmmN, dword ptr [rax]
     *    2B: 58                      pop rax
     *    2C: 9D                      popfq
     *    2D: E9 <rel32>              jmp (site + 8)
     */
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT; ++i) {
        const rvi_sc_cam_blend_spec *cs = &SC_CAM_BLEND_SPECS[i];
        uintptr_t site_va = (uintptr_t)layout->cam_blend_sites[i];
        uintptr_t stub_va = cave_va + cam_blend_off[i];
        int32_t rel_to_stub = 0;
        int32_t rel_back = 0;
        if (!layout->cam_dt_ptr || !layout->ns_dt_ptr) {
            if (out_err) *out_err = "bad_arg";
            return false;
        }
        if (!rvi_sc_rel32_fits(site_va + 5u, stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(stub_va + cam_blend_len, site_va + 8u, &rel_back)) {
            if (out_err) *out_err = "rel32_cam_blend_overflow";
            return false;
        }
        uint8_t modrm = cs->bytes[3];
        if (cs->bytes[0] != 0xC5u || cs->bytes[1] != 0xFAu || cs->bytes[2] != 0x10u ||
            (modrm & 0xC7u) != 0x05u) {
            if (out_err) *out_err = "cam_blend_bad_vex";
            return false;
        }
        uint8_t modrm_rax = (uint8_t)(modrm & 0x38u);
        uint8_t *b = cave + cam_blend_off[i];
        b[0x00] = 0x9C;
        b[0x01] = 0x50;
        b[0x02] = 0x48;
        b[0x03] = 0xB8;
        sc_wr_u64(b + 0x04, (uint64_t)(uintptr_t)frozen_flag_ptr);
        b[0x0C] = 0x83;
        b[0x0D] = 0x38;
        b[0x0E] = 0x00;
        b[0x0F] = 0x74;
        b[0x10] = 0x0C;
        b[0x11] = 0x48;
        b[0x12] = 0xB8;
        sc_wr_u64(b + 0x13, (uint64_t)(uintptr_t)layout->cam_dt_ptr);
        b[0x1B] = 0xEB;
        b[0x1C] = 0x0A;
        b[0x1D] = 0x48;
        b[0x1E] = 0xB8;
        sc_wr_u64(b + 0x1F, (uint64_t)(uintptr_t)layout->ns_dt_ptr);
        b[0x27] = 0xC5;
        b[0x28] = 0xFA;
        b[0x29] = 0x10;
        b[0x2A] = modrm_rax;
        b[0x2B] = 0x58;
        b[0x2C] = 0x9D;
        b[0x2D] = 0xE9;
        sc_wr_i32(b + 0x2E, rel_back);

        memcpy(out_patches->cam_blend_orig[i], cs->bytes, 8u);
        out_patches->cam_blend_patched[i][0] = 0xE9;
        sc_wr_i32(out_patches->cam_blend_patched[i] + 1u, rel_to_stub);
        memset(out_patches->cam_blend_patched[i] + 5u, 0x90, 3u);
    }

    /* 5. ALL 74 zero-dt / zero-eff_ts divide & reciprocal guard leaf stubs.
     *    Zero GPR/flag clobber, exact lane semantics (vinsertps for vdivss, vxorps for vrcpps),
     *    gated strictly on *frozen_flag_ptr != 0 so unfrozen gameplay runs bit-identical retail. */
    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT; ++i) {
        const rvi_sc_div_guard_spec *gs = &SC_DIV_GUARD_SPECS[i];
        uintptr_t site_va = (uintptr_t)layout->div_guard_sites[i];
        if (!site_va || !layout->base) {
            if (out_err) *out_err = "bad_arg";
            return false;
        }
        size_t stub_off = cur;
        uintptr_t stub_va = cave_va + stub_off;
        if (cave_cap <= stub_off) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }
        uint8_t *g = cave + stub_off;
        size_t cap = cave_cap - stub_off;
        size_t p = 0u;
        bool ok = true;

        size_t tail_off = (size_t)gs->pre_len + (size_t)gs->div_len;
        size_t tail_len = (size_t)gs->len - tail_off;

        if (gs->pre_len > 0u) {
            ok = ok && sc_emit_bytes(g, cap, &p, gs->bytes, (size_t)gs->pre_len);
        }
        /* pushfq; push rax; mov rax, frozen_flag_ptr; cmp dword ptr [rax], 0 */
        ok = ok && sc_emit_b(g, cap, &p, 0x9Cu);
        ok = ok && sc_emit_b(g, cap, &p, 0x50u);
        ok = ok && sc_emit_b(g, cap, &p, 0x48u) && sc_emit_b(g, cap, &p, 0xB8u) &&
             sc_emit_u64(g, cap, &p, (uint64_t)(uintptr_t)frozen_flag_ptr);
        ok = ok && sc_emit_b(g, cap, &p, 0x83u) && sc_emit_b(g, cap, &p, 0x38u) &&
             sc_emit_b(g, cap, &p, 0x00u);

        if (gs->kind == RVI_SC_DG_DIV_RIP) {
            uint64_t mem_va = (uint64_t)(uintptr_t)(layout->base + gs->mem_rva);
            ok = ok && sc_emit_b(g, cap, &p, 0x48u) && sc_emit_b(g, cap, &p, 0xB8u) &&
                 sc_emit_u64(g, cap, &p, mem_va);
            ok = ok && sc_emit_b(g, cap, &p, 0x74u);
            size_t je_unfrozen = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            /* mov eax, dword ptr [rax]; test eax, 0x7F800000; jnz .frozen_nonzero */
            ok = ok && sc_emit_b(g, cap, &p, 0x8Bu) && sc_emit_b(g, cap, &p, 0x00u);
            ok = ok && sc_emit_b(g, cap, &p, 0xA9u) && sc_emit_u32(g, cap, &p, 0x7F800000u);
            ok = ok && sc_emit_b(g, cap, &p, 0x75u);
            size_t jnz_fz_nz = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            /* .zero: push 0; vinsertps dst, src1, [rsp], 0; pop rax; pop rax; popfq; jmp .after */
            ok = ok && sc_emit_b(g, cap, &p, 0x6Au) && sc_emit_b(g, cap, &p, 0x00u);
            ok = ok && sc_emit_vinsertps_rsp0(g, cap, &p, gs->dst, gs->src1);
            ok = ok && sc_emit_b(g, cap, &p, 0x58u) && sc_emit_b(g, cap, &p, 0x58u) &&
                 sc_emit_b(g, cap, &p, 0x9Du);
            ok = ok && sc_emit_b(g, cap, &p, 0xEBu);
            size_t jmp_after_z = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            /* .frozen_nonzero: push rax; vdivss dst, src1, [rsp]; pop rax; pop rax; popfq; jmp .after */
            size_t fz_nz_pos = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x50u);
            ok = ok && sc_emit_vdivss_rsp(g, cap, &p, gs->dst, gs->src1);
            ok = ok && sc_emit_b(g, cap, &p, 0x58u) && sc_emit_b(g, cap, &p, 0x58u) &&
                 sc_emit_b(g, cap, &p, 0x9Du);
            ok = ok && sc_emit_b(g, cap, &p, 0xEBu);
            size_t jmp_after_nz = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            /* .unfrozen: vdivss dst, src1, [rax]; pop rax; popfq */
            size_t unfrozen_pos = p;
            ok = ok && sc_emit_vdivss_rax(g, cap, &p, gs->dst, gs->src1);
            ok = ok && sc_emit_b(g, cap, &p, 0x58u) && sc_emit_b(g, cap, &p, 0x9Du);
            size_t after_pos = p;
            ok = ok && sc_patch_rel8(g, je_unfrozen, unfrozen_pos) &&
                 sc_patch_rel8(g, jnz_fz_nz, fz_nz_pos) &&
                 sc_patch_rel8(g, jmp_after_z, after_pos) &&
                 sc_patch_rel8(g, jmp_after_nz, after_pos);
        } else {
            ok = ok && sc_emit_b(g, cap, &p, 0x74u);
            size_t je_orig = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            if (gs->kind == RVI_SC_DG_DIV_RBP) {
                /* test dword ptr [rbp + disp32], 0x7F800000 */
                ok = ok && sc_emit_b(g, cap, &p, 0xF7u) && sc_emit_b(g, cap, &p, 0x85u) &&
                     sc_emit_u32(g, cap, &p, gs->mem_rva) &&
                     sc_emit_u32(g, cap, &p, 0x7F800000u);
            } else {
                ok = ok && sc_emit_vmovd_eax_xmm(g, cap, &p, gs->src2);
                ok = ok && sc_emit_b(g, cap, &p, 0xA9u) && sc_emit_u32(g, cap, &p, 0x7F800000u);
            }
            ok = ok && sc_emit_b(g, cap, &p, 0x75u);
            size_t jnz_orig = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            /* .zero: */
            if (gs->kind == RVI_SC_DG_RCPPS) {
                ok = ok && sc_emit_vxorps_self(g, cap, &p, gs->dst);
                ok = ok && sc_emit_b(g, cap, &p, 0x58u) && sc_emit_b(g, cap, &p, 0x9Du);
            } else {
                ok = ok && sc_emit_b(g, cap, &p, 0x6Au) && sc_emit_b(g, cap, &p, 0x00u);
                ok = ok && sc_emit_vinsertps_rsp0(g, cap, &p, gs->dst, gs->src1);
                ok = ok && sc_emit_b(g, cap, &p, 0x58u) && sc_emit_b(g, cap, &p, 0x58u) &&
                     sc_emit_b(g, cap, &p, 0x9Du);
            }
            ok = ok && sc_emit_b(g, cap, &p, 0xEBu);
            size_t jmp_after = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x00u);
            /* .orig: pop rax; popfq; <orig div_bytes> */
            size_t orig_pos = p;
            ok = ok && sc_emit_b(g, cap, &p, 0x58u) && sc_emit_b(g, cap, &p, 0x9Du);
            ok = ok && sc_emit_bytes(g, cap, &p, gs->bytes + gs->pre_len, (size_t)gs->div_len);
            size_t after_pos = p;
            ok = ok && sc_patch_rel8(g, je_orig, orig_pos) &&
                 sc_patch_rel8(g, jnz_orig, orig_pos) &&
                 sc_patch_rel8(g, jmp_after, after_pos);
        }

        /* Relocated trailing instruction(s), if any. */
        if (tail_len > 0u) {
            if (gs->tail_kind == RVI_SC_TAIL_CALL) {
                int32_t rel_call = 0;
                uintptr_t tgt_va = (uintptr_t)(layout->base + gs->tail_tgt_rva);
                if (!rvi_sc_rel32_fits(stub_va + p + 5u, tgt_va, &rel_call)) {
                    if (out_err) *out_err = "rel32_div_guard_tail_overflow";
                    return false;
                }
                ok = ok && sc_emit_b(g, cap, &p, 0xE8u) && sc_emit_i32(g, cap, &p, rel_call);
            } else if (gs->tail_kind == RVI_SC_TAIL_RIP) {
                int32_t rel_rip = 0;
                uintptr_t tgt_va = (uintptr_t)(layout->base + gs->tail_tgt_rva);
                if (!rvi_sc_rel32_fits(stub_va + p + tail_len, tgt_va, &rel_rip)) {
                    if (out_err) *out_err = "rel32_div_guard_tail_overflow";
                    return false;
                }
                ok = ok && sc_emit_bytes(g, cap, &p, gs->bytes + tail_off, (size_t)gs->tail_disp_off) &&
                     sc_emit_i32(g, cap, &p, rel_rip);
            } else {
                ok = ok && sc_emit_bytes(g, cap, &p, gs->bytes + tail_off, tail_len);
            }
        }

        int32_t rel_to_stub = 0;
        int32_t rel_back = 0;
        if (!ok) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }
        if (!rvi_sc_rel32_fits(site_va + 5u, stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(stub_va + p + 5u, site_va + (size_t)gs->len, &rel_back)) {
            if (out_err) *out_err = "rel32_div_guard_overflow";
            return false;
        }
        if (!sc_emit_b(g, cap, &p, 0xE9u) || !sc_emit_i32(g, cap, &p, rel_back)) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }

        size_t padded = (p + 15u) & ~(size_t)15u;
        if (cave_cap < stub_off + padded) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }
        if (padded > p) {
            memset(g + p, 0xCC, padded - p);
        }

        memcpy(out_patches->div_guard_orig[i], gs->bytes, (size_t)gs->len);
        out_patches->div_guard_patched[i][0] = 0xE9u;
        sc_wr_i32(out_patches->div_guard_patched[i] + 1u, rel_to_stub);
        if (gs->len > 5u) {
            memset(out_patches->div_guard_patched[i] + 5u, 0x90, (size_t)gs->len - 5u);
        }
        out_patches->div_guard_len[i] = gs->len;
        out_off->div_guard_off[i] = stub_off;
        out_off->div_guard_len[i] = p;
        cur = stub_off + padded;
    }

    /* 6. 2x audio freeze gate leaf stubs (32 B each).
     *    Zero GPR/flag clobber; preserves rax[63:8] and bits 1..7 of [reg+0x3CDF8].
     *
     *    00: 8A 8x F8 CD 03 00       mov al, byte ptr [rsi/rcx + 0x3CDF8]
     *    06: 9C                      pushfq
     *    07: 51                      push rcx
     *    08: 48 B9 <audio_flag_ptr>  mov rcx, audio_frozen_flag_ptr
     *    12: 83 39 00                cmp dword ptr [rcx], 0
     *    15: 74 02                   je .skip (0x19)
     *    17: 0C 01                   or al, 1
     *    19: 59                      pop rcx
     *    1A: 9D                      popfq
     *    1B: E9 <rel32>              jmp (site + 6)
     */
    if (layout->audio_drain_mode != (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL &&
        layout->audio_drain_mode != (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC) {
        if (out_err) *out_err = "bad_arg";
        return false;
    }
    const bool use_mix_inc = (layout->audio_drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_MIX_INC);
    size_t audio_off[RVI_SC_AUDIO_GATE_COUNT];
    for (size_t i = 0u; i < RVI_SC_AUDIO_GATE_COUNT; ++i) {
        const rvi_sc_audio_gate_spec *as = &SC_AUDIO_SPECS[i];
        uintptr_t site_va = (uintptr_t)layout->audio_gate_sites[i];
        if (!site_va) {
            if (out_err) *out_err = "bad_arg";
            return false;
        }
        const bool inc_mix = (use_mix_inc && i == 0u);
        const size_t body_len = inc_mix ? 39u : 32u;
        const size_t pad_len  = inc_mix ? 48u : 32u;
        if (cave_cap < cur + pad_len) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }
        audio_off[i] = cur;
        uintptr_t stub_va = cave_va + cur;
        int32_t rel_to_stub = 0;
        int32_t rel_back = 0;
        if (!rvi_sc_rel32_fits(site_va + 5u, stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(stub_va + body_len, site_va + 6u, &rel_back)) {
            if (out_err) *out_err = "rel32_audio_overflow";
            return false;
        }
        uint8_t *a = cave + cur;
        memcpy(a, as->sig, 6u);
        a[0x06] = 0x9Cu;
        a[0x07] = 0x51u;
        a[0x08] = 0x48u;
        a[0x09] = 0xB9u;
        sc_wr_u64(a + 0x0A, (uint64_t)(uintptr_t)audio_frozen_flag_ptr);
        a[0x12] = 0x83u;
        a[0x13] = 0x39u;
        a[0x14] = 0x00u;
        if (inc_mix) {
            /* Site A mix_inc mode: lock inc dword ptr [rsi+0x1548]; or al, 1 while audio frozen. */
            a[0x15] = 0x74u;
            a[0x16] = 0x09u;
            a[0x17] = 0xF0u;
            a[0x18] = 0xFFu;
            a[0x19] = 0x86u;
            a[0x1Au] = 0x48u;
            a[0x1Bu] = 0x15u;
            a[0x1Cu] = 0x00u;
            a[0x1Du] = 0x00u;
            a[0x1Eu] = 0x0Cu;
            a[0x1Fu] = 0x01u;
            a[0x20] = 0x59u;
            a[0x21] = 0x9Du;
            a[0x22] = 0xE9u;
            sc_wr_i32(a + 0x23, rel_back);
            memset(a + 0x27, 0xCC, pad_len - body_len);
        } else {
            a[0x15] = 0x74u;
            a[0x16] = 0x02u;
            a[0x17] = 0x0Cu;
            a[0x18] = 0x01u;
            a[0x19] = 0x59u;
            a[0x1A] = 0x9Du;
            a[0x1B] = 0xE9u;
            sc_wr_i32(a + 0x1C, rel_back);
        }

        memcpy(out_patches->audio_gate_orig[i], as->sig, 6u);
        out_patches->audio_gate_patched[i][0] = 0xE9u;
        sc_wr_i32(out_patches->audio_gate_patched[i] + 1u, rel_to_stub);
        out_patches->audio_gate_patched[i][5] = 0x90u;
        cur += pad_len;
    }

    /* 6b. 2x audio command-buffer drain-gate leaf stubs (41 B body, padded to 48 B each).
     *     Zero GPR/flag clobber; preserves exact eax/ecx/rflags on both branches.
     *     Frozen  (*audio_frozen_flag_ptr != 0): skips add ecx,3 / cmp / jb -> jmp (site + 7).
     *     Unfrozen(*audio_frozen_flag_ptr == 0): runs add ecx,3; cmp eax,ecx; jb rel32 skip; jmp (site + 7).
     *
     *     00: 9C                      pushfq
     *     01: 51                      push rcx
     *     02: 48 B9 <audio_flag_ptr>  mov rcx, audio_frozen_flag_ptr
     *     0C: 83 39 00                cmp dword ptr [rcx], 0
     *     0F: 59                      pop rcx              (does NOT modify flags)
     *     10: 74 06                   je .unfrozen (0x18)
     *     12: 9D                      popfq
     *     13: E9 <rel32_ft_frozen>    jmp (site + 7)
     *     18: 9D                      popfq
     *     19: 83 C1 03                add ecx, 3
     *     1C: 39 C8                   cmp eax, ecx
     *     1E: 0F 82 <rel32_skip>      jb skip_target (0x043A6C62 / 0x043A6D1B)
     *     24: E9 <rel32_ft_unfrozen>  jmp (site + 7)
     *     29..2F: CC x 7              int3 pad
     */
    const size_t drain_stub_pad = 48u;
    size_t audio_drain_off[RVI_SC_AUDIO_DRAIN_COUNT];
    memset(audio_drain_off, 0, sizeof(audio_drain_off));
    for (size_t i = 0u; !use_mix_inc && i < RVI_SC_AUDIO_DRAIN_COUNT; ++i) {
        const rvi_sc_audio_drain_spec *ds = &SC_AUDIO_DRAIN_SPECS[i];
        uintptr_t site_va = (uintptr_t)layout->audio_drain_sites[i];
        if (!site_va || !layout->base) {
            if (out_err) *out_err = "bad_arg";
            return false;
        }
        if (cave_cap < cur + drain_stub_pad) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }
        audio_drain_off[i] = cur;
        uintptr_t stub_va = cave_va + cur;
        uintptr_t fallthrough_va = site_va + 7u;
        uintptr_t skip_va = (uintptr_t)(layout->base + ds->skip_rva);
        int32_t rel_to_stub = 0;
        int32_t rel_ft_frozen = 0;
        int32_t rel_skip = 0;
        int32_t rel_ft_unfrozen = 0;
        if (!rvi_sc_rel32_fits(site_va + 5u, stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(stub_va + 0x18u, fallthrough_va, &rel_ft_frozen) ||
            !rvi_sc_rel32_fits(stub_va + 0x24u, skip_va, &rel_skip) ||
            !rvi_sc_rel32_fits(stub_va + 0x29u, fallthrough_va, &rel_ft_unfrozen)) {
            if (out_err) *out_err = "rel32_audio_drain_overflow";
            return false;
        }
        uint8_t *d = cave + cur;
        d[0x00] = 0x9Cu;
        d[0x01] = 0x51u;
        d[0x02] = 0x48u;
        d[0x03] = 0xB9u;
        sc_wr_u64(d + 0x04, (uint64_t)(uintptr_t)audio_frozen_flag_ptr);
        d[0x0C] = 0x83u;
        d[0x0D] = 0x39u;
        d[0x0E] = 0x00u;
        d[0x0F] = 0x59u;
        d[0x10] = 0x74u;
        d[0x11] = 0x06u;
        d[0x12] = 0x9Du;
        d[0x13] = 0xE9u;
        sc_wr_i32(d + 0x14, rel_ft_frozen);
        d[0x18] = 0x9Du;
        d[0x19] = 0x83u;
        d[0x1A] = 0xC1u;
        d[0x1B] = 0x03u;
        d[0x1C] = 0x39u;
        d[0x1D] = 0xC8u;
        d[0x1E] = 0x0Fu;
        d[0x1F] = 0x82u;
        sc_wr_i32(d + 0x20, rel_skip);
        d[0x24] = 0xE9u;
        sc_wr_i32(d + 0x25, rel_ft_unfrozen);
        memset(d + 0x29, 0xCC, drain_stub_pad - 0x29u);

        memcpy(out_patches->audio_drain_orig[i], ds->sig, 7u);
        out_patches->audio_drain_patched[i][0] = 0xE9u;
        sc_wr_i32(out_patches->audio_drain_patched[i] + 1u, rel_to_stub);
        out_patches->audio_drain_patched[i][5] = 0x90u;
        out_patches->audio_drain_patched[i][6] = 0x90u;
        cur += drain_stub_pad;
    }

    /* 7. Up to 7 optional pinned-tid timer bypass detours + orig trampolines. */
    size_t tid_detour_off[RVI_SC_TID_HOOK_COUNT];
    size_t tid_orig_off[RVI_SC_TID_HOOK_COUNT];
    memset(tid_detour_off, 0, sizeof(tid_detour_off));
    memset(tid_orig_off, 0, sizeof(tid_orig_off));
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        if (layout->tid_sites[i] == NULL) {
            continue;
        }
        const rvi_sc_tid_hook_spec *ts = &SC_TID_SPECS[i];
        size_t plen = (size_t)layout->tid_patch_len[i];
        size_t det_off = cur;
        size_t det_pad = 16u;
        size_t orig_off = det_off + det_pad;
        size_t orig_len = plen + 5u;
        size_t orig_pad = 32u;
        if (orig_len > orig_pad || cave_cap < orig_off + orig_pad) {
            if (out_err) *out_err = "cave_too_small";
            return false;
        }
        uintptr_t site_va = (uintptr_t)layout->tid_sites[i];
        uintptr_t det_stub_va = cave_va + det_off;
        uintptr_t orig_stub_va = cave_va + orig_off;
        int32_t rel_to_stub = 0;
        int32_t rel_back = 0;
        if (!rvi_sc_rel32_fits(site_va + 5u, det_stub_va, &rel_to_stub) ||
            !rvi_sc_rel32_fits(orig_stub_va + orig_len, site_va + plen, &rel_back)) {
            if (out_err) *out_err = "rel32_tid_overflow";
            return false;
        }
        uint8_t *td = cave + det_off;
        td[0] = 0xFFu;
        td[1] = 0x25u;
        td[2] = 0x00u;
        td[3] = 0x00u;
        td[4] = 0x00u;
        td[5] = 0x00u;
        sc_wr_u64(td + 6u, (uint64_t)tid_detour_vas[i]);
        memset(td + 14u, 0xCC, det_pad - 14u);

        uint8_t *to = cave + orig_off;
        memcpy(to, ts->sig, plen);
        to[plen] = 0xE9u;
        sc_wr_i32(to + plen + 1u, rel_back);
        memset(to + orig_len, 0xCC, orig_pad - orig_len);

        memcpy(out_patches->tid_orig[i], ts->sig, plen);
        out_patches->tid_patched[i][0] = 0xE9u;
        sc_wr_i32(out_patches->tid_patched[i] + 1u, rel_to_stub);
        if (plen > 5u) {
            memset(out_patches->tid_patched[i] + 5u, 0x90, plen - 5u);
        }
        out_patches->tid_len[i] = (uint8_t)plen;
        tid_detour_off[i] = det_off;
        tid_orig_off[i] = orig_off;
        cur = orig_off + orig_pad;
    }

    out_off->step_off = step_off;
    out_off->div_off = div_off;
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT; ++i) {
        out_off->eff_ts_off[i] = eff_off[i];
    }
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT; ++i) {
        out_off->cam_blend_off[i] = cam_blend_off[i];
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_GATE_COUNT; ++i) {
        out_off->audio_gate_off[i] = audio_off[i];
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_DRAIN_COUNT; ++i) {
        out_off->audio_drain_off[i] = audio_drain_off[i];
    }
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        out_off->tid_detour_off[i] = tid_detour_off[i];
        out_off->tid_orig_off[i] = tid_orig_off[i];
    }
    out_off->total_bytes = cur;
    return true;
}

/* ---- Minimal strict JSON parser for rewindvi:splitclock_cmd ---- */
typedef struct sc_jcur {
    const char *s;
    size_t      len;
    size_t      pos;
} sc_jcur;

static void sc_j_ws(sc_jcur *c) {
    while (c->pos < c->len) {
        char ch = c->s[c->pos];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            c->pos++;
        } else {
            break;
        }
    }
}

static bool sc_j_lit(sc_jcur *c, const char *lit, size_t n) {
    if (c->len - c->pos < n || memcmp(c->s + c->pos, lit, n) != 0) {
        return false;
    }
    c->pos += n;
    return true;
}

static bool sc_j_bool(sc_jcur *c, bool *out) {
    if (sc_j_lit(c, "true", 4u)) {
        *out = true;
        return true;
    }
    if (sc_j_lit(c, "false", 5u)) {
        *out = false;
        return true;
    }
    return false;
}

static bool sc_j_u32(sc_jcur *c, uint32_t *out) {
    if (c->pos >= c->len || c->s[c->pos] < '0' || c->s[c->pos] > '9') {
        return false;
    }
    if (c->s[c->pos] == '0') {
        c->pos++;
        if (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') {
            return false;
        }
        *out = 0u;
        return true;
    }
    uint64_t val = 0u;
    while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') {
        val = val * 10u + (uint64_t)(c->s[c->pos] - '0');
        if (val > 0xFFFFFFFFull) {
            return false;
        }
        c->pos++;
    }
    *out = (uint32_t)val;
    return true;
}

static bool sc_j_string(sc_jcur *c, char *dst, size_t dst_cap, size_t *out_len) {
    if (c->pos >= c->len || c->s[c->pos] != '"') {
        return false;
    }
    c->pos++;
    size_t n = 0u;
    while (c->pos < c->len) {
        unsigned char ch = (unsigned char)c->s[c->pos++];
        if (ch == '"') {
            if (dst && dst_cap > 0u) dst[n] = '\0';
            if (out_len) *out_len = n;
            return true;
        }
        if (ch < 0x20u) {
            return false;
        }
        if (ch == '\\') {
            if (c->pos >= c->len) return false;
            char esc = c->s[c->pos++];
            switch (esc) {
                case '"': case '\\': case '/': case 'b': case 'f': case 'n': case 'r': case 't':
                    ch = (unsigned char)esc;
                    break;
                case 'u':
                    if (c->len - c->pos < 4u) return false;
                    c->pos += 4u;
                    ch = '?';
                    break;
                default:
                    return false;
            }
        }
        if (dst && n + 1u < dst_cap) {
            dst[n++] = (char)ch;
        } else if (dst) {
            return false;
        }
    }
    return false;
}

static bool sc_j_skip(sc_jcur *c, int depth) {
    if (depth > RVI_SC_JSON_MAX_DEPTH) return false;
    sc_j_ws(c);
    if (c->pos >= c->len) return false;
    char ch = c->s[c->pos];
    if (ch == '"') {
        return sc_j_string(c, NULL, 0u, NULL);
    }
    if (ch == 't') return sc_j_lit(c, "true", 4u);
    if (ch == 'f') return sc_j_lit(c, "false", 5u);
    if (ch == 'n') return sc_j_lit(c, "null", 4u);
    if (ch == '-' || (ch >= '0' && ch <= '9')) {
        if (ch == '-') c->pos++;
        if (c->pos >= c->len) return false;
        if (c->s[c->pos] == '0') c->pos++;
        else if (c->s[c->pos] >= '1' && c->s[c->pos] <= '9') {
            while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') c->pos++;
        } else return false;
        if (c->pos < c->len && c->s[c->pos] == '.') {
            c->pos++;
            if (c->pos >= c->len || c->s[c->pos] < '0' || c->s[c->pos] > '9') return false;
            while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') c->pos++;
        }
        if (c->pos < c->len && (c->s[c->pos] == 'e' || c->s[c->pos] == 'E')) {
            c->pos++;
            if (c->pos < c->len && (c->s[c->pos] == '+' || c->s[c->pos] == '-')) c->pos++;
            if (c->pos >= c->len || c->s[c->pos] < '0' || c->s[c->pos] > '9') return false;
            while (c->pos < c->len && c->s[c->pos] >= '0' && c->s[c->pos] <= '9') c->pos++;
        }
        return true;
    }
    if (ch == '[') {
        c->pos++;
        sc_j_ws(c);
        if (c->pos < c->len && c->s[c->pos] == ']') { c->pos++; return true; }
        for (;;) {
            if (!sc_j_skip(c, depth + 1)) return false;
            sc_j_ws(c);
            if (c->pos >= c->len) return false;
            if (c->s[c->pos] == ']') { c->pos++; return true; }
            if (c->s[c->pos] != ',') return false;
            c->pos++;
        }
    }
    if (ch == '{') {
        c->pos++;
        sc_j_ws(c);
        if (c->pos < c->len && c->s[c->pos] == '}') { c->pos++; return true; }
        for (;;) {
            sc_j_ws(c);
            if (!sc_j_string(c, NULL, 0u, NULL)) return false;
            sc_j_ws(c);
            if (c->pos >= c->len || c->s[c->pos] != ':') return false;
            c->pos++;
            if (!sc_j_skip(c, depth + 1)) return false;
            sc_j_ws(c);
            if (c->pos >= c->len) return false;
            if (c->s[c->pos] == '}') { c->pos++; return true; }
            if (c->s[c->pos] != ',') return false;
            c->pos++;
        }
    }
    return false;
}

bool rvi_sc_json_parse_cmd(const char *json, rvi_sc_cmd *out) {
    if (!json || !out) {
        return false;
    }
    size_t len = 0u;
    while (len <= RVI_SC_JSON_MAX_INPUT && json[len] != '\0') {
        len++;
    }
    if (len == 0u || len > RVI_SC_JSON_MAX_INPUT) {
        return false;
    }
    sc_jcur c = { json, len, 0u };
    sc_j_ws(&c);
    if (c.pos >= c.len || c.s[c.pos] != '{') return false;
    c.pos++;
    sc_j_ws(&c);
    if (c.pos < c.len && c.s[c.pos] == '}') return false;

    rvi_sc_cmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    bool seen_query = false;

    for (;;) {
        char key[24];
        size_t klen = 0u;
        sc_j_ws(&c);
        size_t kstart = c.pos;
        if (!sc_j_string(&c, key, sizeof(key), &klen)) {
            c.pos = kstart;
            if (!sc_j_string(&c, NULL, 0u, NULL)) return false;
            key[0] = '\0';
            klen = 0u;
        }
        sc_j_ws(&c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        c.pos++;
        sc_j_ws(&c);
        if (c.pos >= c.len) return false;

        if (klen == 6u && memcmp(key, "active", 6u) == 0) {
            if (cmd.has_active || !sc_j_bool(&c, &cmd.active)) return false;
            cmd.has_active = true;
        } else if (klen == 3u && memcmp(key, "seq", 3u) == 0) {
            if (cmd.has_seq || !sc_j_u32(&c, &cmd.seq)) return false;
            cmd.has_seq = true;
        } else if (klen == 4u && memcmp(key, "mask", 4u) == 0) {
            uint32_t m = 0u;
            if (cmd.has_mask || !sc_j_u32(&c, &m)) return false;
            cmd.mask = m & RVI_SC_MASK_ALL;
            cmd.has_mask = true;
        } else if (klen == 9u && memcmp(key, "freeze_fc", 9u) == 0) {
            if (cmd.has_freeze_fc || !sc_j_bool(&c, &cmd.freeze_fc)) return false;
            cmd.has_freeze_fc = true;
        } else if (klen == 5u && memcmp(key, "probe", 5u) == 0) {
            if (cmd.has_probe || !sc_j_bool(&c, &cmd.probe)) return false;
            cmd.has_probe = true;
        } else if (klen == 9u && memcmp(key, "freeze_vk", 9u) == 0) {
            uint32_t vk = 0u;
            if (cmd.has_freeze_vk || !sc_j_u32(&c, &vk) || vk > 254u) return false;
            cmd.freeze_vk = vk;
            cmd.has_freeze_vk = true;
        } else if (klen == 8u && memcmp(key, "panic_vk", 8u) == 0) {
            uint32_t vk = 0u;
            if (cmd.has_panic_vk || !sc_j_u32(&c, &vk) || vk > 254u) return false;
            cmd.panic_vk = vk;
            cmd.has_panic_vk = true;
        } else if (klen == 5u && memcmp(key, "query", 5u) == 0) {
            if (seen_query || !sc_j_bool(&c, &cmd.query)) return false;
            seen_query = true;
        } else {
            if (!sc_j_skip(&c, 1)) return false;
        }

        sc_j_ws(&c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            c.pos++;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        c.pos++;
    }
    sc_j_ws(&c);
    if (c.pos != c.len) {
        return false;
    }
    *out = cmd;
    return true;
}

/* ---- Bounded JSON stats formatter ---- */
static bool sc_app_bytes(char *dst, size_t cap, size_t *pos, const char *src, size_t n) {
    if (*pos >= cap || n >= cap - *pos) return false;
    if (n > 0u) {
        memcpy(dst + *pos, src, n);
        *pos += n;
    }
    dst[*pos] = '\0';
    return true;
}

static bool sc_app_cstr(char *dst, size_t cap, size_t *pos, const char *s) {
    return sc_app_bytes(dst, cap, pos, s, strlen(s));
}

static bool sc_app_char(char *dst, size_t cap, size_t *pos, char ch) {
    if (*pos + 1u >= cap) return false;
    dst[*pos] = ch;
    (*pos)++;
    dst[*pos] = '\0';
    return true;
}

static bool sc_app_u32(char *dst, size_t cap, size_t *pos, uint32_t v) {
    char tmp[16];
    size_t n = 0u;
    if (v == 0u) return sc_app_char(dst, cap, pos, '0');
    while (v > 0u && n < sizeof(tmp)) {
        tmp[n++] = (char)('0' + (v % 10u));
        v /= 10u;
    }
    while (n > 0u) {
        if (!sc_app_char(dst, cap, pos, tmp[--n])) return false;
    }
    return true;
}

static bool sc_app_f32_4(char *dst, size_t cap, size_t *pos, float v) {
    if (!sc_is_finite_f32(v)) {
        return sc_app_bytes(dst, cap, pos, "0.0000", 6u);
    }
    if (v > 100000.0f) v = 100000.0f;
    if (v < -100000.0f) v = -100000.0f;
    int64_t scaled = (int64_t)(v * 10000.0f + (v >= 0.0f ? 0.5f : -0.5f));
    if (scaled == 0) {
        return sc_app_bytes(dst, cap, pos, "0.0000", 6u);
    }
    uint64_t mag = 0u;
    if (scaled < 0) {
        if (!sc_app_char(dst, cap, pos, '-')) return false;
        mag = (uint64_t)(-scaled);
    } else {
        mag = (uint64_t)scaled;
    }
    uint32_t whole = (uint32_t)(mag / 10000u);
    uint32_t frac = (uint32_t)(mag % 10000u);
    char fb[5];
    fb[0] = '.';
    fb[1] = (char)('0' + ((frac / 1000u) % 10u));
    fb[2] = (char)('0' + ((frac / 100u) % 10u));
    fb[3] = (char)('0' + ((frac / 10u) % 10u));
    fb[4] = (char)('0' + (frac % 10u));
    return sc_app_u32(dst, cap, pos, whole) && sc_app_bytes(dst, cap, pos, fb, 5u);
}

static bool sc_app_jstr(char *dst, size_t cap, size_t *pos, const char *s) {
    if (!sc_app_char(dst, cap, pos, '"')) return false;
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; ++p) {
            unsigned char c = *p;
            if (c == '"') { if (!sc_app_bytes(dst, cap, pos, "\\\"", 2u)) return false; }
            else if (c == '\\') { if (!sc_app_bytes(dst, cap, pos, "\\\\", 2u)) return false; }
            else if (c >= 0x20u && c < 0x7Fu) { if (!sc_app_char(dst, cap, pos, (char)c)) return false; }
        }
    }
    return sc_app_char(dst, cap, pos, '"');
}

bool rvi_sc_format_stats(const rvi_sc_stats *st, char *dst, size_t dst_cap) {
    if (!st || !dst || dst_cap == 0u) {
        return false;
    }
    size_t pos = 0u;
    dst[0] = '\0';
    return sc_app_cstr(dst, dst_cap, &pos, "{\"ready\":") &&
           sc_app_cstr(dst, dst_cap, &pos, st->ready ? "true" : "false") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"installed\":") &&
           sc_app_cstr(dst, dst_cap, &pos, st->installed ? "true" : "false") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"active\":") &&
           sc_app_cstr(dst, dst_cap, &pos, st->active ? "true" : "false") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"splitclock_ver\":") &&
           sc_app_u32(dst, dst_cap, &pos, RVI_SC_VERSION) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"err\":") &&
           sc_app_jstr(dst, dst_cap, &pos, st->err ? st->err : "") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"mask\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->mask & RVI_SC_MASK_ALL) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"freeze_fc\":") &&
           sc_app_cstr(dst, dst_cap, &pos, st->freeze_fc ? "true" : "false") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"gt\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->gt) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"dgt\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->dgt) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"fc\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->fc) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"dfc\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->dfc) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"eff_ts\":") &&
           sc_app_f32_4(dst, dst_cap, &pos, st->eff_ts) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"cam_dt\":") &&
           sc_app_f32_4(dst, dst_cap, &pos, st->cam_dt) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"sys_dt\":") &&
           sc_app_f32_4(dst, dst_cap, &pos, st->sys_dt) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"e0\":") &&
           sc_app_cstr(dst, dst_cap, &pos, st->e0 ? "true" : "false") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"e1\":") &&
           sc_app_cstr(dst, dst_cap, &pos, st->e1 ? "true" : "false") &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"sys_pause\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->sys_pause) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"frozen_calls\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->frozen_calls) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"stalled_fc\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->stalled_fc) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"user_thaw_gen\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->user_thaw_gen) &&
           sc_app_cstr(dst, dst_cap, &pos, ",\"user_thaw_kind\":") &&
           sc_app_u32(dst, dst_cap, &pos, st->user_thaw_kind) &&
           sc_app_char(dst, dst_cap, &pos, '}');
}

static bool sc_patch_write(uint8_t *dst, const uint8_t *src, size_t len) {
    DWORD old_prot = 0u;
    if (!VirtualProtect(dst, len, PAGE_EXECUTE_READWRITE, &old_prot)) {
        return false;
    }
    memcpy(dst, src, len);
    DWORD tmp = 0u;
    (void)VirtualProtect(dst, len, old_prot, &tmp);
    (void)FlushInstructionCache(GetCurrentProcess(), dst, len);
    return true;
}

bool rvi_sc_restore_verified_site(
    uint8_t       *addr,
    const uint8_t *expected_patched,
    const uint8_t *orig_bytes,
    size_t         len
) {
    if (!addr || !expected_patched || !orig_bytes || len == 0u) {
        return false;
    }
    if (memcmp(addr, expected_patched, len) != 0) {
        /* Refuse to overwrite a hook chained or replaced by another module! */
        return false;
    }
    return sc_patch_write(addr, orig_bytes, len);
}

bool rvi_sc_restore_patched_sites(
    const rvi_sc_layout       *layout,
    const rvi_sc_patch_backup *backup,
    size_t                     calls_done,
    bool                       div_done,
    size_t                     eff_done,
    size_t                     cam_done,
    size_t                     dg_done,
    size_t                     audio_done,
    size_t                     audio_drain_done,
    uint32_t                   tid_done_mask
) {
    if (!layout || !backup) {
        return false;
    }
    bool all_restored = true;
    for (size_t i = RVI_SC_TID_HOOK_COUNT; i > 0u; --i) {
        size_t idx = i - 1u;
        if ((tid_done_mask & (1u << idx)) != 0u) {
            if (!rvi_sc_restore_verified_site(
                    layout->tid_sites[idx],
                    backup->tid_patched[idx],
                    backup->tid_orig[idx],
                    (size_t)backup->tid_len[idx])) {
                all_restored = false;
            }
        }
    }
    for (size_t i = audio_drain_done; i > 0u; --i) {
        size_t idx = i - 1u;
        if (!rvi_sc_restore_verified_site(
                layout->audio_drain_sites[idx],
                backup->audio_drain_patched[idx],
                backup->audio_drain_orig[idx],
                7u)) {
            all_restored = false;
        }
    }
    for (size_t i = audio_done; i > 0u; --i) {
        size_t idx = i - 1u;
        if (!rvi_sc_restore_verified_site(
                layout->audio_gate_sites[idx],
                backup->audio_gate_patched[idx],
                backup->audio_gate_orig[idx],
                6u)) {
            all_restored = false;
        }
    }
    for (size_t i = dg_done; i > 0u; --i) {
        size_t idx = i - 1u;
        if (!rvi_sc_restore_verified_site(
                layout->div_guard_sites[idx],
                backup->div_guard_patched[idx],
                backup->div_guard_orig[idx],
                (size_t)backup->div_guard_len[idx])) {
            all_restored = false;
        }
    }
    for (size_t i = cam_done; i > 0u; --i) {
        size_t idx = i - 1u;
        if (!rvi_sc_restore_verified_site(
                layout->cam_blend_sites[idx],
                backup->cam_blend_patched[idx],
                backup->cam_blend_orig[idx],
                8u)) {
            all_restored = false;
        }
    }
    for (size_t i = eff_done; i > 0u; --i) {
        size_t idx = i - 1u;
        if (!rvi_sc_restore_verified_site(
                layout->eff_ts_sites[idx],
                backup->eff_ts_patched[idx],
                backup->eff_ts_orig[idx],
                (size_t)backup->eff_ts_len[idx])) {
            all_restored = false;
        }
    }
    if (div_done) {
        if (!rvi_sc_restore_verified_site(
                layout->div_site,
                backup->div_patched,
                backup->div_orig,
                10u)) {
            all_restored = false;
        }
    }
    for (size_t i = calls_done; i > 0u; --i) {
        size_t idx = i - 1u;
        if (!rvi_sc_restore_verified_site(
                layout->call_sites[idx],
                backup->call_patched[idx],
                backup->call_orig[idx],
                5u)) {
            all_restored = false;
        }
    }
    return all_restored;
}

bool rvi_sc_ip_in_ranges(uintptr_t ip, const rvi_sc_addr_range *ranges, size_t count) {
    if (!ranges || count == 0u) {
        return false;
    }
    for (size_t i = 0u; i < count; ++i) {
        if (ip >= ranges[i].start && ip < ranges[i].end) {
            return true;
        }
    }
    return false;
}

void rvi_sc_restore_eff_ts_cas(volatile int32_t *eff_ts_bits, float restore_val) {
    if (!eff_ts_bits) {
        return;
    }
    float clamped = rvi_sc_clamp_eff_ts(restore_val);
    int32_t bits = 0;
    memcpy(&bits, &clamped, sizeof(bits));
    /* Swap only +0.0f / -0.0f -> saved; never overwrite a live setter's newer non-zero value. */
    (void)InterlockedCompareExchange((volatile LONG *)eff_ts_bits, (LONG)bits, 0);
    (void)InterlockedCompareExchange((volatile LONG *)eff_ts_bits, (LONG)bits, (LONG)0x80000000u);
}

/* ---- Thread suspension helper for atomic .text patch/restore (KERNEL32 only) ---- */
typedef struct sc_thread_list {
    HANDLE handles[RVI_SC_MAX_THREADS];
    size_t count;
} sc_thread_list;

static sc_thread_list g_sc_threads;

static void sc_resume_threads(sc_thread_list *list) {
    if (!list) {
        return;
    }
    for (size_t i = 0u; i < list->count; ++i) {
        HANDLE h = list->handles[i];
        if (h) {
            (void)ResumeThread(h);
            (void)CloseHandle(h);
            list->handles[i] = NULL;
        }
    }
    list->count = 0u;
}

static bool sc_suspend_other_threads(
    sc_thread_list          *list,
    const rvi_sc_addr_range *ranges,
    size_t                   range_count,
    const char             **out_err
) {
    if (out_err) *out_err = NULL;
    if (!list) {
        if (out_err) *out_err = "bad_arg";
        return false;
    }
    list->count = 0u;

    DWORD pid = GetCurrentProcessId();
    DWORD self_tid = GetCurrentThreadId();

    for (uint32_t attempt = 0u; attempt < RVI_SC_SUSPEND_RETRIES; ++attempt) {
        HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0u);
        if (snap == INVALID_HANDLE_VALUE) {
            if (out_err) *out_err = "thread_snap_failed";
            return false;
        }

        THREADENTRY32 te;
        te.dwSize = sizeof(te);
        bool snap_ok = true;
        const char *fail_err = NULL;
        if (Thread32First(snap, &te)) {
            do {
                if (te.dwSize < sizeof(THREADENTRY32)) {
                    te.dwSize = sizeof(te);
                    continue;
                }
                if (te.th32OwnerProcessID != pid || te.th32ThreadID == self_tid) {
                    te.dwSize = sizeof(te);
                    continue;
                }
                if (list->count >= RVI_SC_MAX_THREADS) {
                    fail_err = "too_many_threads";
                    snap_ok = false;
                    break;
                }
                HANDLE h = OpenThread(
                    THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_LIMITED_INFORMATION,
                    FALSE,
                    te.th32ThreadID);
                if (!h) {
                    if (GetLastError() != ERROR_INVALID_PARAMETER) {
                        fail_err = "open_thread_failed";
                        snap_ok = false;
                        break;
                    }
                    te.dwSize = sizeof(te);
                    continue;
                }
                if (SuspendThread(h) == (DWORD)-1) {
                    DWORD exit_code = 0u;
                    BOOL got_exit = GetExitCodeThread(h, &exit_code);
                    (void)CloseHandle(h);
                    if (got_exit && exit_code != STILL_ACTIVE) {
                        te.dwSize = sizeof(te);
                        continue;
                    }
                    fail_err = "suspend_thread_failed";
                    snap_ok = false;
                    break;
                }
                list->handles[list->count++] = h;
                te.dwSize = sizeof(te);
            } while (Thread32Next(snap, &te));
        }
        (void)CloseHandle(snap);

        if (!snap_ok) {
            sc_resume_threads(list);
            if (out_err) *out_err = fail_err;
            return false;
        }

        bool busy = false;
        for (size_t i = 0u; i < list->count; ++i) {
            _Alignas(16) CONTEXT ctx;
            memset(&ctx, 0, sizeof(ctx));
            ctx.ContextFlags = CONTEXT_CONTROL;
            if (!GetThreadContext(list->handles[i], &ctx)) {
                DWORD exit_code = 0u;
                if (GetExitCodeThread(list->handles[i], &exit_code) && exit_code != STILL_ACTIVE) {
                    continue;
                }
                busy = true;
                break;
            }
            if (rvi_sc_ip_in_ranges((uintptr_t)ctx.Rip, ranges, range_count)) {
                busy = true;
                break;
            }
        }

        if (!busy) {
            return true;
        }

        sc_resume_threads(list);
        Sleep(1u);
    }

    if (out_err) *out_err = "threads_busy";
    return false;
}

static size_t sc_build_patch_ranges(
    const rvi_sc_layout *layout,
    const uint8_t       *cave,
    size_t               cave_bytes,
    rvi_sc_addr_range   *out_ranges,
    size_t               cap
) {
    size_t n = 0u;
    for (size_t i = 0u; i < RVI_SC_TIMER_COUNT && n < cap; ++i) {
        if (layout->call_sites[i]) {
            uintptr_t s = (uintptr_t)layout->call_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + 5u;
            n++;
        }
    }
    if (layout->div_site && n < cap) {
        uintptr_t s = (uintptr_t)layout->div_site;
        out_ranges[n].start = s;
        out_ranges[n].end = s + 10u;
        n++;
    }
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT && n < cap; ++i) {
        if (layout->eff_ts_sites[i]) {
            uintptr_t s = (uintptr_t)layout->eff_ts_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + (size_t)layout->eff_ts_len[i];
            n++;
        }
    }
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT && n < cap; ++i) {
        if (layout->cam_blend_sites[i]) {
            uintptr_t s = (uintptr_t)layout->cam_blend_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + 8u;
            n++;
        }
    }
    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT && n < cap; ++i) {
        if (layout->div_guard_sites[i]) {
            uintptr_t s = (uintptr_t)layout->div_guard_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + (size_t)layout->div_guard_len[i];
            n++;
        }
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_GATE_COUNT && n < cap; ++i) {
        if (layout->audio_gate_sites[i]) {
            uintptr_t s = (uintptr_t)layout->audio_gate_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + 6u;
            n++;
        }
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_DRAIN_COUNT && n < cap; ++i) {
        if (layout->audio_drain_sites[i]) {
            uintptr_t s = (uintptr_t)layout->audio_drain_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + 7u;
            n++;
        }
    }
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT && n < cap; ++i) {
        if (layout->tid_sites[i]) {
            uintptr_t s = (uintptr_t)layout->tid_sites[i];
            out_ranges[n].start = s;
            out_ranges[n].end = s + (size_t)layout->tid_patch_len[i];
            n++;
        }
    }
    if (cave && cave_bytes > 0u && n < cap) {
        uintptr_t s = (uintptr_t)cave;
        out_ranges[n].start = s;
        out_ranges[n].end = s + cave_bytes;
        n++;
    }
    return n;
}

/* ---- Runtime singleton state ---- */
typedef void     (*PFN_step_timer)(void *t, float raw_dt, float scale, uint8_t bClamp);
typedef void     (*PFN_tid_native)(void *ctx);
typedef uint64_t (*PFN_scr_tmr)(int32_t type);
typedef void     (*PFN_get_thread_id)(uint32_t *out_tid);

static rvi_sc_patch_backup   g_sc_backup;
static rvi_sc_stub_offsets   g_sc_offsets;
static uint8_t              *g_sc_cave = NULL;
static PFN_step_timer        g_sc_orig_step = NULL;
static PFN_tid_native        g_sc_orig_tid_native[RVI_SC_TID_HOOK_COUNT - 1u];
static PFN_scr_tmr           g_sc_orig_scr_tmr = NULL;
static uint32_t              g_sc_tid_hook_mask = 0u;
static bool                  g_sc_ready = false;
static bool                  g_sc_installed = false;
static bool                  g_sc_live_process = false;
static const char           *g_sc_err = "";

static volatile LONG         g_sc_frozen = 0;
static volatile LONG         g_sc_audio_frozen = 0;
static volatile LONG         g_sc_pinned_tid = 0;
static volatile LONG         g_sc_tid_fn_verified = 0;
static volatile LONG         g_sc_tid_hits[RVI_SC_TID_HOOK_COUNT];
static volatile LONG         g_sc_freeze_gen = 0;
static volatile LONG         g_sc_mask = (LONG)RVI_SC_DEFAULT_MASK;
static volatile LONG         g_sc_freeze_fc = 0;
static volatile LONG         g_sc_probe = 0;
static volatile LONG         g_sc_inflight = 0;
static volatile LONG         g_sc_frozen_calls = 0;
static volatile LONG         g_sc_last_tick_fc = 0;
static volatile LONG         g_sc_last_stalled_fc = 0;
static volatile LONG         g_sc_saved_eff_ts_bits = 0x3F800000; /* 1.0f */

/* Dynamic user32 exit-key fallback (zero -luser32 PE import; fail-safe NULL if absent). */
typedef SHORT (WINAPI *PFN_get_async_key_state)(int vKey);
typedef HWND  (WINAPI *PFN_get_foreground_window)(void);
typedef DWORD (WINAPI *PFN_get_window_thread_pid)(HWND hWnd, LPDWORD lpdwProcessId);

static PFN_get_async_key_state   g_sc_get_async_key_state = NULL;
static PFN_get_foreground_window g_sc_get_fg_wnd = NULL;
static PFN_get_window_thread_pid g_sc_get_wnd_tid_pid = NULL;
static volatile LONG             g_sc_user32_ready = 0;
static volatile LONG             g_sc_freeze_vk = (LONG)RVI_SC_DEFAULT_FREEZE_VK;
static volatile LONG             g_sc_panic_vk = (LONG)RVI_SC_DEFAULT_PANIC_VK;
static volatile LONG             g_sc_user_thaw_gen = 0;
static volatile LONG             g_sc_user_thaw_kind = (LONG)RVI_SC_EXIT_NONE;
static volatile LONG             g_sc_emit_stats_pending = 0;
static volatile LONG             g_sc_exit_key_prime_pending = 0;
static rvi_sc_exit_key_state     g_sc_exit_key_state = { false, true, true };

static bool                  g_sc_prev_valid = false;
static uint32_t              g_sc_prev_gt = 0u;
static uint32_t              g_sc_prev_fc = 0u;

void rvi_sc_exit_key_prime(
    rvi_sc_exit_key_state *st,
    bool                   focused,
    uint16_t               freeze_state,
    uint16_t               panic_state
) {
    if (!st) {
        return;
    }
    if (!focused) {
        st->was_focused = false;
        st->prev_freeze_down = true;
        st->prev_panic_down = true;
        return;
    }
    st->was_focused = true;
    st->prev_freeze_down = ((freeze_state & 0x8000u) != 0u);
    st->prev_panic_down = ((panic_state & 0x8000u) != 0u);
}

uint32_t rvi_sc_poll_exit_keys_step(
    rvi_sc_exit_key_state *st,
    bool                   focused,
    uint32_t               freeze_vk,
    uint32_t               panic_vk,
    uint16_t               freeze_state,
    uint16_t               panic_state
) {
    if (!st) {
        return RVI_SC_EXIT_NONE;
    }
    if (!focused) {
        st->was_focused = false;
        st->prev_freeze_down = true;
        st->prev_panic_down = true;
        return RVI_SC_EXIT_NONE;
    }
    bool cur_freeze_down = ((freeze_state & 0x8000u) != 0u);
    bool cur_panic_down = ((panic_state & 0x8000u) != 0u);
    if (!st->was_focused) {
        /* Focus-return frame: prime prev_down and ignore stale bit 0. */
        st->was_focused = true;
        st->prev_freeze_down = cur_freeze_down;
        st->prev_panic_down = cur_panic_down;
        return RVI_SC_EXIT_NONE;
    }
    bool panic_hit = (panic_vk != 0u) &&
        ((!st->prev_panic_down && cur_panic_down) || ((panic_state & 0x0001u) != 0u));
    bool freeze_hit = (freeze_vk != 0u) &&
        ((!st->prev_freeze_down && cur_freeze_down) || ((freeze_state & 0x0001u) != 0u));
    st->prev_freeze_down = cur_freeze_down;
    st->prev_panic_down = cur_panic_down;
    if (panic_hit) {
        return RVI_SC_EXIT_PANIC;
    }
    if (freeze_hit) {
        return RVI_SC_EXIT_FREEZE;
    }
    return RVI_SC_EXIT_NONE;
}

bool rvi_sc_init_user32(void) {
    if (InterlockedCompareExchange(&g_sc_user32_ready, 0, 0) != 0) {
        return true;
    }
    HMODULE hUser32 = GetModuleHandleW(L"user32.dll");
    if (!hUser32) {
        InterlockedExchange(&g_sc_user32_ready, 0);
        return false;
    }
    FARPROC fpKey = GetProcAddress(hUser32, "GetAsyncKeyState");
    FARPROC fpFg  = GetProcAddress(hUser32, "GetForegroundWindow");
    FARPROC fpPid = GetProcAddress(hUser32, "GetWindowThreadProcessId");
    if (!fpKey || !fpFg || !fpPid) {
        InterlockedExchange(&g_sc_user32_ready, 0);
        return false;
    }
    PFN_get_async_key_state pKey = NULL;
    PFN_get_foreground_window pFg = NULL;
    PFN_get_window_thread_pid pPid = NULL;
    memcpy(&pKey, &fpKey, sizeof(pKey));
    memcpy(&pFg, &fpFg, sizeof(pFg));
    memcpy(&pPid, &fpPid, sizeof(pPid));
    g_sc_get_async_key_state = pKey;
    g_sc_get_fg_wnd = pFg;
    g_sc_get_wnd_tid_pid = pPid;
    InterlockedExchange(&g_sc_user32_ready, 1);
    return true;
}

void rvi_sc_set_exit_key_fns_for_test(
    rvi_sc_key_state_fn key_state_fn,
    rvi_sc_fg_wnd_fn    fg_wnd_fn,
    rvi_sc_wnd_pid_fn   wnd_pid_fn
) {
    if (!key_state_fn || !fg_wnd_fn || !wnd_pid_fn) {
        InterlockedExchange(&g_sc_user32_ready, 0);
        g_sc_get_async_key_state = NULL;
        g_sc_get_fg_wnd = NULL;
        g_sc_get_wnd_tid_pid = NULL;
        return;
    }
    PFN_get_async_key_state pKey = NULL;
    PFN_get_foreground_window pFg = NULL;
    PFN_get_window_thread_pid pPid = NULL;
    memcpy(&pKey, &key_state_fn, sizeof(pKey));
    memcpy(&pFg, &fg_wnd_fn, sizeof(pFg));
    memcpy(&pPid, &wnd_pid_fn, sizeof(pPid));
    g_sc_get_async_key_state = pKey;
    g_sc_get_fg_wnd = pFg;
    g_sc_get_wnd_tid_pid = pPid;
    InterlockedExchange(&g_sc_user32_ready, 1);
}

bool rvi_sc_has_user32(void) {
    return InterlockedCompareExchange(&g_sc_user32_ready, 0, 0) != 0;
}

uint32_t rvi_sc_freeze_vk(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_freeze_vk, 0, 0);
}

uint32_t rvi_sc_panic_vk(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_panic_vk, 0, 0);
}

uint32_t rvi_sc_user_thaw_gen(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_user_thaw_gen, 0, 0);
}

uint32_t rvi_sc_user_thaw_kind(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_user_thaw_kind, 0, 0);
}

bool rvi_sc_take_emit_stats_pending(void) {
    return InterlockedExchange(&g_sc_emit_stats_pending, 0) != 0;
}

static uint32_t sc_poll_exit_keys_live(void) {
    if (InterlockedCompareExchange(&g_sc_user32_ready, 0, 0) == 0 ||
        !g_sc_get_async_key_state || !g_sc_get_fg_wnd || !g_sc_get_wnd_tid_pid) {
        return RVI_SC_EXIT_NONE;
    }
    HWND fg = g_sc_get_fg_wnd();
    bool focused = false;
    if (fg != NULL) {
        DWORD pid = 0u;
        (void)g_sc_get_wnd_tid_pid(fg, &pid);
        focused = (pid == GetCurrentProcessId());
    }
    uint32_t freeze_vk = (uint32_t)InterlockedCompareExchange(&g_sc_freeze_vk, 0, 0);
    uint32_t panic_vk = (uint32_t)InterlockedCompareExchange(&g_sc_panic_vk, 0, 0);
    uint16_t freeze_state = (freeze_vk != 0u) ? (uint16_t)g_sc_get_async_key_state((int)freeze_vk) : 0u;
    uint16_t panic_state = (panic_vk != 0u) ? (uint16_t)g_sc_get_async_key_state((int)panic_vk) : 0u;
    if (InterlockedExchange(&g_sc_exit_key_prime_pending, 0) != 0) {
        rvi_sc_exit_key_prime(&g_sc_exit_key_state, focused, freeze_state, panic_state);
        return RVI_SC_EXIT_NONE;
    }
    return rvi_sc_poll_exit_keys_step(
        &g_sc_exit_key_state, focused, freeze_vk, panic_vk, freeze_state, panic_state);
}

static void sc_enter_freeze(void) {
    float saved = 1.0f;
    if (g_sc_layout.eff_ts_ptr) {
        float cur = *(volatile float *)g_sc_layout.eff_ts_ptr;
        saved = rvi_sc_sanitize_saved_eff_ts(cur);
    }
    LONG saved_bits = 0;
    memcpy(&saved_bits, &saved, sizeof(saved_bits));
    InterlockedExchange(&g_sc_saved_eff_ts_bits, saved_bits);
    if (g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER]) {
        const volatile rvi_sc_timer_fields *gt =
            (const volatile rvi_sc_timer_fields *)g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER];
        InterlockedExchange(&g_sc_last_tick_fc, (LONG)gt->frame_count);
    } else {
        InterlockedExchange(&g_sc_last_tick_fc, 0);
    }
    InterlockedExchange(&g_sc_last_stalled_fc, 0);
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        InterlockedExchange(&g_sc_tid_hits[i], 0);
    }
    InterlockedExchange(&g_sc_exit_key_prime_pending, 1);
    InterlockedIncrement(&g_sc_freeze_gen);
    InterlockedExchange(&g_sc_frozen, 1);
    InterlockedExchange(&g_sc_audio_frozen, 1);
    if (g_sc_layout.eff_ts_ptr) {
        *(volatile float *)g_sc_layout.eff_ts_ptr = 0.0f;
    }
}

static bool sc_exit_freeze_ex(uint32_t user_thaw_kind) {
    if (InterlockedExchange(&g_sc_frozen, 0) == 0) {
        return false;
    }
    InterlockedExchange(&g_sc_audio_frozen, 0);
    if (g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER]) {
        const volatile rvi_sc_timer_fields *gt =
            (const volatile rvi_sc_timer_fields *)g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER];
        uint32_t cur_fc = gt->frame_count;
        uint32_t last_fc = (uint32_t)InterlockedCompareExchange(&g_sc_last_tick_fc, 0, 0);
        InterlockedExchange(&g_sc_last_stalled_fc, (LONG)(cur_fc - last_fc));
    }
    LONG saved_bits = InterlockedCompareExchange(&g_sc_saved_eff_ts_bits, 0, 0);
    float saved = 1.0f;
    memcpy(&saved, &saved_bits, sizeof(saved));
    float restore = rvi_sc_clamp_eff_ts(saved);
    if (g_sc_layout.eff_ts_ptr) {
        rvi_sc_restore_eff_ts_cas((volatile int32_t *)g_sc_layout.eff_ts_ptr, restore);
    }
    if (user_thaw_kind != RVI_SC_EXIT_NONE) {
        InterlockedExchange(&g_sc_user_thaw_kind, (LONG)user_thaw_kind);
        InterlockedIncrement(&g_sc_user_thaw_gen);
        InterlockedExchange(&g_sc_emit_stats_pending, 1);
    }
    return true;
}

static void sc_exit_freeze(void) {
    (void)sc_exit_freeze_ex(RVI_SC_EXIT_NONE);
}

static bool sc_try_spoof_native(size_t idx, void *ctx, uintptr_t ret_addr) {
    int32_t frozen = (int32_t)InterlockedCompareExchange(&g_sc_frozen, 0, 0);
    uint32_t pinned = (uint32_t)InterlockedCompareExchange(&g_sc_pinned_tid, 0, 0);
    int32_t tid_ok = (int32_t)InterlockedCompareExchange(&g_sc_tid_fn_verified, 0, 0);
    if (frozen == 0 || pinned == 0u || tid_ok == 0 || ctx == NULL ||
        ret_addr < g_sc_layout.text_start || ret_addr >= g_sc_layout.text_end ||
        *(const int32_t *)((const uint8_t *)ctx + 0x10) < 0 ||
        g_sc_layout.get_thread_id_fn == NULL ||
        g_sc_layout.sys_timer_ms_ptr == NULL) {
        return false;
    }
    PFN_get_thread_id get_tid = NULL;
    memcpy(&get_tid, &g_sc_layout.get_thread_id_fn, sizeof(get_tid));
    uint32_t cur_tid = 0u;
    get_tid(&cur_tid);
    if (!rvi_sc_should_spoof_gt(
            frozen, pinned, cur_tid, ret_addr,
            g_sc_layout.text_start, g_sc_layout.text_end, ctx)) {
        return false;
    }
    void *ret_slot = *(void *const *)((const uint8_t *)ctx + 0x08);
    if (idx == RVI_SC_TH_FT) {
        if (g_sc_layout.sys_dt_ptr == NULL) {
            return false;
        }
        uint32_t sys_dt_bits = *(const volatile uint32_t *)g_sc_layout.sys_dt_ptr;
        *(uint64_t *)ret_slot = (uint64_t)sys_dt_bits;
    } else if (idx == RVI_SC_TH_RWT) {
        uint32_t sys_ms = *(const volatile uint32_t *)g_sc_layout.sys_timer_ms_ptr;
        *(uint64_t *)ret_slot = (uint64_t)(sys_ms / 1000u);
    } else {
        uint32_t sys_ms = *(const volatile uint32_t *)g_sc_layout.sys_timer_ms_ptr;
        *(int64_t *)ret_slot = (int64_t)(int32_t)sys_ms;
    }
    InterlockedIncrement(&g_sc_tid_hits[idx]);
    return true;
}

/* Native detours reached via cave FF 25 jmp so __builtin_return_address(0) is the true caller. */
#define RVI_SC_DEFINE_NATIVE_DETOUR(fn_name, hook_idx)                         \
    __attribute__((noinline))                                                  \
    static void fn_name(void *ctx) {                                           \
        InterlockedIncrement(&g_sc_inflight);                                  \
        uintptr_t ret_addr = (uintptr_t)__builtin_return_address(0);           \
        if (!sc_try_spoof_native((hook_idx), ctx, ret_addr)) {                 \
            PFN_tid_native orig = g_sc_orig_tid_native[(hook_idx)];            \
            if (orig) {                                                        \
                orig(ctx);                                                     \
            }                                                                  \
        }                                                                      \
        InterlockedDecrement(&g_sc_inflight);                                  \
    }

RVI_SC_DEFINE_NATIVE_DETOUR(rvi_sc_get_game_timer_detour, RVI_SC_TH_GT)
RVI_SC_DEFINE_NATIVE_DETOUR(rvi_sc_ns_clipped_detour,     RVI_SC_TH_NS)
RVI_SC_DEFINE_NATIVE_DETOUR(rvi_sc_get_frame_time_detour, RVI_SC_TH_FT)
RVI_SC_DEFINE_NATIVE_DETOUR(rvi_sc_get_real_world_detour, RVI_SC_TH_RWT)
RVI_SC_DEFINE_NATIVE_DETOUR(rvi_sc_net_time_acc_detour,   RVI_SC_TH_NET_ACC)
RVI_SC_DEFINE_NATIVE_DETOUR(rvi_sc_net_time_detour,       RVI_SC_TH_NET)

#undef RVI_SC_DEFINE_NATIVE_DETOUR

/* Detour for SCRIPT::_REGISTER_SCRIPT_TIMER helper (0x05332A70(int type)):
 * returns zero-extended uint32 sys_ms for cases 1,2,4,5,6; passes 3,7,8/other to orig. */
__attribute__((noinline))
static uint64_t rvi_sc_scr_tmr_detour(int32_t type) {
    InterlockedIncrement(&g_sc_inflight);
    uintptr_t ret_addr = (uintptr_t)__builtin_return_address(0);
    if (type == 1 || type == 2 || type == 4 || type == 5 || type == 6) {
        int32_t frozen = (int32_t)InterlockedCompareExchange(&g_sc_frozen, 0, 0);
        uint32_t pinned = (uint32_t)InterlockedCompareExchange(&g_sc_pinned_tid, 0, 0);
        int32_t tid_ok = (int32_t)InterlockedCompareExchange(&g_sc_tid_fn_verified, 0, 0);
        if (frozen != 0 && pinned != 0u && tid_ok != 0 &&
            ret_addr >= g_sc_layout.text_start && ret_addr < g_sc_layout.text_end &&
            g_sc_layout.get_thread_id_fn != NULL &&
            g_sc_layout.sys_timer_ms_ptr != NULL) {
            PFN_get_thread_id get_tid = NULL;
            memcpy(&get_tid, &g_sc_layout.get_thread_id_fn, sizeof(get_tid));
            uint32_t cur_tid = 0u;
            get_tid(&cur_tid);
            if (rvi_sc_should_spoof_scr_tmr(
                    type, frozen, pinned, cur_tid, ret_addr,
                    g_sc_layout.text_start, g_sc_layout.text_end)) {
                uint32_t sys_ms = *(const volatile uint32_t *)g_sc_layout.sys_timer_ms_ptr;
                InterlockedIncrement(&g_sc_tid_hits[RVI_SC_TH_SCR_TMR]);
                InterlockedDecrement(&g_sc_inflight);
                return (uint64_t)sys_ms;
            }
        }
    }
    PFN_scr_tmr orig = g_sc_orig_scr_tmr;
    uint64_t res = orig ? orig(type) : 0u;
    InterlockedDecrement(&g_sc_inflight);
    return res;
}

/* Shared Win64 ABI detour reached via cave step_stub (rcx, xmm1, xmm2, r9b).
 * Zero auto-thaw timeout: Time Stop stays frozen indefinitely until explicit
 * thaw/exit, panic, script reload/error, on_unload, or DLL_PROCESS_DETACH. */
static void rvi_sc_step_timer(void *t, float raw_dt, float scale, uint8_t bClamp) {
    InterlockedIncrement(&g_sc_inflight);
    if (InterlockedCompareExchange(&g_sc_frozen, 0, 0) != 0 && t != NULL) {
        if (g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER] != NULL &&
            t == (void *)g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER]) {
            uint32_t exit_kind = sc_poll_exit_keys_live();
            if (exit_kind != RVI_SC_EXIT_NONE) {
                (void)sc_exit_freeze_ex(exit_kind);
                goto run_orig;
            }
        }
        uint32_t mask = (uint32_t)InterlockedCompareExchange(&g_sc_mask, 0, 0);
        for (size_t i = 0u; i < RVI_SC_TIMER_COUNT; ++i) {
            if (t == (void *)g_sc_layout.timers[i]) {
                if ((mask & (1u << i)) != 0u) {
                    /* Slot 0 (GAME_TIMER) must ALWAYS advance frame_count (+1) so ViceHook
                     * @ 0x0F8A1 never skips script thread 7 ticks. Slots 1..3 honor g_sc_freeze_fc. */
                    bool freeze_fc = (i == RVI_SC_SLOT_GAME_TIMER)
                        ? false
                        : (InterlockedCompareExchange(&g_sc_freeze_fc, 0, 0) != 0);
                    rvi_sc_apply_frozen_timer((rvi_sc_timer_fields *)t, freeze_fc);
                    InterlockedIncrement(&g_sc_frozen_calls);
                    InterlockedDecrement(&g_sc_inflight);
                    return;
                }
                break;
            }
        }
    }
run_orig:
    {
        PFN_step_timer orig = g_sc_orig_step;
        if (orig) {
            orig(t, raw_dt, scale, bClamp);
        }
    }
    InterlockedDecrement(&g_sc_inflight);
}

static uint8_t *sc_alloc_cave_near(uintptr_t lo_va, uintptr_t hi_va, size_t size) {
    const uintptr_t max_dist = 0x7FF00000ull; /* 2 GiB - 1 MiB safety margin */
    uintptr_t min_addr = (hi_va > max_dist) ? (hi_va - max_dist) : 0x10000ull;
    uintptr_t max_addr = (lo_va <= (UINTPTR_MAX - max_dist)) ? (lo_va + max_dist) : (UINTPTR_MAX - size);
    if (min_addr >= max_addr || size == 0u) {
        return NULL;
    }

    SYSTEM_INFO si;
    GetSystemInfo(&si);
    uintptr_t gran = (uintptr_t)si.dwAllocationGranularity;
    if (gran < 4096u) {
        gran = 4096u;
    }

    uintptr_t addr = min_addr;
    MEMORY_BASIC_INFORMATION mbi;
    while (addr < max_addr && VirtualQuery((LPCVOID)addr, &mbi, sizeof(mbi)) == sizeof(mbi)) {
        uintptr_t reg_base = (uintptr_t)mbi.BaseAddress;
        uintptr_t reg_end = reg_base + mbi.RegionSize;
        if (reg_end <= addr) {
            break;
        }
        if (mbi.State == MEM_FREE && mbi.RegionSize >= size) {
            uintptr_t cand = (reg_base < min_addr) ? min_addr : reg_base;
            cand = (cand + gran - 1u) & ~(gran - 1u);
            if (cand >= reg_base && cand + size <= reg_end && cand + size <= max_addr) {
                void *mem = VirtualAlloc((LPVOID)cand, size, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
                if (mem) {
                    return (uint8_t *)mem;
                }
            }
        }
        addr = reg_end;
    }
    return NULL;
}

static bool sc_read_pe_meta_safe(
    const uint8_t *base,
    size_t         max_len,
    uint32_t      *out_ts,
    uint32_t      *out_soi
) {
    if (out_ts) *out_ts = 0u;
    if (out_soi) *out_soi = 0u;
    if (!base || max_len < 0x1000u) {
        return false;
    }
    MEMORY_BASIC_INFORMATION mbi;
    memset(&mbi, 0, sizeof(mbi));
    if (VirtualQuery((LPCVOID)base, &mbi, sizeof(mbi)) != sizeof(mbi)) {
        return false;
    }
    if (mbi.State != MEM_COMMIT || (mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS)) != 0u) {
        return false;
    }
    uintptr_t reg_base = (uintptr_t)mbi.BaseAddress;
    uintptr_t base_va = (uintptr_t)base;
    if (base_va < reg_base || base_va - reg_base >= mbi.RegionSize) {
        return false;
    }
    size_t hdr_avail = mbi.RegionSize - (size_t)(base_va - reg_base);
    if (hdr_avail > max_len) {
        hdr_avail = max_len;
    }
    if (hdr_avail < 0x1000u || base[0] != 'M' || base[1] != 'Z') {
        return false;
    }
    uint32_t e_lfanew = sc_rd_u32(base + 0x3Cu);
    if (!sc_range_ok(hdr_avail, (size_t)e_lfanew, 4u + 20u + 60u)) {
        return false;
    }
    const uint8_t *nt = base + e_lfanew;
    if (nt[0] != 'P' || nt[1] != 'E' || nt[2] != 0 || nt[3] != 0) {
        return false;
    }
    uint16_t opt_size = sc_rd_u16(nt + 4u + 16u);
    if (opt_size < 60u || !sc_range_ok(hdr_avail, (size_t)e_lfanew + 24u, (size_t)opt_size)) {
        return false;
    }
    const uint8_t *opt = nt + 24u;
    if (sc_rd_u16(opt + 0u) != 0x020Bu) {
        return false;
    }
    if (out_ts) *out_ts = sc_rd_u32(nt + 4u + 4u);
    if (out_soi) *out_soi = sc_rd_u32(opt + 56u);
    return true;
}

static size_t sc_measure_module_span(const uint8_t *base) {
    if (!base) {
        return 0u;
    }
    const size_t max_span = 0x20000000u; /* 512 MiB safety cap */
    uintptr_t cur = (uintptr_t)base;
    size_t total = 0u;
    MEMORY_BASIC_INFORMATION mbi;
    while (total < max_span) {
        memset(&mbi, 0, sizeof(mbi));
        if (VirtualQuery((LPCVOID)cur, &mbi, sizeof(mbi)) != sizeof(mbi)) {
            break;
        }
        if ((uintptr_t)mbi.AllocationBase != (uintptr_t)base || mbi.State == MEM_FREE) {
            break;
        }
        if (mbi.RegionSize == 0u || mbi.RegionSize > max_span - total) {
            total = max_span;
            break;
        }
        total += mbi.RegionSize;
        if (UINTPTR_MAX - cur < mbi.RegionSize) {
            break;
        }
        cur += mbi.RegionSize;
    }
    return total;
}

static void sc_record_mod_diag(
    const uint8_t *base,
    size_t         mod_size,
    uint32_t       pe_ts,
    uint32_t       pe_soi,
    const char    *source,
    const char    *verify_err
) {
    g_sc_mod_diag.base = (uintptr_t)base;
    g_sc_mod_diag.mod_size = mod_size;
    g_sc_mod_diag.pe_timestamp = pe_ts;
    g_sc_mod_diag.pe_size_of_image = pe_soi;
    g_sc_mod_diag.source = source ? source : "none";
    g_sc_mod_diag.launcher = rvi_sc_classify_launcher(pe_soi, mod_size);
    g_sc_mod_diag.drain_mode = rvi_sc_audio_drain_mode_str();
    g_sc_mod_diag.verify_err = verify_err ? verify_err : "";
}

static uint8_t *sc_find_game_module(size_t *out_size, const char **out_source) {
    if (out_size) *out_size = 0u;
    if (out_source) *out_source = "none";
    sc_record_mod_diag(NULL, 0u, 0u, 0u, "none", "game_module_not_found");

    const uint8_t *best_base = NULL;
    size_t best_size = 0u;
    uint32_t best_ts = 0u;
    uint32_t best_soi = 0u;
    const char *best_src = "none";
    const char *best_err = "game_module_not_found";

    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, GetCurrentProcessId());
    if (snap != INVALID_HANDLE_VALUE) {
        MODULEENTRY32W me;
        me.dwSize = sizeof(me);
        if (Module32FirstW(snap, &me)) {
            do {
                const uint8_t *cand = (const uint8_t *)me.modBaseAddr;
                size_t csize = (size_t)me.modBaseSize;
                if (csize >= (size_t)RVI_SC_EXPECTED_IMAGE_SIZE) {
                    uint32_t ts = 0u, soi = 0u;
                    bool hdr_ok = sc_read_pe_meta_safe(cand, csize, &ts, &soi);
                    const char *err = NULL;
                    if (hdr_ok && rvi_sc_verify_pe(cand, csize, &err)) {
                        CloseHandle(snap);
                        sc_record_mod_diag(cand, csize, ts, soi, "toolhelp", "");
                        if (out_size) *out_size = csize;
                        if (out_source) *out_source = "toolhelp";
                        return (uint8_t *)me.modBaseAddr;
                    }
                    if (csize > best_size) {
                        best_base = cand;
                        best_size = csize;
                        best_ts = ts;
                        best_soi = soi;
                        best_src = "toolhelp";
                        best_err = hdr_ok ? (err ? err : "pe_mismatch") : "pe_unreadable";
                    }
                } else if (csize >= 0x06000000u && csize > best_size) {
                    uint32_t ts = 0u, soi = 0u;
                    bool hdr_ok = sc_read_pe_meta_safe(cand, csize, &ts, &soi);
                    best_base = cand;
                    best_size = csize;
                    best_ts = ts;
                    best_soi = soi;
                    best_src = "toolhelp";
                    best_err = hdr_ok ? "pe_size_mismatch" : "pe_unreadable";
                }
            } while (Module32NextW(snap, &me));
        }
        CloseHandle(snap);
    }

    /* Fallback: inspect main executable module via GetModuleHandleW(NULL) + VirtualQuery span. */
    HMODULE hMain = GetModuleHandleW(NULL);
    if (hMain != NULL) {
        const uint8_t *cand = (const uint8_t *)hMain;
        size_t span = sc_measure_module_span(cand);
        uint32_t ts = 0u, soi = 0u;
        bool hdr_ok = sc_read_pe_meta_safe(cand, span, &ts, &soi);
        const char *err = NULL;
        if (hdr_ok && span >= (size_t)RVI_SC_EXPECTED_IMAGE_SIZE && rvi_sc_verify_pe(cand, span, &err)) {
            sc_record_mod_diag(cand, span, ts, soi, "main_module", "");
            if (out_size) *out_size = span;
            if (out_source) *out_source = "main_module";
            return (uint8_t *)hMain;
        }
        if (span > best_size || best_base == NULL) {
            best_base = cand;
            best_size = span;
            best_ts = ts;
            best_soi = soi;
            best_src = "main_module";
            best_err = hdr_ok ? (err ? err : "pe_size_mismatch") : "pe_unreadable";
        }
    }

    if (best_base != NULL) {
        sc_record_mod_diag(best_base, best_size, best_ts, best_soi, best_src, best_err);
    }
    return NULL;
}

static bool sc_init_at_internal(uint8_t *base, size_t image_size, bool live_process, const char *source) {
    if (g_sc_installed) {
        return true;
    }
    memset(&g_sc_layout, 0, sizeof(g_sc_layout));
    memset(&g_sc_backup, 0, sizeof(g_sc_backup));
    memset(&g_sc_offsets, 0, sizeof(g_sc_offsets));
    g_sc_orig_step = NULL;
    memset(g_sc_orig_tid_native, 0, sizeof(g_sc_orig_tid_native));
    g_sc_orig_scr_tmr = NULL;
    g_sc_tid_hook_mask = 0u;
    g_sc_ready = false;
    g_sc_installed = false;
    g_sc_live_process = false;
    g_sc_err = "";
    InterlockedExchange(&g_sc_saved_eff_ts_bits, 0x3F800000);
    g_sc_prev_valid = false;
    g_sc_prev_gt = 0u;
    g_sc_prev_fc = 0u;
    InterlockedExchange(&g_sc_frozen, 0);
    InterlockedExchange(&g_sc_audio_frozen, 0);
    InterlockedExchange(&g_sc_pinned_tid, 0);
    InterlockedExchange(&g_sc_tid_fn_verified, 0);
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        InterlockedExchange(&g_sc_tid_hits[i], 0);
    }
    InterlockedExchange(&g_sc_freeze_gen, 0);
    InterlockedExchange(&g_sc_mask, (LONG)RVI_SC_DEFAULT_MASK);
    InterlockedExchange(&g_sc_freeze_fc, 0);
    InterlockedExchange(&g_sc_probe, 0);
    InterlockedExchange(&g_sc_frozen_calls, 0);
    InterlockedExchange(&g_sc_last_tick_fc, 0);
    InterlockedExchange(&g_sc_last_stalled_fc, 0);
    InterlockedExchange(&g_sc_freeze_vk, (LONG)RVI_SC_DEFAULT_FREEZE_VK);
    InterlockedExchange(&g_sc_panic_vk, (LONG)RVI_SC_DEFAULT_PANIC_VK);
    InterlockedExchange(&g_sc_user_thaw_gen, 0);
    InterlockedExchange(&g_sc_user_thaw_kind, (LONG)RVI_SC_EXIT_NONE);
    InterlockedExchange(&g_sc_emit_stats_pending, 0);
    InterlockedExchange(&g_sc_exit_key_prime_pending, 0);
    g_sc_exit_key_state.was_focused = false;
    g_sc_exit_key_state.prev_freeze_down = true;
    g_sc_exit_key_state.prev_panic_down = true;

    const char *err = NULL;
    if (!rvi_sc_verify_pe_and_sites(base, image_size, &g_sc_layout, &err)) {
        uint32_t ts = 0u, soi = 0u;
        (void)sc_read_pe_meta_safe(base, image_size, &ts, &soi);
        g_sc_err = err ? err : "verify_failed";
        sc_record_mod_diag(base, image_size, ts, soi, source, g_sc_err);
        return false;
    }
    {
        uint32_t ts = 0u, soi = 0u;
        (void)sc_read_pe_meta_safe(base, image_size, &ts, &soi);
        sc_record_mod_diag(base, image_size, ts, soi, source, "");
    }

    uintptr_t lo_va = (uintptr_t)g_sc_layout.div_site;
    uintptr_t hi_va = lo_va;
    for (size_t i = 0u; i < RVI_SC_TIMER_COUNT; ++i) {
        uintptr_t va = (uintptr_t)g_sc_layout.call_sites[i];
        if (va < lo_va) lo_va = va;
        if (va > hi_va) hi_va = va;
    }
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT; ++i) {
        uintptr_t va = (uintptr_t)g_sc_layout.eff_ts_sites[i];
        if (va < lo_va) lo_va = va;
        if (va > hi_va) hi_va = va;
    }
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT; ++i) {
        uintptr_t va = (uintptr_t)g_sc_layout.cam_blend_sites[i];
        if (va < lo_va) lo_va = va;
        if (va > hi_va) hi_va = va;
    }
    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT; ++i) {
        uintptr_t va = (uintptr_t)g_sc_layout.div_guard_sites[i];
        if (va < lo_va) lo_va = va;
        if (va > hi_va) hi_va = va;
        if (SC_DIV_GUARD_SPECS[i].tail_kind != RVI_SC_TAIL_RAW) {
            uintptr_t tva = (uintptr_t)(g_sc_layout.base + SC_DIV_GUARD_SPECS[i].tail_tgt_rva);
            if (tva < lo_va) lo_va = tva;
            if (tva > hi_va) hi_va = tva;
        }
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_GATE_COUNT; ++i) {
        uintptr_t va = (uintptr_t)g_sc_layout.audio_gate_sites[i];
        if (va < lo_va) lo_va = va;
        if (va > hi_va) hi_va = va;
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_DRAIN_COUNT; ++i) {
        if (g_sc_layout.audio_drain_sites[i] != NULL) {
            uintptr_t va = (uintptr_t)g_sc_layout.audio_drain_sites[i];
            uintptr_t sva = (uintptr_t)(g_sc_layout.base + SC_AUDIO_DRAIN_SPECS[i].skip_rva);
            if (va < lo_va) lo_va = va;
            if (va > hi_va) hi_va = va;
            if (sva < lo_va) lo_va = sva;
            if (sva > hi_va) hi_va = sva;
        }
    }
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        if (g_sc_layout.tid_sites[i] != NULL) {
            uintptr_t va = (uintptr_t)g_sc_layout.tid_sites[i];
            if (va < lo_va) lo_va = va;
            if (va > hi_va) hi_va = va;
        }
    }

    uint8_t *cave = sc_alloc_cave_near(lo_va, hi_va, RVI_SC_CAVE_SIZE);
    if (!cave) {
        g_sc_err = "cave_alloc_failed";
        return false;
    }

    const uintptr_t tid_detour_vas[RVI_SC_TID_HOOK_COUNT] = {
        (uintptr_t)&rvi_sc_get_game_timer_detour,
        (uintptr_t)&rvi_sc_ns_clipped_detour,
        (uintptr_t)&rvi_sc_get_frame_time_detour,
        (uintptr_t)&rvi_sc_get_real_world_detour,
        (uintptr_t)&rvi_sc_net_time_acc_detour,
        (uintptr_t)&rvi_sc_net_time_detour,
        (uintptr_t)&rvi_sc_scr_tmr_detour
    };

    if (!rvi_sc_encode_stubs(
            cave,
            RVI_SC_CAVE_SIZE,
            (uintptr_t)cave,
            &g_sc_layout,
            (uintptr_t)&rvi_sc_step_timer,
            tid_detour_vas,
            (const volatile int32_t *)&g_sc_frozen,
            (const volatile int32_t *)&g_sc_audio_frozen,
            &g_sc_offsets,
            &g_sc_backup,
            &err)) {
        (void)VirtualFree(cave, 0u, MEM_RELEASE);
        g_sc_err = err ? err : "encode_failed";
        return false;
    }

    DWORD old_prot = 0u;
    if (!VirtualProtect(cave, RVI_SC_CAVE_SIZE, PAGE_EXECUTE_READ, &old_prot)) {
        (void)VirtualFree(cave, 0u, MEM_RELEASE);
        g_sc_err = "cave_protect_failed";
        return false;
    }
    (void)FlushInstructionCache(GetCurrentProcess(), cave, RVI_SC_CAVE_SIZE);

    memcpy(&g_sc_orig_step, &g_sc_layout.step_timer_fn, sizeof(g_sc_orig_step));
    uint32_t tid_hook_mask = 0u;
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        if (g_sc_layout.tid_sites[i] != NULL) {
            uint8_t *orig_ptr = cave + g_sc_offsets.tid_orig_off[i];
            if (i == RVI_SC_TH_SCR_TMR) {
                memcpy(&g_sc_orig_scr_tmr, &orig_ptr, sizeof(g_sc_orig_scr_tmr));
            } else {
                memcpy(&g_sc_orig_tid_native[i], &orig_ptr, sizeof(g_sc_orig_tid_native[i]));
            }
            tid_hook_mask |= (1u << i);
        }
    }
    g_sc_cave = cave;

    bool suspended = false;
    if (live_process) {
        rvi_sc_addr_range ranges[RVI_SC_TIMER_COUNT + 1u + RVI_SC_EFF_TS_WRITER_COUNT +
                                 RVI_SC_CAM_BLEND_COUNT + RVI_SC_DIV_GUARD_COUNT +
                                 RVI_SC_AUDIO_GATE_COUNT + RVI_SC_AUDIO_DRAIN_COUNT +
                                 RVI_SC_TID_HOOK_COUNT];
        size_t n_ranges = sc_build_patch_ranges(&g_sc_layout, NULL, 0u, ranges, sizeof(ranges) / sizeof(ranges[0]));
        const char *susp_err = NULL;
        if (!sc_suspend_other_threads(&g_sc_threads, ranges, n_ranges, &susp_err)) {
            g_sc_orig_step = NULL;
            memset(g_sc_orig_tid_native, 0, sizeof(g_sc_orig_tid_native));
            g_sc_orig_scr_tmr = NULL;
            g_sc_cave = NULL;
            (void)VirtualFree(cave, 0u, MEM_RELEASE);
            g_sc_err = susp_err ? susp_err : "init_threads_busy";
            return false;
        }
        suspended = true;
    }

    size_t calls_done = 0u;
    bool div_done = false;
    size_t eff_done = 0u;
    size_t cam_done = 0u;
    size_t dg_done = 0u;
    size_t audio_done = 0u;
    size_t audio_drain_done = 0u;
    uint32_t tid_done_mask = 0u;

    for (size_t i = 0u; i < RVI_SC_TIMER_COUNT; ++i) {
        if (!sc_patch_write(g_sc_layout.call_sites[i], g_sc_backup.call_patched[i], 5u)) {
            g_sc_err = "patch_call_failed";
            goto rollback;
        }
        calls_done++;
    }
    if (!sc_patch_write(g_sc_layout.div_site, g_sc_backup.div_patched, 10u)) {
        g_sc_err = "patch_div_failed";
        goto rollback;
    }
    div_done = true;
    for (size_t i = 0u; i < RVI_SC_EFF_TS_WRITER_COUNT; ++i) {
        if (!sc_patch_write(
                g_sc_layout.eff_ts_sites[i],
                g_sc_backup.eff_ts_patched[i],
                (size_t)g_sc_backup.eff_ts_len[i])) {
            g_sc_err = "patch_eff_ts_failed";
            goto rollback;
        }
        eff_done++;
    }
    for (size_t i = 0u; i < RVI_SC_CAM_BLEND_COUNT; ++i) {
        if (!sc_patch_write(
                g_sc_layout.cam_blend_sites[i],
                g_sc_backup.cam_blend_patched[i],
                8u)) {
            g_sc_err = "patch_cam_blend_failed";
            goto rollback;
        }
        cam_done++;
    }
    for (size_t i = 0u; i < RVI_SC_DIV_GUARD_COUNT; ++i) {
        if (!sc_patch_write(
                g_sc_layout.div_guard_sites[i],
                g_sc_backup.div_guard_patched[i],
                (size_t)g_sc_backup.div_guard_len[i])) {
            g_sc_err = "patch_div_guard_failed";
            goto rollback;
        }
        dg_done++;
    }
    for (size_t i = 0u; i < RVI_SC_AUDIO_GATE_COUNT; ++i) {
        if (!sc_patch_write(
                g_sc_layout.audio_gate_sites[i],
                g_sc_backup.audio_gate_patched[i],
                6u)) {
            g_sc_err = "patch_audio_gate_failed";
            goto rollback;
        }
        audio_done++;
    }
    if (g_sc_layout.audio_drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL) {
        for (size_t i = 0u; i < RVI_SC_AUDIO_DRAIN_COUNT; ++i) {
            if (!sc_patch_write(
                    g_sc_layout.audio_drain_sites[i],
                    g_sc_backup.audio_drain_patched[i],
                    7u)) {
                g_sc_err = "patch_audio_drain_failed";
                goto rollback;
            }
            audio_drain_done++;
        }
    }
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        if (g_sc_layout.tid_sites[i] != NULL) {
            if (!sc_patch_write(
                    g_sc_layout.tid_sites[i],
                    g_sc_backup.tid_patched[i],
                    (size_t)g_sc_backup.tid_len[i])) {
                g_sc_err = "patch_tid_failed";
                goto rollback;
            }
            tid_done_mask |= (1u << i);
        }
    }

    if (suspended) {
        sc_resume_threads(&g_sc_threads);
    }
    g_sc_tid_hook_mask = tid_hook_mask;
    g_sc_live_process = live_process;
    g_sc_ready = true;
    g_sc_installed = true;
    g_sc_err = "";
    return true;

rollback:
    {
        bool all_restored = rvi_sc_restore_patched_sites(
            &g_sc_layout, &g_sc_backup, calls_done, div_done, eff_done, cam_done, dg_done, audio_done, audio_drain_done, tid_done_mask);
        if (suspended) {
            sc_resume_threads(&g_sc_threads);
        }
        g_sc_orig_step = NULL;
        memset(g_sc_orig_tid_native, 0, sizeof(g_sc_orig_tid_native));
        g_sc_orig_scr_tmr = NULL;
        g_sc_tid_hook_mask = 0u;
        g_sc_cave = NULL;
        /* Intentionally pin/leak cave on failed rollback so no unrestored site jumps into freed memory. */
        if (all_restored) {
            (void)VirtualFree(cave, 0u, MEM_RELEASE);
        }
    }
    return false;
}

bool rvi_sc_init_at_ex(uint8_t *base, size_t image_size, bool live_process) {
    return sc_init_at_internal(base, image_size, live_process, "init_at");
}

bool rvi_sc_init_at(uint8_t *base, size_t image_size) {
    return sc_init_at_internal(base, image_size, false, "init_at");
}

bool rvi_sc_init(void) {
    if (g_sc_installed) {
        return true;
    }
    size_t img_size = 0u;
    const char *source = "none";
    sc_clear_diags();
    uint8_t *base = sc_find_game_module(&img_size, &source);
    if (!base) {
        g_sc_ready = false;
        g_sc_installed = false;
        g_sc_err = "game_module_not_found";
        return false;
    }
    return sc_init_at_internal(base, img_size, true, source);
}

bool rvi_sc_apply_cmd(const rvi_sc_cmd *cmd, bool *out_emit_now) {
    if (out_emit_now) *out_emit_now = false;
    if (!cmd) {
        return false;
    }
    bool changed = false;
    if (cmd->has_mask) {
        LONG next_mask = (LONG)(cmd->mask & RVI_SC_MASK_ALL);
        if (InterlockedExchange(&g_sc_mask, next_mask) != next_mask) {
            changed = true;
        }
    }
    if (cmd->has_freeze_fc) {
        LONG next_fc = cmd->freeze_fc ? 1 : 0;
        if (InterlockedExchange(&g_sc_freeze_fc, next_fc) != next_fc) {
            changed = true;
        }
    }
    if (cmd->has_probe) {
        LONG next_probe = cmd->probe ? 1 : 0;
        if (InterlockedExchange(&g_sc_probe, next_probe) != next_probe) {
            changed = true;
        }
    }
    if (cmd->has_freeze_vk && cmd->freeze_vk <= 254u) {
        LONG next_vk = (LONG)cmd->freeze_vk;
        if (InterlockedExchange(&g_sc_freeze_vk, next_vk) != next_vk) {
            InterlockedExchange(&g_sc_exit_key_prime_pending, 1);
            changed = true;
        }
    }
    if (cmd->has_panic_vk && cmd->panic_vk <= 254u) {
        LONG next_vk = (LONG)cmd->panic_vk;
        if (InterlockedExchange(&g_sc_panic_vk, next_vk) != next_vk) {
            InterlockedExchange(&g_sc_exit_key_prime_pending, 1);
            changed = true;
        }
    }

    if (cmd->has_active) {
        bool was_active = (InterlockedCompareExchange(&g_sc_frozen, 0, 0) != 0);
        if (cmd->active) {
            if (!g_sc_installed) {
                if (out_emit_now) *out_emit_now = true;
                return false;
            }
            if (!was_active) {
                sc_enter_freeze();
                changed = true;
            }
        } else {
            if (was_active) {
                sc_exit_freeze();
                changed = true;
            }
        }
    }

    if (out_emit_now && (changed || cmd->query)) {
        *out_emit_now = true;
    }
    return true;
}

void rvi_sc_tick(void) {
    if (!g_sc_installed) {
        return;
    }
    if (InterlockedCompareExchange(&g_sc_frozen, 0, 0) != 0 &&
        g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER]) {
        const volatile rvi_sc_timer_fields *gt =
            (const volatile rvi_sc_timer_fields *)g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER];
        InterlockedExchange(&g_sc_last_tick_fc, (LONG)gt->frame_count);
    }
}

void rvi_sc_get_stats(rvi_sc_stats *out) {
    if (!out) {
        return;
    }
    memset(out, 0, sizeof(*out));
    out->ready = g_sc_ready;
    out->installed = g_sc_installed;
    out->active = (InterlockedCompareExchange(&g_sc_frozen, 0, 0) != 0);
    out->err = g_sc_err ? g_sc_err : "";
    out->mask = (uint32_t)InterlockedCompareExchange(&g_sc_mask, 0, 0) & RVI_SC_MASK_ALL;
    out->freeze_fc = (InterlockedCompareExchange(&g_sc_freeze_fc, 0, 0) != 0);
    out->frozen_calls = (uint32_t)InterlockedCompareExchange(&g_sc_frozen_calls, 0, 0);
    out->stalled_fc = (uint32_t)InterlockedCompareExchange(&g_sc_last_stalled_fc, 0, 0);
    out->user_thaw_gen = (uint32_t)InterlockedCompareExchange(&g_sc_user_thaw_gen, 0, 0);
    out->user_thaw_kind = (uint32_t)InterlockedCompareExchange(&g_sc_user_thaw_kind, 0, 0);

    if (g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER]) {
        const volatile rvi_sc_timer_fields *gt =
            (const volatile rvi_sc_timer_fields *)g_sc_layout.timers[RVI_SC_SLOT_GAME_TIMER];
        uint32_t cur_gt = gt->ms;
        uint32_t cur_fc = gt->frame_count;
        out->gt = cur_gt;
        out->fc = cur_fc;
        if (out->active) {
            uint32_t last_fc = (uint32_t)InterlockedCompareExchange(&g_sc_last_tick_fc, 0, 0);
            out->stalled_fc = cur_fc - last_fc;
        }
        if (g_sc_prev_valid) {
            out->dgt = cur_gt - g_sc_prev_gt;
            out->dfc = cur_fc - g_sc_prev_fc;
        }
        g_sc_prev_gt = cur_gt;
        g_sc_prev_fc = cur_fc;
        g_sc_prev_valid = true;
    }
    if (g_sc_layout.eff_ts_ptr) {
        out->eff_ts = *(const volatile float *)g_sc_layout.eff_ts_ptr;
    }
    if (g_sc_layout.cam_dt_ptr) {
        out->cam_dt = *(const volatile float *)g_sc_layout.cam_dt_ptr;
    }
    if (g_sc_layout.sys_dt_ptr) {
        out->sys_dt = *(const volatile float *)g_sc_layout.sys_dt_ptr;
    }
    if (g_sc_layout.e0_ptr) {
        out->e0 = (*(const volatile uint8_t *)g_sc_layout.e0_ptr != 0u);
    }
    if (g_sc_layout.e1_ptr) {
        out->e1 = (*(const volatile uint8_t *)g_sc_layout.e1_ptr != 0u);
    }
    if (g_sc_layout.sys_pause_ptr) {
        out->sys_pause = *(const volatile uint32_t *)g_sc_layout.sys_pause_ptr;
    }
}

bool rvi_sc_is_installed(void) {
    return g_sc_installed;
}

bool rvi_sc_is_active(void) {
    return InterlockedCompareExchange(&g_sc_frozen, 0, 0) != 0;
}

bool rvi_sc_is_audio_frozen(void) {
    return InterlockedCompareExchange(&g_sc_audio_frozen, 0, 0) != 0;
}

bool rvi_sc_is_probe(void) {
    return InterlockedCompareExchange(&g_sc_probe, 0, 0) != 0;
}

bool rvi_sc_has_gt_tid(void) {
    return g_sc_installed &&
           g_sc_layout.tid_sites[RVI_SC_TH_GT] != NULL &&
           g_sc_layout.get_thread_id_fn != NULL;
}

bool rvi_sc_has_any_tid_hook(void) {
    return g_sc_installed && g_sc_tid_hook_mask != 0u && g_sc_layout.get_thread_id_fn != NULL;
}

uint32_t rvi_sc_tid_hook_mask(void) {
    return g_sc_installed ? g_sc_tid_hook_mask : 0u;
}

uint32_t rvi_sc_installed_site_count(void) {
    if (!g_sc_installed) {
        return 0u;
    }
    uint32_t extra = 0u;
    uint32_t m = g_sc_tid_hook_mask;
    while (m != 0u) {
        extra += (m & 1u);
        m >>= 1u;
    }
    uint32_t core = (g_sc_layout.audio_drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL)
        ? RVI_SC_CORE_SITE_COUNT
        : RVI_SC_RING_CORE_SITE_COUNT;
    return core + extra;
}

void rvi_sc_get_tid_hits(uint32_t out_hits[RVI_SC_TID_HOOK_COUNT]) {
    if (!out_hits) {
        return;
    }
    for (size_t i = 0u; i < RVI_SC_TID_HOOK_COUNT; ++i) {
        out_hits[i] = (uint32_t)InterlockedCompareExchange(&g_sc_tid_hits[i], 0, 0);
    }
}

uint32_t rvi_sc_freeze_gen(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_freeze_gen, 0, 0);
}

const char *rvi_sc_tid_hook_name(uint32_t idx) {
    if (idx >= RVI_SC_TID_HOOK_COUNT) {
        return "";
    }
    return SC_TID_SPECS[idx].name;
}

uint32_t rvi_sc_tid_hook_rva(uint32_t idx) {
    if (idx >= RVI_SC_TID_HOOK_COUNT) {
        return 0u;
    }
    return SC_TID_SPECS[idx].rva;
}

const char *rvi_sc_tid_site_skip_reason(uint32_t idx) {
    if (idx >= RVI_SC_TID_HOOK_COUNT) {
        return "";
    }
    return g_sc_tid_skip_reason[idx];
}

const char *rvi_sc_tid_site_dump_hex(uint32_t idx) {
    if (idx >= RVI_SC_TID_HOOK_COUNT) {
        return "";
    }
    return g_sc_tid_dump_hex[idx];
}

const char *rvi_sc_gt_tid_mode_str(void) {
    switch (g_sc_layout.gt_tid_mode) {
        case RVI_SC_GT_MODE_DISK:      return "disk";
        case RVI_SC_GT_MODE_TEB_TLS:   return "teb_tls";
        case RVI_SC_GT_MODE_CALL_HOOK: return "call_nop4";
        default:                       return "skipped";
    }
}

const char *rvi_sc_audio_drain_mode_str(void) {
    switch (g_sc_layout.audio_drain_mode) {
        case RVI_SC_AUDIO_DRAIN_RETAIL:  return "retail_2slot";
        case RVI_SC_AUDIO_DRAIN_MIX_INC: return "mix_inc";
        default:                         return "skipped";
    }
}

void rvi_sc_get_module_diag(rvi_sc_module_diag *out) {
    if (!out) {
        return;
    }
    *out = g_sc_mod_diag;
    out->drain_mode = rvi_sc_audio_drain_mode_str();
}

uint32_t rvi_sc_gt_tid_tls_slot(void) {
    return (g_sc_layout.gt_tid_mode == (uint8_t)RVI_SC_GT_MODE_TEB_TLS) ? g_sc_layout.gt_tid_tls_slot : 0u;
}

const char *rvi_sc_gt_tid_skip_reason(void) {
    return g_sc_tid_skip_reason[RVI_SC_TH_GT];
}

const char *rvi_sc_gt_tid_dump_hex(void) {
    return g_sc_tid_dump_hex[RVI_SC_TH_GT];
}

const char *rvi_sc_gt_tid_target_dump_hex(void) {
    return g_sc_gt_tid_target_dump_hex;
}

uint32_t rvi_sc_last_err_rva(void) {
    return g_sc_last_err_rva;
}

const char *rvi_sc_last_err_hex(void) {
    return g_sc_last_err_hex;
}

bool rvi_sc_verify_tid_fn(uint32_t expected_native_tid, uint32_t *out_got_tid) {
    if (out_got_tid) *out_got_tid = 0u;
    if (expected_native_tid == 0u) {
        InterlockedExchange(&g_sc_tid_fn_verified, 0);
        return false;
    }
    InterlockedIncrement(&g_sc_inflight);
    if (!g_sc_installed || g_sc_tid_hook_mask == 0u || !g_sc_layout.get_thread_id_fn) {
        InterlockedExchange(&g_sc_tid_fn_verified, 0);
        InterlockedDecrement(&g_sc_inflight);
        return false;
    }
    PFN_get_thread_id get_tid = NULL;
    memcpy(&get_tid, &g_sc_layout.get_thread_id_fn, sizeof(get_tid));
    uint32_t cur_tid = 0u;
    get_tid(&cur_tid);
    InterlockedDecrement(&g_sc_inflight);
    if (out_got_tid) *out_got_tid = cur_tid;
    if (cur_tid == expected_native_tid && cur_tid != 0u) {
        InterlockedExchange(&g_sc_tid_fn_verified, 1);
        return true;
    }
    InterlockedExchange(&g_sc_tid_fn_verified, 0);
    return false;
}

bool rvi_sc_is_tid_fn_verified(void) {
    return InterlockedCompareExchange(&g_sc_tid_fn_verified, 0, 0) != 0;
}

void rvi_sc_set_pinned_tid(uint32_t tid) {
    if (tid == 0u) {
        return;
    }
    InterlockedExchange(&g_sc_pinned_tid, (LONG)tid);
}

uint32_t rvi_sc_get_pinned_tid(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_pinned_tid, 0, 0);
}

uint32_t rvi_sc_last_stalled_fc(void) {
    return (uint32_t)InterlockedCompareExchange(&g_sc_last_stalled_fc, 0, 0);
}

const char *rvi_sc_last_err(void) {
    return g_sc_err ? g_sc_err : "";
}

void rvi_sc_detach_safe(void) {
    /* Loader-lock safe path for DllMain(DLL_PROCESS_DETACH):
     * NO CreateToolhelp32Snapshot, NO SuspendThread, NO Sleep, NO VirtualProtect/VirtualFree. */
    InterlockedExchange(&g_sc_tid_fn_verified, 0);
    bool was_active = (InterlockedCompareExchange(&g_sc_frozen, 0, 0) != 0);
    if (was_active) {
        sc_exit_freeze();
    } else {
        InterlockedExchange(&g_sc_audio_frozen, 0);
        InterlockedExchange(&g_sc_frozen, 0);
    }
}

bool rvi_sc_uninstall(bool process_exit) {
    rvi_sc_detach_safe();
    InterlockedExchange(&g_sc_user_thaw_kind, (LONG)RVI_SC_EXIT_NONE);
    InterlockedExchange(&g_sc_emit_stats_pending, 0);
    InterlockedExchange(&g_sc_exit_key_prime_pending, 0);
    g_sc_exit_key_state.was_focused = false;
    g_sc_exit_key_state.prev_freeze_down = true;
    g_sc_exit_key_state.prev_panic_down = true;

    if (!g_sc_installed && g_sc_cave == NULL) {
        return true;
    }

    bool all_restored = true;
    if (g_sc_installed) {
        bool suspended = false;
        if (g_sc_live_process && !process_exit) {
            rvi_sc_addr_range ranges[RVI_SC_TIMER_COUNT + 2u + RVI_SC_EFF_TS_WRITER_COUNT +
                                     RVI_SC_CAM_BLEND_COUNT + RVI_SC_DIV_GUARD_COUNT +
                                     RVI_SC_AUDIO_GATE_COUNT + RVI_SC_AUDIO_DRAIN_COUNT +
                                     RVI_SC_TID_HOOK_COUNT];
            size_t n_ranges = sc_build_patch_ranges(
                &g_sc_layout,
                g_sc_cave,
                g_sc_offsets.total_bytes,
                ranges,
                sizeof(ranges) / sizeof(ranges[0]));
            const char *susp_err = NULL;
            if (!sc_suspend_other_threads(&g_sc_threads, ranges, n_ranges, &susp_err)) {
                /* Fail-safe: leave hooks & cave intact so no thread hits torn code or freed cave. */
                g_sc_ready = false;
                g_sc_err = susp_err ? susp_err : "uninstall_threads_busy";
                return false;
            }
            suspended = true;
        }

        size_t drain_done = (g_sc_layout.audio_drain_mode == (uint8_t)RVI_SC_AUDIO_DRAIN_RETAIL)
            ? RVI_SC_AUDIO_DRAIN_COUNT
            : 0u;
        all_restored = rvi_sc_restore_patched_sites(
            &g_sc_layout,
            &g_sc_backup,
            RVI_SC_TIMER_COUNT,
            true,
            RVI_SC_EFF_TS_WRITER_COUNT,
            RVI_SC_CAM_BLEND_COUNT,
            RVI_SC_DIV_GUARD_COUNT,
            RVI_SC_AUDIO_GATE_COUNT,
            drain_done,
            g_sc_tid_hook_mask);
        g_sc_installed = false;
        g_sc_ready = false;
        g_sc_tid_hook_mask = 0u;
        if (!all_restored) {
            g_sc_err = "uninstall_site_tampered";
        }
        if (suspended) {
            sc_resume_threads(&g_sc_threads);
        }
    }

    if (process_exit) {
        return all_restored;
    }

    /* Drain any thread currently inside rvi_sc_step_timer or any tid bypass detour (up to 100 ms). */
    for (uint32_t waited = 0u; waited < RVI_SC_UNINSTALL_WAIT_MS; ++waited) {
        if (InterlockedCompareExchange(&g_sc_inflight, 0, 0) == 0) {
            break;
        }
        Sleep(1u);
    }

    if (g_sc_cave && all_restored && InterlockedCompareExchange(&g_sc_inflight, 0, 0) == 0) {
        /* Brief grace period so any thread executing leaf stubs exits the cave. */
        Sleep(10u);
        if (InterlockedCompareExchange(&g_sc_inflight, 0, 0) == 0) {
            uint8_t *cave = g_sc_cave;
            g_sc_cave = NULL;
            g_sc_orig_step = NULL;
            memset(g_sc_orig_tid_native, 0, sizeof(g_sc_orig_tid_native));
            g_sc_orig_scr_tmr = NULL;
            g_sc_live_process = false;
            (void)VirtualFree(cave, 0u, MEM_RELEASE);
            return true;
        }
    }

    /* Leak cave intentionally rather than UAF if a hook was tampered or a thread is still in-flight. */
    return false;
}
