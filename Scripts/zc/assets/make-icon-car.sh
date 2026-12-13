#!/bin/sh
# Regenerates the app-icon artwork variants and the prebuilt Assets.car that
# assemble.py ships in the app bundle.
#
# Why prebuilt: no asset catalog compiler runs on Linux (xtool 1.24's actool
# shim does not launch), so the catalog is compiled once with SweetPad's
# actool reimplementation (https://github.com/sweetpad-dev/sweetpad, the
# `sweetpad` binary acts as actool when invoked under that name) and the
# resulting Assets.car is committed next to this script. assemble.py copies
# it into the app; the loose PNG icons are still generated as before.
#
# Artwork: AppIconDark1024.png is AppIcon1024.png pushed through a luminance
# curve anchored to the Mono alternate icon's sampled values (background
# 115/58 -> 71/13, squares 248/169 -> 246/148), so the dark icon matches the
# Mono look. AppIconTinted1024.png is the straight grayscale.
#
# Usage: SWEETPAD=/path/to/sweetpad Scripts/zc/assets/make-icon-car.sh
set -eu
cd "$(dirname "$0")/../../.."
ICONSET=Resources/Assets.xcassets/AppIcon.appiconset
SWEETPAD="${SWEETPAD:-$HOME/workspace/toolchains/sweetpad/sweetpad}"
[ -x "$SWEETPAD" ] || { echo "sweetpad binary not found at $SWEETPAD (set SWEETPAD=)" >&2; exit 1; }

python3 - "$ICONSET" <<'PY'
import sys
from PIL import Image
import numpy as np
iconset = sys.argv[1]
src = Image.open(f'{iconset}/AppIcon1024.png').convert('RGB')
a = np.asarray(src).astype(np.float32)
lum = 0.2126*a[...,0] + 0.7152*a[...,1] + 0.0722*a[...,2]
xs = np.array([0, 58, 115, 169, 248, 255], dtype=np.float32)
ys = np.array([0, 13, 71, 148, 246, 255], dtype=np.float32)
dark = np.interp(lum, xs, ys)
Image.fromarray(np.stack([dark]*3, -1).astype(np.uint8), 'RGB').save(f'{iconset}/AppIconDark1024.png')
tint = np.clip(lum, 0, 255).astype(np.uint8)
Image.fromarray(np.stack([tint]*3, -1), 'RGB').save(f'{iconset}/AppIconTinted1024.png')
print('artwork regenerated')
PY

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/Assets.xcassets"
cp -r "$ICONSET" "$TMP/Assets.xcassets/"
printf '{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' > "$TMP/Assets.xcassets/Contents.json"
ln -s "$SWEETPAD" "$TMP/actool"
"$TMP/actool" --compile "$TMP/out" --platform iphoneos \
    --minimum-deployment-target 17.0 --app-icon AppIcon \
    --output-partial-info-plist "$TMP/out/partial.plist" \
    --target-device iphone --target-device ipad \
    --errors --warnings --notices "$TMP/Assets.xcassets"

python3 - "$TMP/out/Assets.car" <<'PY'
# Verify the car carries default/dark/tinted renditions with the right pixels.
import gzip, struct, sys
data = open(sys.argv[1], 'rb').read()
magic, ver, nblocks, idxOff, idxLen, varOff, varLen = struct.unpack('>8sIIIIII', data[:32])
cnt = struct.unpack('>I', data[idxOff:idxOff+4])[0]
blocks = [struct.unpack('>II', data[idxOff+4+i*8:idxOff+12+i*8]) for i in range(cnt)]
def blk(i):
    o, l = blocks[i]; return data[o:o+l]
def tree(root):
    t = blk(root); child = struct.unpack('>I', t[8:12])[0]; out = []
    def walk(n):
        b = blk(n); leaf, c = struct.unpack('>HH', b[:4]); p = 12
        for _ in range(c):
            a, bb = struct.unpack('>II', b[p:p+8]); p += 8
            if leaf: out.append((bb, a))
            else: walk(bb)
    walk(child); return out
vcnt = struct.unpack('>I', data[varOff:varOff+4])[0]
p = varOff+4; vars_ = {}
for _ in range(vcnt):
    idx = struct.unpack('>I', data[p:p+4])[0]; p += 4
    nl = data[p]; p += 1; vars_[data[p:p+nl].decode()] = idx; p += nl
appearance = {blk(k).decode(): struct.unpack('<H', blk(v)[:2])[0] for k, v in tree(vars_['APPEARANCEKEYS'])}
# Rendition keys are u16 value lists; the appearance slot is the position
# whose values across renditions are exactly the APPEARANCEKEYS IDs.
renditions = tree(vars_['RENDITIONS'])
keyvals = [struct.unpack('<%dH' % (len(blk(k))//2), blk(k)) for k, _ in renditions]
app_ids = set(appearance.values())
app_pos = next(i for i in range(len(keyvals[0])) if {kv[i] for kv in keyvals} == app_ids)
def grey_at(raw, fmt, x, y):
    if fmt == b'BGRA':
        o = (y*1024+x)*4; return raw[o+2]  # R channel ~ luminance for grey art
    return raw[(y*1024+x)*2]
seen = {}
for (k, v), vals in zip(renditions, keyvals):
    app = vals[app_pos]
    b = blk(v)
    if b[:4] != b'ISTC': continue
    w, h = struct.unpack('<II', b[12:20])
    if (w, h) != (1024, 1024): continue
    fmt = struct.pack('<I', struct.unpack('<I', b[24:28])[0])
    raw = gzip.decompress(b[b.find(b'\x1f\x8b'):])
    seen.setdefault(app, (grey_at(raw, fmt, 2, 2), grey_at(raw, fmt, 260, 260)))
expect = {appearance['UIAppearanceDark']: (71, 245), appearance['ISAppearanceTintable']: (115, 247)}
for app, want in expect.items():
    got = seen.get(app)
    assert got and abs(got[0]-want[0]) <= 2 and abs(got[1]-want[1]) <= 2, f'appearance {app}: got {got}, want {want}'
print('Assets.car verified: dark + tinted renditions carry the right artwork')
PY
cp "$TMP/out/Assets.car" Scripts/zc/assets/Assets.car
echo "wrote Scripts/zc/assets/Assets.car"
