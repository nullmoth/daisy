/* Build-time resolver: maps a C&C 3 / Kane's Wrath exe file as its image would be laid out in memory, runs the vendored
   upstream resolve_game_layout() on it, and prints the layout as JSON (keys are the C field paths, values RVAs).
   Exit 0 resolved, 2 unsupported or not a PE, 1 usage or I/O error.   resolve_host <exe> */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "game_layout.h"

extern u32 sage_host_image_base;
u32 load_u32(const void *a) { u32 v; memcpy(&v, a, 4); return v; }

#define FIELDS(X) \
    X(bootstrap.runtime_config_call.instruction) X(bootstrap.runtime_config_call.target) \
    X(bootstrap.start_session_tail.instruction) X(bootstrap.start_session_tail.target) \
    X(bootstrap.runtime_config_hook_kind) \
    X(timing.logic_fps) X(timing.client_fps) X(timing.game_engine_pointer) X(timing.global_data_pointer) \
    X(timing.w3d_milliseconds_per_frame) X(timing.w3d_accumulated_time_ms) X(timing.client_fps_float) \
    X(timing.audio_milliseconds_per_frame) X(timing.visual_seconds_per_frame) \
    X(audio.update_function) X(audio.update_vtable_entry) \
    X(keyboard.input_frame_increment) X(keyboard.hardware_poll.instruction) X(keyboard.hardware_poll.target) \
    X(keyboard.check_repeat.instruction) X(keyboard.check_repeat.target) \
    X(scheduler.phase_batch_block) X(scheduler.phase_interpolation_function) \
    X(scheduler.client_slice_flush.instruction) X(scheduler.client_slice_flush.target) \
    X(w3d_clock.special_advance_block) X(w3d_clock.normal_advance_block) \
    X(camera_input.w3d_view_pointer) X(camera_input.scroll_by_function) X(camera_input.zoom_in_behavior_function) \
    X(camera_input.zoom_out_behavior_function) X(camera_input.camera_adjust_instruction) \
    X(camera_input.shake_decay_operand) X(camera_input.retail_shake_decay) \
    X(visual.retail_step) X(visual.camera_step_operand) X(visual.laser_step_operand) X(visual.model_step_operand) \
    X(visual.tracer_reset_frame_call) X(visual.tracer_update_frame_call) X(visual.cloud_frame_call) \
    X(visual.anim2d_timestamp_frame_call) X(visual.anim2d_update_frame_call) \
    X(visual.particle_simulation.instruction) X(visual.particle_simulation.target) \
    X(visual.gpu_particle_fps_instruction) X(visual.gpu_particle_fps_operand) \
    X(visual.radius_cursor_fps_instruction) X(visual.radius_cursor_fps_operand) X(visual.retail_frames_per_millisecond) \
    X(pacing.display_limiter_branch) X(pacing.limiter_interval_block) X(pacing.limiter_conversion_target) \
    X(pacing.network_scale) X(pacing.enforce_limit_flag) X(pacing.previous_frame_time_ms) \
    X(pacing.milliseconds_per_logic_frame)

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: resolve_host <exe>\n"); return 1; }
    FILE *f = fopen(argv[1], "rb"); if (!f) { perror(argv[1]); return 1; }
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    u8 *file = malloc(n); if (fread(file, 1, n, f) != (size_t)n) { perror("read"); return 1; } fclose(f);
    IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)file;
    if (n < 0x400 || dos->e_magic != IMAGE_DOS_SIGNATURE || dos->e_lfanew <= 0 || dos->e_lfanew > n - 0x200) { printf("unsupported: not a PE file\n"); return 2; }
    IMAGE_NT_HEADERS32 *nt = (IMAGE_NT_HEADERS32 *)(file + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC) { printf("unsupported: not a 32-bit PE\n"); return 2; }
    u32 size = nt->OptionalHeader.SizeOfImage;
    u8 *img = calloc(1, size);
    memcpy(img, file, nt->OptionalHeader.SizeOfHeaders < (u32)n ? nt->OptionalHeader.SizeOfHeaders : (u32)n);
    IMAGE_SECTION_HEADER *s = IMAGE_FIRST_SECTION(nt);
    for (int i = 0; i < nt->FileHeader.NumberOfSections; i++, s++) {
        u32 raw = s->SizeOfRawData, vs = s->Misc.VirtualSize ? s->Misc.VirtualSize : raw, len = raw < vs ? raw : vs;
        if (s->VirtualAddress >= size || s->PointerToRawData >= (u32)n) continue;
        if (len > size - s->VirtualAddress) len = size - s->VirtualAddress;
        if (len > (u32)n - s->PointerToRawData) len = (u32)n - s->PointerToRawData;
        memcpy(img + s->VirtualAddress, file + s->PointerToRawData, len);
    }
    sage_host_image_base = nt->OptionalHeader.ImageBase;
    GameLayout g; memset(&g, 0, sizeof g);
    GameResolveResult r = resolve_game_layout(&g, img);
    if (r != GAME_RESOLVED) { printf("unsupported: %s\n", r == GAME_INVALID_PE ? "invalid PE" : "not a supported TW/KW build"); return 2; }
    printf("{\n  \"target_name\": \"%s\",\n  \"image_base\": %u,\n  \"pe_timestamp\": %u,\n  \"pe_entry_rva\": %u,\n  \"pe_size_of_image\": %u",
           g.target_name ? g.target_name : "", sage_host_image_base, g.pe_timestamp, g.pe_entry_rva, g.pe_size_of_image);
#define X(path) printf(",\n  \"" #path "\": %u", (u32)g.path);
    FIELDS(X)
#undef X
    printf("\n}\n");
    return 0;
}
