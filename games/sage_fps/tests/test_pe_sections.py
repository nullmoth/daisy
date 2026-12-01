"""Two new sections appended to the exe: headers updated, nothing else in the file changed, DAISY's reader accepts it."""
import os, struct, sys, unittest
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
from tests.gamefiles import KW

@unittest.skipUnless(os.path.exists(KW), 'KW exe not present')
class Sections(unittest.TestCase):
    def test_add_sections_kw(self):
        import pe_sections as P
        pe = open(KW, 'rb').read()
        code, data = b'\xc3' * 5000, b'\x11' * 3000
        crva, drva = P.plan_vas(pe, len(code))
        new, c2, d2 = P.add_sections(pe, code, data, 400)
        self.assertEqual((crva, drva), (c2, d2))
        self.assertEqual(crva, 0x84E000)
        self.assertEqual(len(P.sections(pe)) + 2, len(P.sections(new)))
        opt = P.headers(new)[0]
        size_of_image = struct.unpack_from('<I', new, opt + 56)[0]
        self.assertGreaterEqual(size_of_image, drva + 3400)
        hdr_end = P.headers(pe)[3] + 40 * len(P.sections(new))
        self.assertEqual(new[hdr_end:len(pe)], pe[hdr_end:])                 # every original byte after the headers
        self.assertEqual(P.read(new, crva, 5000), code)
        self.assertEqual(P.read(new, drva, 3000), data)
        sys.path.insert(0, REPO)
        from pe2mac.rewrite import PE
        import tempfile
        f = tempfile.NamedTemporaryFile(suffix='.dat', delete=False); f.write(new); f.close()
        r = PE(f.name); os.unlink(f.name)
        self.assertTrue(r.is_exec(crva))
        self.assertFalse(r.is_exec(drva))

    def test_no_header_room(self):
        import pe_sections as P
        pe = bytearray(open(KW, 'rb').read())
        opt, optsz, nsec, st = P.headers(pe)
        first_raw = min(s[3] for s in P.sections(pe))
        struct.pack_into('<H', pe, opt - 20 + 2, (first_raw - st) // 40)   # claim the section table already fills the headers
        with self.assertRaises(ValueError):
            P.add_sections(bytes(pe), b'\xc3', b'\0', 0)

if __name__ == '__main__': unittest.main()
