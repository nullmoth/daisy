"""The code edits of the SAGE FPS patch, written into the exe file instead of into memory at run time.

Each edit is a port of one code write in upstream/game_patches.c (install_*) or upstream/runtime.c
(install_bootstrap_hooks), in the same order, with the same expected bytes (`old`, checked against the file) and the
same replacement (`new`) pointing at the hook code linked into .sagefx/.sagefd. At run time the upstream installer
runs as usual and finds every one of these sites already holding its replacement (SAGE_DAISY in game_patches.c);
a site it would write but the bake missed is refused there (i686/daisy_glue.c), leaving the game at stock 30 fps."""
import struct
from collections import namedtuple
import coff_link
import pe_sections

Edit = namedtuple('Edit', 'name rva old new')
NOP = 0x90


def plan_edits(layout, pe, sym):
    base = pe_sections.image_base(pe)
    L = layout
    va = lambda rva: base + rva
    def hook(name):
        v = coff_link.find(sym, name)
        if v is None: raise KeyError(name)
        return v
    rel = lambda next_rva, target: struct.pack('<i', target - va(next_rva))
    u32 = lambda v: struct.pack('<I', v & 0xffffffff)
    pad = lambda b, n: bytes(b) + bytes([NOP]) * (n - len(b))
    out = []
    def add(name, rva, old, new):
        assert len(old) == len(new), name
        out.append(Edit(name, rva, bytes(old), bytes(new)))
    def branch(name, site, opcode, target):
        ins, tgt = L[site + '.instruction'], L[site + '.target']
        add(name, ins, bytes([opcode]) + rel(ins + 5, va(tgt)), bytes([opcode]) + rel(ins + 5, target))
    def pointer(name, rva, old_target, new_target):
        add(name, rva, u32(old_target), u32(new_target))

    # runtime.c install_bootstrap_hooks
    cfg = 'runtime_config_noarg_hook' if L['bootstrap.runtime_config_hook_kind'] == 1 else 'runtime_config_thiscall_hook'
    branch('runtime-config call', 'bootstrap.runtime_config_call', 0xE8, hook(cfg))
    branch('session-start tail jump', 'bootstrap.start_session_tail', 0xE9, hook('start_session_tail_hook'))
    # install_continuous_visuals
    step = hook('g_visual_client_step')
    for name, k in (('camera visual-step operand', 'visual.camera_step_operand'), ('laser visual-step operand', 'visual.laser_step_operand'),
                    ('scripted-model visual-step operand', 'visual.model_step_operand')):
        pointer(name, L[k], va(L['visual.retail_step']), step)
    # install_keyboard_timing
    add('keyboard private-frame increment', L['keyboard.input_frame_increment'], b'\xFF\x86\x28\x0E\x00\x00', bytes([NOP]) * 6)
    branch('keyboard hardware-poll call', 'keyboard.hardware_poll', 0xE8, hook('poll_keyboard_at_retail_rate'))
    branch('keyboard autorepeat call', 'keyboard.check_repeat', 0xE8, hook('check_keyboard_repeat_at_retail_rate'))
    # install_camera_timing (the scrollBy vtable slot is data: written at run time)
    for name, k, h in (('held zoom-in behavior', 'camera_input.zoom_in_behavior_function', 'held_zoom_in_at_retail_speed'),
                       ('held zoom-out behavior', 'camera_input.zoom_out_behavior_function', 'held_zoom_out_at_retail_speed')):
        add(name, L[k], b'\x80\x7C\x24\x08\x00', b'\xE9' + rel(L[k] + 5, hook(h)))
    pointer('camera shake damping operand', L['camera_input.shake_decay_operand'], va(L['camera_input.retail_shake_decay']), hook('g_camera_shake_decay'))
    # install_frame_authored_effects
    frame = hook('get_retail_visual_frame')
    for name, k, edi in (('tracer reset frame read', 'visual.tracer_reset_frame_call', False),
                         ('tracer update frame read', 'visual.tracer_update_frame_call', True),
                         ('cloud-effect frame read', 'visual.cloud_frame_call', False),
                         ('Anim2D timestamp frame read', 'visual.anim2d_timestamp_frame_call', False),
                         ('Anim2D update frame read', 'visual.anim2d_update_frame_call', False)):
        r = L[k]
        if edi: add(name, r, b'\x8B\x01\x57\xFF\x50\x78', b'\x57\xE8' + rel(r + 6, frame))
        else: add(name, r, b'\x8B\x01\xFF\x50\x78', b'\xE8' + rel(r + 5, frame))
    # install_particle_and_cursor_timing (the opcodes before both operands are only checked, not changed)
    branch('FX particle simulation call', 'visual.particle_simulation', 0xE8, hook('update_particles_at_retail_rate'))
    pointer('GPU particle client-FPS operand', L['visual.gpu_particle_fps_operand'], va(L['timing.client_fps']), hook('g_retail_visual_fps'))
    pointer('radius-cursor frames-per-millisecond operand', L['visual.radius_cursor_fps_operand'],
            va(L['visual.retail_frames_per_millisecond']), hook('g_client_frames_per_millisecond'))
    # install_phase_scheduler
    b = L['scheduler.phase_batch_block']
    add('logic-phase batching block', b,
        bytes([0x8D, 0x47, 0xFF, 0x0F, 0xAF, 0xC1, 0x99, 0x6A, 0x06, 0x5E, 0xF7, 0xFE, 0x40, 0x6B, 0xC0, 0x06, 0x99, 0xF7, 0xF9, 0x8B, 0xF0, 0x46]),
        pad(b'\x51\x57\xE8' + rel(b + 7, hook('get_phase_batch_limit')) + b'\x8B\xF0', 22))
    i = L['scheduler.phase_interpolation_function']
    add('logic-phase interpolation function', i, b'\xF3\x0F\x2A\x41\x40', b'\xE9' + rel(i + 5, hook('update_phase_interpolation')))
    f = L['scheduler.client_slice_flush.instruction'] - 34
    flush_target = va(L['scheduler.client_slice_flush.target'])
    old = (b'\xA1' + u32(va(L['timing.client_fps'])) + b'\x33\xD2\xF7\x35' + u32(va(L['timing.logic_fps'])) +
           b'\x6A\x06\x8B\xC8\x58\x99\xF7\xF9\x5F\x8B\xC8\x8B\x45\x08\x99\xF7\xF9\x85\xD2\x75\x05\xE8' + rel(f + 39, flush_target))
    new = pad(b'\xFF\x75\x08\xE8' + rel(f + 8, hook('is_client_slice_end')) + b'\x5F\x85\xC0\x74\x05\xE8' + rel(f + 18, flush_target), 39)
    add('client-slice Drawable flush block', f, old, new)
    # install_w3d_clock
    acc, step_ms, adv = va(L['timing.w3d_accumulated_time_ms']), va(L['timing.w3d_milliseconds_per_frame']), hook('advance_w3d_time')
    s = L['w3d_clock.special_advance_block']
    add('special W3D time advance', s, b'\xA1' + u32(acc) + b'\x03\x05' + u32(step_ms) + b'\x50\xA3' + u32(acc),
        pad(b'\x6A\x01\xE8' + rel(s + 7, adv) + b'\x50', 17))
    n = L['w3d_clock.normal_advance_block']
    add('normal W3D time advance', n, b'\xA1' + u32(step_ms) + b'\x0F\xAF\xC6\x01\x05' + u32(acc) + b'\xFF\x35' + u32(acc),
        pad(b'\x56\xE8' + rel(n + 6, adv) + b'\x50', 20))
    # install_frame_limiter
    add('display limiter branch', L['pacing.display_limiter_branch'], b'\x7D\x13', b'\xEB\x13')
    k = L['pacing.limiter_interval_block']
    old = (b'\xDB\x86\x64\x01\x00\x00\x8B\xD8\xD8\x0D' + u32(va(L['pacing.network_scale'])) + b'\xD8\x3D' +
           u32(va(L['pacing.milliseconds_per_logic_frame'])) + b'\xE8' + rel(k + 25, va(L['pacing.limiter_conversion_target'])))
    add('retail frame-limiter interval', k, old, pad(b'\x8B\xD8\x56\xE8' + rel(k + 8, hook('get_retail_limiter_interval')), 25))
    return out


def apply_edits(pe, edits):
    """The exe with every edit written; each site must still hold its expected bytes."""
    out = bytearray(pe)
    for e in edits:
        o = pe_sections.rva_to_off(pe, e.rva)
        if bytes(out[o:o + len(e.old)]) != e.old: raise ValueError(f'{e.name}: unexpected bytes at RVA {e.rva:#x}')
        out[o:o + len(e.new)] = e.new
    return bytes(out)
