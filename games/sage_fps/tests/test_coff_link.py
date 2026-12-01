"""coff_link places 32-bit Windows COFF objects at fixed addresses and applies their relocations."""
import os, subprocess, sys, tempfile, unittest
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import capstone

SRC = 'int g = 5; extern int ext(void); __attribute__((noinline)) int f(void){ return ext() + g; } int h(void){ return f(); }\n'

def compile_src(src):
    d = tempfile.mkdtemp(); c = os.path.join(d, 't.c'); o = os.path.join(d, 't.obj')
    open(c, 'w').write(src)
    subprocess.run(['clang', '-target', 'i686-pc-windows-msvc', '-O1', '-ffreestanding', '-fno-builtin', '-c', c, '-o', o], check=True)
    return o

def insns(code, base, start, stop=None):
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    out = []
    for i in md.disasm(code[start - base:], start):
        out.append(i)
        if i.mnemonic == 'ret': break
    return out

class CoffLink(unittest.TestCase):
    def test_dir32_and_rel32(self):
        import coff_link
        L = coff_link.link([compile_src(SRC)], 0x84E000, 0x850000, {'_ext': 0x401000})
        self.assertEqual(L.symbols['_g'], 0x850000)
        f = insns(L.code, 0x84E000, L.symbols['_f'])
        self.assertIn(('call', '0x401000'), [(i.mnemonic, i.op_str) for i in f])
        self.assertTrue(any('0x850000' in i.op_str for i in f), [i.op_str for i in f])
        h = insns(L.code, 0x84E000, L.symbols['_h'])
        self.assertTrue(any(i.mnemonic in ('call', 'jmp') and i.op_str == hex(L.symbols['_f']) for i in h), [(i.mnemonic, i.op_str) for i in h])

    def test_unknown_symbol_raises(self):
        import coff_link
        with self.assertRaises(KeyError) as e:
            coff_link.link([compile_src(SRC)], 0x84E000, 0x850000, {})
        self.assertIn('_ext', str(e.exception))

if __name__ == '__main__': unittest.main()

from tests.gamefiles import KW
HOOKS = ['runtime_config_thiscall_hook', 'runtime_config_noarg_hook', 'start_session_tail_hook',
         'poll_keyboard_at_retail_rate', 'check_keyboard_repeat_at_retail_rate', 'update_particles_at_retail_rate',
         'get_retail_visual_frame', 'get_phase_batch_limit', 'update_phase_interpolation', 'is_client_slice_end',
         'advance_w3d_time', 'get_retail_limiter_interval', 'held_zoom_in_at_retail_speed', 'held_zoom_out_at_retail_speed',
         'scroll_by_at_retail_speed', 'update_audio_at_retail_rate',
         'g_visual_client_step', 'g_camera_shake_decay', 'g_client_frames_per_millisecond', 'g_retail_visual_fps',
         'sage_discovery_anchor']

@unittest.skipUnless(os.path.exists(KW), 'KW exe not present')
class Hooks(unittest.TestCase):
    def test_hooks_compile_and_link(self):
        import coff_link, sage_fps
        layout = sage_fps.resolve(KW)
        objs = sage_fps.compile_hooks(layout, 60, open(KW, 'rb').read())
        L = coff_link.link(objs, 0xC4E000, 0xC60000, {})
        for h in HOOKS:
            self.assertIsNotNone(coff_link.find(L.symbols, h), h)

class X87Powf(unittest.TestCase):
    def test_powf_matches_libm(self):
        d = tempfile.mkdtemp(); exe = os.path.join(d, 'powf_test')
        subprocess.run(['clang', '-arch', 'x86_64', '-O1', os.path.join(HERE, 'tests', 'powf_test.c'), '-o', exe], check=True)
        r = subprocess.run(['arch', '-x86_64', exe], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout)
