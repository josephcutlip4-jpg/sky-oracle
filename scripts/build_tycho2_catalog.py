#!/usr/bin/env python3
import argparse, concurrent.futures, gzip, math, os, struct, urllib.request

OUT_PATH = os.path.join(os.path.dirname(__file__), '..', 'SkyGuide', 'Resources', 'tycho2_stars.bin')
DEG = math.pi / 180.0

BASES = [
    'https://cdsarc.cds.unistra.fr/ftp/I/259/',
    'https://cdsarc.cds.unistra.fr/ftp/cats/I/259/',
    'https://cdsarc.u-strasbg.fr/ftp/I/259/',
    'https://cdsarc.u-strasbg.fr/ftp/cats/I/259/',
]

def pack_star(ra_deg, dec_deg, mag, bv):
    r, d = ra_deg * DEG, dec_deg * DEG
    return struct.pack('<5f', math.cos(d)*math.cos(r), math.cos(d)*math.sin(r), math.sin(d), mag, bv)

def find_working_pattern():
    for base in BASES:
        for ext in ('.gz', ''):
            url = f'{base}tyc2.dat.00{ext}'
            try:
                req = urllib.request.Request(url, method='HEAD', headers={'User-Agent': 'Mozilla/5.0'})
                with urllib.request.urlopen(req, timeout=20) as r:
                    if r.status == 200:
                        print(f'Verified live Tycho-2 mirror: {base}tyc2.dat.XX{ext}')
                        return base, ext
            except Exception:
                continue
    raise RuntimeError('Could not reach any official CDS Tycho-2 mirror')

def fetch_and_pack_part(args):
    idx, base, ext = args
    fname = f'tyc2.dat.{idx:02d}{ext}'
    url = base + fname
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=120) as r:
        raw = r.read()
    text = gzip.decompress(raw).decode('ascii', errors='ignore') if ext == '.gz' else raw.decode('ascii', errors='ignore')
    buf = bytearray()
    cnt = 0
    for line in text.splitlines():
        try:
            ra_s = line[15:27].strip()
            dec_s = line[28:40].strip()
            vt_s = line[123:129].strip()
            bt_s = line[110:116].strip()
            if not ra_s or not dec_s or not vt_s:
                continue
            vt = float(vt_s)
            bt = float(bt_s) if bt_s else vt + 0.5
            buf.extend(pack_star(float(ra_s), float(dec_s), vt - 0.090*(bt - vt), 0.85*(bt - vt)))
            cnt += 1
        except Exception:
            continue
    print(f'[{idx+1:02d}/20] {fname}: packed {cnt:,} stars')
    return idx, bytes(buf), cnt

def build_tycho2():
    base, ext = find_working_pattern()
    parts = {}
    total = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        for idx, data, cnt in ex.map(fetch_and_pack_part, [(i, base, ext) for i in range(20)]):
            parts[idx] = data
            total += cnt
    if total < 2000000:
        raise RuntimeError(f'Expected ~2.54M Tycho-2 stars, only got {total:,}')
    with open(OUT_PATH, 'wb') as out:
        for i in range(20):
            out.write(parts[i])
    print(f'SUCCESS: Packed {total:,} Tycho-2 stars ({os.path.getsize(OUT_PATH)/1e6:.1f} MB)')

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--catalog', default='tycho2')
    ap.parse_args()
    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    build_tycho2()
