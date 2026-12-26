#!/usr/bin/env python3
import argparse, csv, glob, gzip, math, os, shutil, struct, subprocess

OUT_PATH = os.path.join(os.path.dirname(__file__), '..', 'SkyGuide', 'Resources', 'tycho2_stars.bin')
DEG = math.pi / 180.0

def pack_star(ra_deg, dec_deg, mag, bv):
    r, d = ra_deg * DEG, dec_deg * DEG
    return struct.pack('<5f', math.cos(d)*math.cos(r), math.cos(d)*math.sin(r), math.sin(d), mag, bv)

def build_athyg_255m():
    repo_dir = '/tmp/athyg_repo'
    if os.path.exists(repo_dir):
        shutil.rmtree(repo_dir)
    print('Cloning Astronexus AT-HYG v3.2 (2.55M Tycho-2 + Hipparcos + Gaia stars)...')
    subprocess.run(['git', 'clone', '--depth', '1', 'https://codeberg.org/astronexus/athyg.git', repo_dir], check=True)
    subprocess.run(['git', '-C', repo_dir, 'lfs', 'pull'], check=False)

    files = sorted(glob.glob(os.path.join(repo_dir, '**', '*.csv.gz'), recursive=True))
    # Prefer the main multi-part or full athyg files if subsets are also present
    data_files = [f for f in files if 'subset' not in os.path.basename(f).lower() and 'hyglike' not in os.path.basename(f).lower()]
    if not data_files:
        data_files = files
    print(f'Found {len(data_files)} catalog archive(s): {[os.path.basename(f) for f in data_files]}')
    if not data_files:
        raise RuntimeError('No .csv.gz star files found in AT-HYG repo')

    count = 0
    with open(OUT_PATH, 'wb') as out:
        for path in data_files:
            part_cnt = 0
            with gzip.open(path, 'rt', encoding='utf-8', errors='ignore') as f:
                reader = csv.DictReader(f)
                for row in reader:
                    try:
                        ra_s = row.get('ra')
                        dec_s = row.get('dec')
                        mag_s = row.get('mag')
                        if not ra_s or not dec_s or not mag_s:
                            continue
                        mag = float(mag_s)
                        if mag < -2.0:
                            continue
                        ci_s = row.get('ci')
                        bv = float(ci_s) if ci_s else 0.35
                        out.write(pack_star(float(ra_s) * 15.0, float(dec_s), mag, bv))
                        part_cnt += 1
                    except Exception:
                        continue
            count += part_cnt
            print(f'  {os.path.basename(path)}: packed {part_cnt:,} stars')

    if count < 2000000:
        raise RuntimeError(f'Expected ~2.55M stars, only packed {count:,}')
    print(f'SUCCESS: Packed {count:,} AT-HYG / Tycho-2 stars ({os.path.getsize(OUT_PATH)/1e6:.1f} MB)')

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--catalog', default='tycho2')
    ap.parse_args()
    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    build_athyg_255m()
