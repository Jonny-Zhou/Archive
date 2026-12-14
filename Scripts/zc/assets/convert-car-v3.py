#!/usr/bin/env python3
"""Convert a SweetPad-compiled Assets.car (CELM v2 / gzip renditions) into
Apple-actool-style CELM v3 / KCBC+LZFSE renditions.

Why: iOS 27 CoreUI cannot decode CELM v2 gzip pixel data, so the app icon
shows blank in SideStore's installed-apps list. Apple actool emits CELM v3
with KCBC chunks: a 20-byte header (magic, 0, 0, rowsPerBand,
firstBandCompressedLen) followed by concatenated LZFSE streams, one per
band of rows (341 rows per band for 1024px icons, last band partial).
This script rewrites each 1024x1024 rendition in place (same BOM block
indices, keys and headers), replacing only the CELM chunk, then rebuilds
the BOM with 16-byte-aligned blocks.

Usage: convert-car-v3.py <Assets.car> <iconset-dir> <lzfse-binary>
"""
import struct
import subprocess
import sys
import tempfile
import os

from PIL import Image
import numpy as np

ROWS_PER_BAND = 341


def parse_bom(data):
    magic, ver, nblocks, idx_off, idx_len, var_off, var_len = struct.unpack(
        '>8sIIIIII', data[:32])
    assert magic == b'BOMStore', magic
    cnt = struct.unpack('>I', data[idx_off:idx_off + 4])[0]
    blocks = [struct.unpack('>II', data[idx_off + 4 + i * 8:idx_off + 12 + i * 8])
              for i in range(cnt)]
    vars_bytes = data[var_off:var_off + var_len]
    return ver, nblocks, cnt, blocks, vars_bytes


def blk(data, blocks, i):
    o, l = blocks[i]
    return data[o:o + l]


def tree(data, blocks, root):
    t = blk(data, blocks, root)
    child = struct.unpack('>I', t[8:12])[0]
    out = []

    def walk(n):
        b = blk(data, blocks, n)
        leaf, c = struct.unpack('>HH', b[:4])
        p = 12
        for _ in range(c):
            a, bb = struct.unpack('>II', b[p:p + 8])
            p += 8
            if leaf:
                out.append((bb, a))
            else:
                walk(bb)

    walk(child)
    return out


def get_vars(data, blocks, vars_bytes):
    vcnt = struct.unpack('>I', vars_bytes[:4])[0]
    p = 4
    vars_ = {}
    for _ in range(vcnt):
        idx = struct.unpack('>I', vars_bytes[p:p + 4])[0]
        p += 4
        nl = vars_bytes[p]
        p += 1
        vars_[vars_bytes[p:p + nl].decode()] = idx
        p += nl
    return vars_


def lzfse_encode(lzfse_bin, raw):
    with tempfile.NamedTemporaryFile(suffix='.raw', delete=False) as f:
        f.write(raw)
        src = f.name
    dst = src + '.lzfse'
    subprocess.run([lzfse_bin, '-encode', '-i', src, '-o', dst],
                   check=True, capture_output=True)
    out = open(dst, 'rb').read()
    os.unlink(src)
    os.unlink(dst)
    return out


def kcbc_encode(lzfse_bin, raw, row_bytes, height):
    bands = []
    rows_done = 0
    while rows_done < height:
        n = min(ROWS_PER_BAND, height - rows_done)
        band = raw[rows_done * row_bytes:(rows_done + n) * row_bytes]
        bands.append(lzfse_encode(lzfse_bin, band))
        rows_done += n
    header = b'KCBC' + struct.pack('<IIII', 0, 0, ROWS_PER_BAND, len(bands[0]))
    return header + b''.join(bands)


def pixels_for(iconset, appearance, fmt):
    if appearance == 0:
        path = os.path.join(iconset, 'AppIcon1024.png')
    elif appearance == 1:
        path = os.path.join(iconset, 'AppIconDark1024.png')
    elif appearance == 10:
        path = os.path.join(iconset, 'AppIconTinted1024.png')
    else:
        raise ValueError(f'unknown appearance {appearance}')
    img = Image.open(path).convert('RGB')
    a = np.asarray(img)
    if fmt == b'BGRA':
        out = np.empty((1024, 1024, 4), dtype=np.uint8)
        out[..., 0] = a[..., 2]
        out[..., 1] = a[..., 1]
        out[..., 2] = a[..., 0]
        out[..., 3] = 255
        return out.tobytes(), 4096
    elif fmt == b' 8AG':
        out = np.empty((1024, 1024, 2), dtype=np.uint8)
        out[..., 0] = a[..., 0]
        out[..., 1] = 255
        return out.tobytes(), 2048
    raise ValueError(f'unknown format {fmt!r}')


def main():
    car_path, iconset, lzfse_bin = sys.argv[1:4]
    data = open(car_path, 'rb').read()
    ver, nblocks, cnt, blocks, vars_bytes = parse_bom(data)
    vars_ = get_vars(data, blocks, vars_bytes)
    renditions = tree(data, blocks, vars_['RENDITIONS'])

    new_blocks = [blk(data, blocks, i) for i in range(cnt)]
    converted = 0
    for k, v in renditions:
        key = blk(data, blocks, k)
        vals = struct.unpack('<%dH' % (len(key) // 2), key)
        b = blk(data, blocks, v)
        if b[:4] != b'ISTC':
            continue
        w, h = struct.unpack('<II', b[12:20])
        if (w, h) != (1024, 1024):
            continue
        fmt = b[24:28]
        appearance = vals[0]
        celm_off = b.find(b'MLEC')
        assert celm_off == 288, celm_off
        raw, row_bytes = pixels_for(iconset, appearance, fmt)
        kcbc = kcbc_encode(lzfse_bin, raw, row_bytes, h)
        celm_ver = 3 if appearance == 0 else 1
        celm = b'MLEC' + struct.pack('<III', celm_ver, 4, 4) + kcbc
        header = bytearray(b[:celm_off])
        new_block = bytes(header) + celm
        struct.pack_into('<I', header, 180, len(new_block) - celm_off)
        new_block = bytes(header) + celm
        new_blocks[v] = new_block
        converted += 1
        print(f'blk{v}: appearance={appearance} fmt={fmt} '
              f'{len(b)} -> {len(new_block)} bytes, CELM v{celm_ver}')

    assert converted > 0, 'no renditions converted'

    # Rebuild BOM: header(32) + pad to 512, 16-byte-aligned blocks, vars, index.
    out = bytearray()
    out += b'BOMStore' + struct.pack('>IIIII', ver, nblocks, 0, 0, 0) + struct.pack('>I', 0)
    out += b'\x00' * (512 - len(out))
    new_index = []
    for i in range(cnt):
        content = new_blocks[i]
        if i == 0 or len(content) == 0:
            new_index.append((0, 0))
            continue
        off = len(out)
        out += content
        new_index.append((off, len(content)))
        pad = (-len(out)) % 16
        out += b'\x00' * pad
    var_off = len(out)
    out += vars_bytes
    idx_off = len(out)
    idx = struct.pack('>I', cnt) + b''.join(
        struct.pack('>II', o, l) for o, l in new_index)
    out += idx
    struct.pack_into('>IIII', out, 16, idx_off, len(idx), var_off, len(vars_bytes))
    open(car_path, 'wb').write(bytes(out))
    print(f'wrote {car_path}: {len(out)} bytes, {converted} renditions converted')


if __name__ == '__main__':
    main()
