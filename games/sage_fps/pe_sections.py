"""Reading and extending 32-bit PE images (the C&C 3 / Kane's Wrath exe) for the SAGE FPS patch."""
import struct


def headers(pe):
    """(offset of the optional header, its size, number of sections, offset of the section table)."""
    nt = struct.unpack_from('<I', pe, 0x3c)[0]
    if pe[:2] != b'MZ' or pe[nt:nt + 4] != b'PE\0\0': raise ValueError('not a PE file')
    nsec, optsz = struct.unpack_from('<H', pe, nt + 6)[0], struct.unpack_from('<H', pe, nt + 20)[0]
    return nt + 24, optsz, nsec, nt + 24 + optsz


def image_base(pe): return struct.unpack_from('<I', pe, headers(pe)[0] + 28)[0]


def sections(pe):
    """[(name, rva, virtual size, file offset, raw size, characteristics)]"""
    _, _, nsec, st = headers(pe)
    out = []
    for i in range(nsec):
        name, vs, va, rs, ro = struct.unpack_from('<8sIIII', pe, st + 40 * i)
        ch = struct.unpack_from('<I', pe, st + 40 * i + 36)[0]
        out.append((name.rstrip(b'\0').decode('latin-1'), va, vs, ro, rs, ch))
    return out


def rva_to_off(pe, rva):
    for _, va, vs, ro, rs, _ in sections(pe):
        if va <= rva < va + max(vs, rs) and rva - va < rs: return ro + rva - va
    raise ValueError(f'RVA {rva:#x} has no file bytes')


def read(pe, rva, n): o = rva_to_off(pe, rva); return pe[o:o + n]


def code_range(pe):
    """RVA range covering the executable sections."""
    ex = [(va, va + max(vs, rs)) for _, va, vs, _, rs, ch in sections(pe) if ch & 0x20000000]
    return min(a for a, _ in ex), max(b for _, b in ex)


def import_slots(pe):
    """'dll!function' (dll in lower case) -> RVA of its import address table slot."""
    opt = headers(pe)[0]
    rva = struct.unpack_from('<I', pe, opt + 96 + 8)[0]
    out = {}
    while rva:
        oft, _, _, name, ft = struct.unpack_from('<IIIII', pe, rva_to_off(pe, rva))
        if not ft: break
        o = rva_to_off(pe, name); dll = pe[o:pe.index(b'\0', o)].decode().lower()
        lookup, i = oft or ft, 0
        while True:
            t = struct.unpack_from('<I', pe, rva_to_off(pe, lookup + 4 * i))[0]
            if not t: break
            if not t & 0x80000000:
                o = rva_to_off(pe, t + 2); out[f'{dll}!{pe[o:pe.index(b"\0", o)].decode()}'] = ft + 4 * i
            i += 1
        rva += 20
    return out


def _align(v, a): return (v + a - 1) & ~(a - 1)


def plan_vas(pe, code_size):
    """RVAs the two hook sections will get: code right after the image, data after the code."""
    opt = headers(pe)[0]
    salign, size = struct.unpack_from('<I', pe, opt + 32)[0], struct.unpack_from('<I', pe, opt + 56)[0]
    code_rva = _align(size, salign)
    return code_rva, _align(code_rva + max(code_size, 1), salign)


def add_sections(pe, code, data, bss_size):
    """The exe with .sagefx (code, read/execute) and .sagefd (data + zero-filled bss, read/write) appended.
    Returns (new bytes, code RVA, data RVA). The relocation directory is left as it is (DAISY's converter treats an exe
    without one as unrelocated, loaded at its own base)."""
    opt, optsz, nsec, st = headers(pe)
    salign, falign = struct.unpack_from('<II', pe, opt + 32)
    secs = sections(pe)
    first_raw = min(s[3] for s in secs if s[4])
    if st + 40 * (nsec + 2) > min(first_raw, struct.unpack_from('<I', pe, opt + 60)[0]):
        raise ValueError('no header room')
    code_rva, data_rva = plan_vas(pe, len(code))
    out = bytearray(pe)
    out += b'\0' * (_align(len(out), falign) - len(out))
    code_off = len(out); out += code + b'\0' * (_align(len(code), falign) - len(code))
    data_off = len(out); out += data + b'\0' * (_align(max(len(data), 1), falign) - len(data))
    def hdr(name, rva, vsize, off, rawsize, ch):
        return struct.pack('<8sIIIIIIHHI', name, vsize, rva, rawsize, off, 0, 0, 0, 0, ch)
    out[st + 40 * nsec:st + 40 * (nsec + 2)] = (
        hdr(b'.sagefx', code_rva, len(code), code_off, _align(len(code), falign), 0x60000020) +
        hdr(b'.sagefd', data_rva, len(data) + bss_size, data_off, _align(max(len(data), 1), falign), 0xC0000040))
    struct.pack_into('<H', out, opt - 20 + 2, nsec + 2)
    struct.pack_into('<I', out, opt + 56, _align(data_rva + len(data) + bss_size, salign))
    return bytes(out), code_rva, data_rva
