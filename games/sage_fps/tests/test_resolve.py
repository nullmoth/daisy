"""The layout the vendored upstream resolver finds in our KW exe matches upstream's own table of confirmed addresses."""
import os, shutil, subprocess, sys, tempfile, unittest
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
from tests.gamefiles import KW
BASE = 0x400000

@unittest.skipUnless(os.path.exists(KW), 'KW exe not present')
class Resolve(unittest.TestCase):
    def test_kw_ea2009_matches_upstream_table(self):
        import sage_fps
        L = sage_fps.resolve(KW)
        self.assertEqual(L['scheduler.phase_batch_block'] + BASE, 0x00583DE7)
        self.assertEqual(L['scheduler.phase_interpolation_function'] + BASE, 0x0057149A)
        self.assertEqual(L['scheduler.client_slice_flush.instruction'] - 34 + BASE, 0x0051C892)   # the table gives the 39-byte block; the call is at byte 34
        self.assertEqual(L['w3d_clock.special_advance_block'] + BASE, 0x007A4F53)
        self.assertEqual(L['w3d_clock.normal_advance_block'] + BASE, 0x007A4F8E)
        self.assertEqual(L['keyboard.input_frame_increment'] + BASE, 0x0049BB50)
        self.assertEqual(L['keyboard.hardware_poll.instruction'] + BASE, 0x0049BB56)
        self.assertEqual(L['keyboard.check_repeat.instruction'] + BASE, 0x0049B9C1)
        self.assertEqual(L['keyboard.check_repeat.target'] + BASE, 0x0049B84F)
        self.assertEqual(L['pacing.limiter_interval_block'], 0x00184198)
        self.assertEqual(L['audio.update_function'], 0x00368D22)
        self.assertEqual(L['audio.update_vtable_entry'], 0x00698D20)

    def test_unsupported_is_refused(self):
        d = tempfile.mkdtemp()
        try:
            bad = os.path.join(d, 'cnc3ep1.dat'); shutil.copy(KW, bad)
            with open(bad, 'r+b') as f: f.seek(0x9BB4D); f.write(bytes(22))   # the keyboard update method (file offset = RVA here)
            r = subprocess.run([sys.executable, '-I', '-B', os.path.join(HERE, 'sage_fps.py'), 'check', bad], capture_output=True, text=True)
            self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
            self.assertIn('unsupported', r.stdout)
        finally:
            shutil.rmtree(d)

if __name__ == '__main__': unittest.main()
