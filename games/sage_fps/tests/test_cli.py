"""sage_fps.py bake, and DAISY's build applying it only to supported SAGE games."""
import hashlib, importlib.util, os, shutil, subprocess, sys, tempfile, unittest
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.dirname(os.path.dirname(HERE))
from tests.gamefiles import KW
OTHER = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(KW))), 'msvcr80.dll')   # a PE that is no SAGE game
sha = lambda p: hashlib.sha256(open(p, 'rb').read()).hexdigest()
run = lambda *a: subprocess.run([sys.executable, '-I', '-B', os.path.join(HERE, 'sage_fps.py')] + list(a), capture_output=True, text=True)

@unittest.skipUnless(os.path.exists(KW), 'KW exe not present')
class Cli(unittest.TestCase):
    def setUp(self): self.d = tempfile.mkdtemp()
    def tearDown(self): shutil.rmtree(self.d)

    def test_bake_twice_is_identical(self):
        out = os.path.join(self.d, 'cnc3ep1.dat'); before = sha(KW)
        r = run('bake', KW, out); self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('60 fps', r.stdout)
        first, mtime = sha(out), os.path.getmtime(out)
        r = run('bake', KW, out); self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(sha(out), first)
        self.assertEqual(os.path.getmtime(out), mtime, 'an unchanged result keeps its time (the converter caches by it)')
        self.assertEqual(sha(KW), before, 'the game file is never changed')

    @unittest.skipUnless(os.path.exists(OTHER), 'no second PE')
    def test_unsupported_exe_is_refused_untouched(self):
        out = os.path.join(self.d, 'x.dll'); before = sha(OTHER)
        r = run('bake', OTHER, out)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertFalse(os.path.exists(out))
        self.assertEqual(sha(OTHER), before)

    def test_bad_fps_is_refused(self):
        r = run('bake', KW, os.path.join(self.d, 'o.dat'), '--fps', '50')
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def _build(self):
        spec = importlib.util.spec_from_file_location('daisy_build', os.path.join(REPO, 'tools', 'build.py'))
        b = importlib.util.module_from_spec(spec); spec.loader.exec_module(b); return b

    def test_build_bakes_in_place_keeping_the_original(self):
        """relink into DAISY's own game copy: the exe there becomes the baked one (the loader reads it at run time)"""
        b = self._build(); g = os.path.join(self.d, 'game'); os.makedirs(os.path.join(g, 'RetailExe', '1.2'))
        exe = os.path.join(g, 'RetailExe', '1.2', 'cnc3ep1.dat'); shutil.copy2(KW, exe); orig_sha = sha(KW)
        self.assertEqual(b.sage_fps_exe(exe, g, None), exe)
        self.assertNotEqual(sha(exe), orig_sha)
        self.assertEqual(sha(exe + '.orig'), orig_sha)
        baked, mtime = sha(exe), os.path.getmtime(exe)
        self.assertEqual(b.sage_fps_exe(exe, g, None), exe)          # again: from .orig, same bytes, same time
        self.assertEqual((sha(exe), os.path.getmtime(exe)), (baked, mtime))
        os.environ['DAISY_SAGE_FPS'] = 'off'
        try: self.assertEqual(b.sage_fps_exe(exe, g, None), exe)
        finally: del os.environ['DAISY_SAGE_FPS']
        self.assertEqual(sha(exe), orig_sha)
        self.assertFalse(os.path.exists(exe + '.orig'))

    def test_build_with_data_folder_leaves_the_source_alone(self):
        """DAISY.app: built from the user's folder, the app's data copy gets the baked exe"""
        b = self._build(); g = os.path.join(self.d, 'src'); data = os.path.join(self.d, 'data')
        for r in (g, data): os.makedirs(os.path.join(r, 'RetailExe', '1.2'))
        exe = os.path.join(g, 'RetailExe', '1.2', 'cnc3ep1.dat'); shutil.copy2(KW, exe)
        shutil.copy2(KW, os.path.join(data, 'RetailExe', '1.2', 'cnc3ep1.dat'))
        p = b.sage_fps_exe(exe, g, data)
        self.assertEqual(p, os.path.join(data, 'RetailExe', '1.2', 'cnc3ep1.dat'))
        self.assertEqual(sha(exe), sha(KW))
        self.assertNotEqual(sha(p), sha(KW))
        self.assertFalse(os.path.exists(exe + '.orig'))

    def test_build_from_an_already_baked_folder_starts_from_the_original(self):
        """dropping a folder DAISY already baked (exe + exe.orig): the app's copy is baked again from the original"""
        b = self._build(); g = os.path.join(self.d, 'src'); data = os.path.join(self.d, 'data')
        for r in (g, data): os.makedirs(os.path.join(r, 'RetailExe', '1.2'))
        exe = os.path.join(g, 'RetailExe', '1.2', 'cnc3ep1.dat'); shutil.copy2(KW, exe)
        b.sage_fps_exe(exe, g, None); baked = sha(exe)                       # the source folder now holds exe + .orig
        shutil.copy2(exe, os.path.join(data, 'RetailExe', '1.2', 'cnc3ep1.dat'))
        p = b.sage_fps_exe(exe, g, data)
        self.assertEqual(sha(p), baked)
        os.environ['DAISY_SAGE_FPS'] = 'off'
        try: p = b.sage_fps_exe(exe, g, data)
        finally: del os.environ['DAISY_SAGE_FPS']
        self.assertEqual(sha(p), sha(KW), 'off gives the app the original exe')
        self.assertEqual(sha(exe), baked, 'the folder built from is not touched')

    @unittest.skipUnless(os.path.exists(OTHER), 'no second PE')
    def test_build_leaves_other_programs_alone(self):
        b = self._build(); x = os.path.join(self.d, 'msvcr80.dll'); shutil.copy2(OTHER, x)
        self.assertEqual(b.sage_fps_exe(x, self.d, None), x)
        self.assertEqual(sha(x), sha(OTHER))
        self.assertFalse(os.path.exists(x + '.orig'))

if __name__ == '__main__': unittest.main()
