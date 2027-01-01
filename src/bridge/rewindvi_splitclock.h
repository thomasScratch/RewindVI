#ifndef REWINDVI_SPLITCLOCK_H
#define REWINDVI_SPLITCLOCK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RVI_SC_VERSION              1u
#define RVI_SC_EXPECTED_TIMESTAMP   0x6AF783D4u
#define RVI_SC_EXPECTED_IMAGE_SIZE  184995840u /* 0x0B06D000 (VODKA / Tequila compat header) */
#define RVI_SC_TEQUILA_IMAGE_SIZE   185020416u /* 0x0B073000 (Tequila native\tequila.exe disk / LARP_MOD_TITLE_SIZE=0) */
#define RVI_SC_DEFAULT_MASK         0x0Fu      /* bits 0..3; bit 4 (0x10) = 0xAB5D010 probe */
#define RVI_SC_MASK_ALL             0x1Fu
#define RVI_SC_DEFAULT_FREEZE_VK    0x5Au      /* 'Z' */
#define RVI_SC_DEFAULT_PANIC_VK     0x2Eu      /* VK_DELETE */
#define RVI_SC_EXIT_NONE            0u
#define RVI_SC_EXIT_FREEZE          1u
#define RVI_SC_EXIT_PANIC           2u
#define RVI_SC_TIMER_COUNT          5u
#define RVI_SC_EFF_TS_WRITER_COUNT  16u
#define RVI_SC_CAM_BLEND_COUNT      4u
#define RVI_SC_DIV_GUARD_COUNT      74u
#define RVI_SC_DIV_GUARD_MAX_LEN    16u
#define RVI_SC_AUDIO_GATE_COUNT     2u
#define RVI_SC_AUDIO_DRAIN_COUNT    2u
#define RVI_SC_TID_HOOK_COUNT       7u
#define RVI_SC_TID_PATCH_MAX_LEN    16u
#define RVI_SC_RING_CORE_SITE_COUNT 102u /* 5 E8 + 1 div + 16 eff_ts + 4 cam_blend + 74 div_guard + 2 audio (mix_inc) */
#define RVI_SC_CORE_SITE_COUNT      104u /* 102 + 2 retail audio_drain */
#define RVI_SC_MAX_SITE_COUNT       111u /* 104 core + up to 7 optional tid timer hooks */

enum {
    RVI_SC_TH_GT      = 0, /* 0x03E85810 MISC::GET_GAME_TIMER -> (int64_t)(int32_t)sys_ms */
    RVI_SC_TH_NS      = 1, /* 0x03E857D0 MISC::_GET_GAME_TIMER_NON_SCALED_CLIPPED -> (int64_t)(int32_t)sys_ms */
    RVI_SC_TH_FT      = 2, /* 0x03E85740 MISC::GET_FRAME_TIME -> (uint64_t)sys_dt_f32_bits */
    RVI_SC_TH_RWT     = 3, /* 0x03E87170 MISC::GET_REAL_WORLD_TIME -> (uint64_t)(sys_ms / 1000u) */
    RVI_SC_TH_NET_ACC = 4, /* 0x04C136E0 NETWORK::GET_NETWORK_TIME_ACCURATE -> (int64_t)(int32_t)sys_ms */
    RVI_SC_TH_NET     = 5, /* 0x04C13730 NETWORK::GET_NETWORK_TIME -> (int64_t)(int32_t)sys_ms */
    RVI_SC_TH_SCR_TMR = 6  /* 0x05332A70 SCRIPT::_REGISTER_SCRIPT_TIMER helper (types 1,2,4,5,6) -> (uint64_t)sys_ms */
};
#define RVI_SC_DUMP_HEX_CAP        96u  /* up to 42 bytes -> 84 hex chars + NUL */
#define RVI_SC_TARGET_MAX_LEN      32u  /* up to 32 B read from call_nop4 target */
#define RVI_SC_ERR_HEX_CAP         40u  /* up to 16 bytes -> 32 hex chars + NUL */
#define RVI_SC_CAVE_SIZE           16384u
#define RVI_SC_UNINSTALL_WAIT_MS   100u
#define RVI_SC_MAX_THREADS         1024u
#define RVI_SC_SUSPEND_RETRIES     20u

enum {
    RVI_SC_GT_MODE_SKIPPED   = 0,
    RVI_SC_GT_MODE_DISK      = 1,
    RVI_SC_GT_MODE_TEB_TLS   = 2,
    RVI_SC_GT_MODE_CALL_HOOK = 3
};

enum {
    RVI_SC_AUDIO_DRAIN_SKIPPED = 0,
    RVI_SC_AUDIO_DRAIN_RETAIL  = 1, /* retail 0x043A6B40: patch 0x043A6BE6 + 0x043A6C9F */
    RVI_SC_AUDIO_DRAIN_MIX_INC = 2  /* hooked 0x043A6B40 (e.g. Tequila LARP_AUDIO_RING_8=1): Site A lock inc [rsi+0x1548] */
};

typedef struct rvi_sc_module_diag {
    uintptr_t   base;
    size_t      mod_size;
    uint32_t    pe_timestamp;
    uint32_t    pe_size_of_image;
    const char *source;     /* "toolhelp", "main_module", "init_at", "none" */
    const char *launcher;   /* "vodka_0b06d000", "tequila_0b073000", "tequila_compat", "unknown" */
    const char *drain_mode; /* "retail_2slot", "mix_inc", "skipped" */
    const char *verify_err; /* "" on match, else rvi_sc_verify_pe error */
} rvi_sc_module_diag;

typedef bool (*rvi_sc_target_probe_fn)(
    uintptr_t target_va,
    uint8_t  *out_bytes,
    size_t    max_len,
    size_t   *out_len,
    void     *ctx
);

/*
 * Verified fwTimer Timer struct layout (from fwTimer::StepTimer @ 0x2226040..0x2226125
 * on game_scarlett_master.exe build 1794606036 / TimeDateStamp 0x6AF783D4):
 *   +0x00 uint32_t ms          (accumulated integer milliseconds)
 *   +0x04 uint32_t frame_count (incremented by [0x5F43778]==1 per StepTimer)
 *   +0x08 uint32_t prev_ms     (previous ms snapshot)
 *   +0x0C float    dt          (delta seconds)
 *   +0x10 uint32_t dt_ms       (trunc(dt * 1000.0f))
 *   +0x14 float    inv_dt      (1.0f / dt)
 *   +0x18 float    frac_ms     (sub-millisecond remainder, preserved across freeze)
 */
typedef struct rvi_sc_timer_fields {
    uint32_t ms;
    uint32_t frame_count;
    uint32_t prev_ms;
    float    dt;
    uint32_t dt_ms;
    float    inv_dt;
    float    frac_ms;
} rvi_sc_timer_fields;

_Static_assert(sizeof(rvi_sc_timer_fields) == 0x1Cu, "Timer struct size mismatch");
_Static_assert(offsetof(rvi_sc_timer_fields, ms) == 0x00u, "Timer.ms offset");
_Static_assert(offsetof(rvi_sc_timer_fields, frame_count) == 0x04u, "Timer.frame_count offset");
_Static_assert(offsetof(rvi_sc_timer_fields, prev_ms) == 0x08u, "Timer.prev_ms offset");
_Static_assert(offsetof(rvi_sc_timer_fields, dt) == 0x0Cu, "Timer.dt offset");
_Static_assert(offsetof(rvi_sc_timer_fields, dt_ms) == 0x10u, "Timer.dt_ms offset");
_Static_assert(offsetof(rvi_sc_timer_fields, inv_dt) == 0x14u, "Timer.inv_dt offset");
_Static_assert(offsetof(rvi_sc_timer_fields, frac_ms) == 0x18u, "Timer.frac_ms offset");

/* Exact slot bits for mask (bits 0..4). */
enum {
    RVI_SC_SLOT_GAME_TIMER = 0, /* 0x2226759 -> 0x0ABBEF40 (FREEZE default) */
    RVI_SC_SLOT_74FA558    = 1, /* 0x222677D -> 0x074FA558 (FREEZE default) */
    RVI_SC_SLOT_NS_TIMER   = 2, /* 0x222679C -> 0x0A943768 (FREEZE default) */
    RVI_SC_SLOT_856C6B4    = 3, /* 0x22267B3 -> 0x0856C6B4 (FREEZE default) */
    RVI_SC_SLOT_AB5D010    = 4  /* 0x222670B -> 0x0AB5D010 (probe bit, OFF default) */
};

typedef struct rvi_sc_layout {
    uint8_t *base;
    size_t   image_size;
    uint8_t *step_timer_fn;
    uint8_t *timers[RVI_SC_TIMER_COUNT];
    uint8_t *call_sites[RVI_SC_TIMER_COUNT];
    uint8_t *div_site;
    uint8_t *eff_ts_sites[RVI_SC_EFF_TS_WRITER_COUNT];
    uint8_t  eff_ts_len[RVI_SC_EFF_TS_WRITER_COUNT];
    uint8_t *cam_blend_sites[RVI_SC_CAM_BLEND_COUNT];
    uint8_t *div_guard_sites[RVI_SC_DIV_GUARD_COUNT];
    uint8_t  div_guard_len[RVI_SC_DIV_GUARD_COUNT];
    uint8_t *audio_gate_sites[RVI_SC_AUDIO_GATE_COUNT];
    uint8_t *audio_drain_sites[RVI_SC_AUDIO_DRAIN_COUNT];
    uint8_t  audio_drain_mode;
    uint8_t *tid_sites[RVI_SC_TID_HOOK_COUNT];
    uint8_t  tid_patch_len[RVI_SC_TID_HOOK_COUNT];
    uint8_t *get_thread_id_fn;
    uint8_t  gt_tid_mode;
    uint32_t gt_tid_tls_slot;
    uint8_t *sys_timer_ms_ptr;
    uintptr_t text_start;
    uintptr_t text_end;
    uint8_t *eff_ts_ptr;
    uint8_t *e0_ptr;
    uint8_t *e1_ptr;
    uint8_t *sys_pause_ptr;
    uint8_t *ns_dt_ptr;
    uint8_t *cam_dt_ptr;
    uint8_t *sys_dt_ptr;
} rvi_sc_layout;

typedef struct rvi_sc_stub_offsets {
    size_t step_off;
    size_t div_off;
    size_t eff_ts_off[RVI_SC_EFF_TS_WRITER_COUNT];
    size_t cam_blend_off[RVI_SC_CAM_BLEND_COUNT];
    size_t div_guard_off[RVI_SC_DIV_GUARD_COUNT];
    size_t div_guard_len[RVI_SC_DIV_GUARD_COUNT];
    size_t audio_gate_off[RVI_SC_AUDIO_GATE_COUNT];
    size_t audio_drain_off[RVI_SC_AUDIO_DRAIN_COUNT];
    size_t tid_detour_off[RVI_SC_TID_HOOK_COUNT];
    size_t tid_orig_off[RVI_SC_TID_HOOK_COUNT];
    size_t total_bytes;
} rvi_sc_stub_offsets;

typedef struct rvi_sc_patch_backup {
    uint8_t call_orig[RVI_SC_TIMER_COUNT][5];
    uint8_t call_patched[RVI_SC_TIMER_COUNT][5];
    uint8_t div_orig[10];
    uint8_t div_patched[10];
    uint8_t eff_ts_orig[RVI_SC_EFF_TS_WRITER_COUNT][10];
    uint8_t eff_ts_patched[RVI_SC_EFF_TS_WRITER_COUNT][10];
    uint8_t eff_ts_len[RVI_SC_EFF_TS_WRITER_COUNT];
    uint8_t cam_blend_orig[RVI_SC_CAM_BLEND_COUNT][8];
    uint8_t cam_blend_patched[RVI_SC_CAM_BLEND_COUNT][8];
    uint8_t div_guard_orig[RVI_SC_DIV_GUARD_COUNT][RVI_SC_DIV_GUARD_MAX_LEN];
    uint8_t div_guard_patched[RVI_SC_DIV_GUARD_COUNT][RVI_SC_DIV_GUARD_MAX_LEN];
    uint8_t div_guard_len[RVI_SC_DIV_GUARD_COUNT];
    uint8_t audio_gate_orig[RVI_SC_AUDIO_GATE_COUNT][6];
    uint8_t audio_gate_patched[RVI_SC_AUDIO_GATE_COUNT][6];
    uint8_t audio_drain_orig[RVI_SC_AUDIO_DRAIN_COUNT][7];
    uint8_t audio_drain_patched[RVI_SC_AUDIO_DRAIN_COUNT][7];
    uint8_t tid_orig[RVI_SC_TID_HOOK_COUNT][RVI_SC_TID_PATCH_MAX_LEN];
    uint8_t tid_patched[RVI_SC_TID_HOOK_COUNT][RVI_SC_TID_PATCH_MAX_LEN];
    uint8_t tid_len[RVI_SC_TID_HOOK_COUNT];
} rvi_sc_patch_backup;

typedef struct rvi_sc_addr_range {
    uintptr_t start;
    uintptr_t end; /* exclusive */
} rvi_sc_addr_range;

typedef struct rvi_sc_exit_key_state {
    bool was_focused;
    bool prev_freeze_down;
    bool prev_panic_down;
} rvi_sc_exit_key_state;

typedef struct rvi_sc_cmd {
    bool     has_active;
    bool     active;
    bool     has_seq;
    uint32_t seq;
    bool     has_mask;
    uint32_t mask;
    bool     has_freeze_fc;
    bool     freeze_fc;
    bool     has_probe;
    bool     probe;
    bool     has_freeze_vk;
    uint32_t freeze_vk;
    bool     has_panic_vk;
    uint32_t panic_vk;
    bool     query;
} rvi_sc_cmd;

typedef struct rvi_sc_stats {
    bool        ready;
    bool        installed;
    bool        active;
    const char *err;
    uint32_t    mask;
    bool        freeze_fc;
    uint32_t    gt;
    uint32_t    dgt;
    uint32_t    fc;
    uint32_t    dfc;
    float       eff_ts;
    float       cam_dt;
    float       sys_dt;
    bool        e0;
    bool        e1;
    uint32_t    sys_pause;
    uint32_t    frozen_calls;
    uint32_t    stalled_fc;
    uint32_t    user_thaw_gen;
    uint32_t    user_thaw_kind;
} rvi_sc_stats;

/* ---- Pure unit-testable helpers ---- */
bool  rvi_sc_rel32_fits(uintptr_t src_next, uintptr_t dst, int32_t *out_rel32);
float rvi_sc_clamp_eff_ts(float v);
float rvi_sc_sanitize_saved_eff_ts(float cur);
void  rvi_sc_apply_frozen_timer(rvi_sc_timer_fields *t, bool freeze_fc);
bool        rvi_sc_is_accepted_image_size(uint32_t size_of_image);
const char *rvi_sc_classify_launcher(uint32_t pe_size_of_image, size_t mapped_size);
uint8_t     rvi_sc_match_audio_drain_fn(const uint8_t *bytes, size_t len);
bool        rvi_sc_verify_pe(const uint8_t *base, size_t image_size, const char **out_err);
bool    rvi_sc_compute_call_rel32_target(uintptr_t site_va, int32_t rel32, uintptr_t *out_target);
bool    rvi_sc_verify_call_hook_target(const uint8_t *tgt_bytes, size_t tgt_len, uint32_t *out_tls_slot);
uint8_t rvi_sc_match_get_thread_id(const uint8_t *bytes, size_t len, uint32_t *out_tls_slot);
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
);
bool    rvi_sc_verify_pe_and_sites_ex(
    uint8_t               *base,
    size_t                 image_size,
    rvi_sc_target_probe_fn probe,
    void                  *probe_ctx,
    rvi_sc_layout         *out,
    const char           **out_err
);
bool    rvi_sc_verify_pe_and_sites(
    uint8_t       *base,
    size_t         image_size,
    rvi_sc_layout *out,
    const char   **out_err
);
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
);
bool rvi_sc_should_spoof_gt(
    int32_t     frozen,
    uint32_t    pinned_tid,
    uint32_t    cur_tid,
    uintptr_t   ret_addr,
    uintptr_t   text_start,
    uintptr_t   text_end,
    const void *ctx
);
bool rvi_sc_should_spoof_scr_tmr(
    int32_t   type,
    int32_t   frozen,
    uint32_t  pinned_tid,
    uint32_t  cur_tid,
    uintptr_t ret_addr,
    uintptr_t text_start,
    uintptr_t text_end
);
bool rvi_sc_json_parse_cmd(const char *json, rvi_sc_cmd *out);
bool rvi_sc_format_stats(const rvi_sc_stats *st, char *dst, size_t dst_cap);
bool rvi_sc_restore_verified_site(
    uint8_t       *addr,
    const uint8_t *expected_patched,
    const uint8_t *orig_bytes,
    size_t         len
);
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
);
bool rvi_sc_ip_in_ranges(uintptr_t ip, const rvi_sc_addr_range *ranges, size_t count);
void rvi_sc_restore_eff_ts_cas(volatile int32_t *eff_ts_bits, float restore_val);
void     rvi_sc_exit_key_prime(
    rvi_sc_exit_key_state *st,
    bool                   focused,
    uint16_t               freeze_state,
    uint16_t               panic_state
);
uint32_t rvi_sc_poll_exit_keys_step(
    rvi_sc_exit_key_state *st,
    bool                   focused,
    uint32_t               freeze_vk,
    uint32_t               panic_vk,
    uint16_t               freeze_state,
    uint16_t               panic_state
);

/* ---- Runtime lifecycle (single-instance, zero background threads) ---- */
#if defined(_WIN32) && !defined(_WIN64)
#define RVI_SC_WINCALL __stdcall
#else
#define RVI_SC_WINCALL
#endif

typedef int16_t  (RVI_SC_WINCALL *rvi_sc_key_state_fn)(int vk);
typedef void    *(RVI_SC_WINCALL *rvi_sc_fg_wnd_fn)(void);
typedef uint32_t (RVI_SC_WINCALL *rvi_sc_wnd_pid_fn)(void *hwnd, uint32_t *out_pid);

bool        rvi_sc_init_user32(void);
void        rvi_sc_set_exit_key_fns_for_test(
    rvi_sc_key_state_fn key_state_fn,
    rvi_sc_fg_wnd_fn    fg_wnd_fn,
    rvi_sc_wnd_pid_fn   wnd_pid_fn
);
bool        rvi_sc_has_user32(void);
uint32_t    rvi_sc_freeze_vk(void);
uint32_t    rvi_sc_panic_vk(void);
uint32_t    rvi_sc_user_thaw_gen(void);
uint32_t    rvi_sc_user_thaw_kind(void);
bool        rvi_sc_take_emit_stats_pending(void);
bool        rvi_sc_init_at(uint8_t *base, size_t image_size);
bool        rvi_sc_init_at_ex(uint8_t *base, size_t image_size, bool live_process);
bool        rvi_sc_init(void);
bool        rvi_sc_apply_cmd(const rvi_sc_cmd *cmd, bool *out_emit_now);
void        rvi_sc_tick(void);
void        rvi_sc_get_stats(rvi_sc_stats *out);
bool        rvi_sc_is_installed(void);
bool        rvi_sc_is_active(void);
bool        rvi_sc_is_audio_frozen(void);
bool        rvi_sc_is_probe(void);
bool        rvi_sc_has_gt_tid(void);
bool        rvi_sc_has_any_tid_hook(void);
uint32_t    rvi_sc_tid_hook_mask(void);
uint32_t    rvi_sc_installed_site_count(void);
void        rvi_sc_get_tid_hits(uint32_t out_hits[RVI_SC_TID_HOOK_COUNT]);
uint32_t    rvi_sc_freeze_gen(void);
const char *rvi_sc_tid_hook_name(uint32_t idx);
uint32_t    rvi_sc_tid_hook_rva(uint32_t idx);
const char *rvi_sc_tid_site_skip_reason(uint32_t idx);
const char *rvi_sc_tid_site_dump_hex(uint32_t idx);
const char *rvi_sc_gt_tid_mode_str(void);
const char *rvi_sc_audio_drain_mode_str(void);
void        rvi_sc_get_module_diag(rvi_sc_module_diag *out);
uint32_t    rvi_sc_gt_tid_tls_slot(void);
const char *rvi_sc_gt_tid_skip_reason(void);
const char *rvi_sc_gt_tid_dump_hex(void);
const char *rvi_sc_gt_tid_target_dump_hex(void);
uint32_t    rvi_sc_last_err_rva(void);
const char *rvi_sc_last_err_hex(void);
bool        rvi_sc_verify_tid_fn(uint32_t expected_native_tid, uint32_t *out_got_tid);
bool        rvi_sc_is_tid_fn_verified(void);
void        rvi_sc_set_pinned_tid(uint32_t tid);
uint32_t    rvi_sc_get_pinned_tid(void);
uint32_t    rvi_sc_last_stalled_fc(void);
const char *rvi_sc_last_err(void);
void        rvi_sc_detach_safe(void);
bool        rvi_sc_uninstall(bool process_exit);

#ifdef __cplusplus
}
#endif

#endif /* REWINDVI_SPLITCLOCK_H */
