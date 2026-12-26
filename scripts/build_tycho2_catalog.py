#!/usr/bin/env python3
import argparse, csv, gzip, json, math, os, struct, urllib.request

OUT_PATH = os.path.join(os.path.dirname(__file__), '..', 'SkyGuide', 'Resources', 'tycho2_stars.bin')
DEG = math.pi / 180.0

def download(url, dest):
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=60) as r, open(dest, 'wb') as out:
        out.write(r.read())

def pack_star(ra_deg, dec_deg, mag, bv):
    r, d = ra_deg * DEG, dec_deg * DEG
    return struct.pack('<5f', math.cos(d)*math.cos(r), math.cos(d)*math.sin(r), math.sin(d), mag, bv)

def build_hyg():
    url = 'https://www.astronexus.com/downloads/catalogs/hygdata_v42.csv.gz'
    tmp = '/tmp/hygdata_v42.csv.gz'
    print('Downloading HYG v4.2 (119,626 stars)...')
    download(url, tmp)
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
    return count

def build_celestial_cdn():
    for fname in ('stars.8.json', 'stars.6.json'):
        url = f'https://cdn.jsdelivr.net/npm/d3-celestial@0.7.35/data/{fname}'
        tmp = f'/tmp/{fname}'
        try:
            print(f'Downloading {fname} from jsDelivr CDN...')
            download(url, tmp)
            with open(tmp, 'r', encoding='utf-8') as f:
                data = json.load(f)
            count = 0
            with open(OUT_PATH, 'wb') as out:
                for feat in data.get('features', []):
                    try:
                        ra, dec = feat['geometry']['coordinates']
                        props = feat.get('properties', {})
                        mag = float(props.get('mag', 6.0))
                        bv = float(props.get('bv', 0.35)) if props.get('bv') is not None else 0.35
                        out.write(pack_star(((ra % 360) + 360) % 360, dec, mag, bv))
                        count += 1
                    except Exception:
                        continue
            if count > 1000:
                print(f'Packed {count:,} stars from {fname} ({os.path.getsize(OUT_PATH)/1e6:.1f} MB)')
                return count
        except Exception as e:
            print(f'Fallback {fname} failed: {e}')
    raise RuntimeError('All star catalog mirrors failed')

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--catalog', choices=['hyg', 'tycho2'], default='tycho2')
    args = ap.parse_args()
    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    try:
        if build_hyg() < 1000:
            build_celestial_cdn()
    except Exception as e:
        print(f'HYG download failed ({e}), switching to jsDelivr CDN...')
        build_celestial_cdn()
