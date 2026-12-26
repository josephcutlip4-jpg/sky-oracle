#!/usr/bin/env python3
import argparse, csv, gzip, math, os, struct, urllib.request

OUT_PATH = os.path.join(os.path.dirname(__file__), '..', 'SkyGuide', 'Resources', 'tycho2_stars.bin')
DEG = math.pi / 180.0

def pack_star(ra_deg, dec_deg, mag, bv):
    r, d = ra_deg * DEG, dec_deg * DEG
    return struct.pack('<5f', math.cos(d)*math.cos(r), math.cos(d)*math.sin(r), math.sin(d), mag, bv)

def build_hyg():
    url = 'https://raw.githubusercontent.com/astronexus/HYG-Database/master/hyg/CURRENT/hygdata_v41.csv.gz'
    tmp = '/tmp/hygdata_v41.csv.gz'
    urllib.request.urlretrieve(url, tmp)
    count = 0
    with gzip.open(tmp, 'rt', encoding='utf-8') as f, open(OUT_PATH, 'wb') as out:
        for row in csv.DictReader(f):
            try:
                mag = float(row['mag'])
                if mag < -2.0: continue
                bv = float(row['ci']) if row.get('ci') else 0.35
                out.write(pack_star(float(row['ra']) * 15.0, float(row['dec']), mag, bv))
                count += 1
            except Exception:
                continue
    print(f'Packed {count:,} HYG stars ({os.path.getsize(OUT_PATH)/1e6:.1f} MB)')

def build_tycho2():
    base = 'https://cdsarc.cds.unistra.fr/ftp/I/259/'
    count = 0
    with open(OUT_PATH, 'wb') as out:
        for idx in range(20):
            fname = f'tyc2.dat.{idx:02d}.gz'
            tmp = f'/tmp/{fname}'
            print(f'[{idx+1}/20] Downloading {fname}...')
            urllib.request.urlretrieve(base + fname, tmp)
            with gzip.open(tmp, 'rt', encoding='ascii', errors='ignore') as f:
                for line in f:
                    try:
                        ra_s, dec_s, vt_s, bt_s = line[15:27].strip(), line[28:40].strip(), line[123:129].strip(), line[110:116].strip()
                        if not ra_s or not dec_s or not vt_s: continue
                        vt = float(vt_s)
                        bt = float(bt_s) if bt_s else vt + 0.5
                        out.write(pack_star(float(ra_s), float(dec_s), vt - 0.090*(bt - vt), 0.85*(bt - vt)))
                        count += 1
                    except Exception:
                        continue
    print(f'Packed {count:,} Tycho-2 stars ({os.path.getsize(OUT_PATH)/1e6:.1f} MB)')

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--catalog', choices=['hyg', 'tycho2'], default='tycho2')
    args = ap.parse_args()
    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    build_hyg() if args.catalog == 'hyg' else build_tycho2()
