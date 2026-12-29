#ifndef REWINDVI_SPLITCLOCK_H
#define REWINDVI_SPLITCLOCK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RVI_SC_VERSION             1u
#define RVI_SC_EXPECTED_TIMESTAMP  0x6AF783D4u
#define RVI_SC_EXPECTED_IMAGE_SIZE 184995840u /* 0x0B06D000 */
#define RVI_SC_DEFAULT_MASK        0x0Fu      /* bits 0..3; bit 4 (0x10) = 0xAB5D010 probe */
#define RVI_SC_MASK_ALL            0x1Fu
#define RVI_SC_WATCHDOG_MS         5000ull
#define RVI_SC_TIMER_COUNT         5u
#define RVI_SC_EFF_TS_WRITER_COUNT 16u
#define RVI_SC_CAM_BLEND_COUNT     4u
#define RVI_SC_DIV_GUARD_COUNT     74u
#define RVI_SC_DIV_GUARD_MAX_LEN   16u
#define RVI_SC_CAVE_SIZE           16384u
#define RVI_SC_UNINSTALL_WAIT_MS   100u
#define RVI_SC_MAX_THREADS         1024u
#define RVI_SC_SUSPEND_RETRIES     20u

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
} rvi_sc_patch_backup;

typedef struct rvi_sc_addr_range {
    uintptr_t start;
    uintptr_t end; /* exclusive */
} rvi_sc_addr_range;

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
    bool        watchdog;
} rvi_sc_stats;

typedef struct rvi_sc_watchdog_state {
    bool     active;
    uint64_t last_hb_ms;
} rvi_sc_watchdog_state;

/* ---- Pure unit-testable helpers ---- */
bool  rvi_sc_rel32_fits(uintptr_t src_next, uintptr_t dst, int32_t *out_rel32);
float rvi_sc_clamp_eff_ts(float v);
float rvi_sc_sanitize_saved_eff_ts(float cur);
void  rvi_sc_apply_frozen_timer(rvi_sc_timer_fields *t, bool freeze_fc);
bool  rvi_sc_verify_pe(const uint8_t *base, size_t image_size, const char **out_err);
bool  rvi_sc_verify_pe_and_sites(
    uint8_t       *base,
    size_t         image_size,
    rvi_sc_layout *out,
    const char   **out_err
);
bool rvi_sc_encode_stubs(
    uint8_t               *cave,
    size_t                 cave_cap,
    uintptr_t              cave_va,
    const rvi_sc_layout   *layout,
    uintptr_t              step_detour_va,
    const volatile int32_t *frozen_flag_ptr,
    rvi_sc_stub_offsets   *out_off,
    rvi_sc_patch_backup   *out_patches,
    const char           **out_err
);
bool rvi_sc_watchdog_tick(
    rvi_sc_watchdog_state *wd,
    bool                   e0,
    bool                   e1,
    uint64_t               now_ms,
    uint64_t               timeout_ms
);
bool rvi_sc_json_parse_cmd(const char *json, rvi_sc_cmd *out);
bool rvi_sc_format_stats(const rvi_sc_stats *st, char *dst, size_t dst_cap);
bool rvi_sc_restore_verified_site(
    uint8_t       *addr,
    const uint8_t *expected_patched,
    const uint8_t *orig_bytes,
    size_t         len
);
bool rvi_sc_ip_in_ranges(uintptr_t ip, const rvi_sc_addr_range *ranges, size_t count);
void rvi_sc_restore_eff_ts_cas(volatile int32_t *eff_ts_bits, float restore_val);

/* ---- Runtime lifecycle (single-instance, zero background threads) ---- */
bool        rvi_sc_init_at(uint8_t *base, size_t image_size);
bool        rvi_sc_init_at_ex(uint8_t *base, size_t image_size, bool live_process);
bool        rvi_sc_init(void);
bool        rvi_sc_apply_cmd(const rvi_sc_cmd *cmd, uint64_t now_ms, bool *out_emit_now);
bool        rvi_sc_main_watchdog_at(uint64_t now_ms);
bool        rvi_sc_wd_tripped_pending(void);
bool        rvi_sc_is_wd_latched(void);
bool        rvi_sc_tick(uint64_t now_ms, bool *out_emit_now, bool *out_watchdog_tripped);
void        rvi_sc_get_stats(rvi_sc_stats *out, bool watchdog_flag);
bool        rvi_sc_is_installed(void);
bool        rvi_sc_is_active(void);
bool        rvi_sc_is_probe(void);
uint32_t    rvi_sc_last_stalled_fc(void);
const char *rvi_sc_last_err(void);
void        rvi_sc_detach_safe(void);
bool        rvi_sc_uninstall(bool process_exit);

#ifdef __cplusplus
}
#endif

#endif /* REWINDVI_SPLITCLOCK_H */
