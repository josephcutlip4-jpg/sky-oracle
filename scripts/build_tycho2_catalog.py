#!/usr/bin/env python3
import argparse
import csv
import gzip
import json
import math
import os
import re
import shutil
import struct
import subprocess
import urllib.request

RES_DIR = os.path.join(
    os.path.dirname(os.path.abspath(__file__)),
    "..",
    "SkyGuide",
    "Resources",
)
OUT_PATH = os.path.join(RES_DIR, "tycho2_stars.bin")
CONST_PATH = os.path.join(RES_DIR, "constellations_88.json")
DEG = math.pi / 180.0
MIN_STARS = 2_000_000


def pack_star(ra_deg, dec_deg, mag, bv):
    r = ra_deg * DEG
    d = dec_deg * DEG
    cd = math.cos(d)
    return struct.pack("<5f", cd * math.cos(r), cd * math.sin(r), math.sin(d), mag, bv)


def find_athyg_parts(repo_dir):
    search_root = os.path.join(repo_dir, "data")
    if not os.path.isdir(search_root):
        search_root = repo_dir

    all_gz = []
    for root, _, files in os.walk(search_root):
        for fn in files:
            low = fn.lower()
            if low.endswith(".csv.gz") and "athyg" in low:
                all_gz.append(os.path.join(root, fn))

    if not all_gz:
        for root, _, files in os.walk(search_root):
            for fn in files:
                if fn.lower().endswith(".csv.gz"):
                    all_gz.append(os.path.join(root, fn))

    current_gz = [p for p in all_gz if "/current/" in p.replace("\\", "/").lower()]
    if current_gz:
        return sorted(current_gz)

    groups = {}
    for p in all_gz:
        base = os.path.basename(p).lower()
        stem = re.sub(r"[-_.]?\d+\.csv\.gz$", "", base)
        groups.setdefault((os.path.dirname(p), stem), []).append(p)

    if not groups:
        return []

    best_key = max(
        groups.keys(),
        key=lambda k: (
            [int(n) for n in re.findall(r"\d+", k[1])],
            sum(os.path.getsize(p) for p in groups[k]),
        ),
    )
    return sorted(groups[best_key])


def ensure_lfs_fetched(repo_dir, parts):
    if not parts or all(os.path.getsize(p) > 4096 for p in parts):
        return
    print("Detected Git LFS pointers; pulling real AT-HYG star data...")
    if not shutil.which("git-lfs"):
        subprocess.run(["brew", "install", "git-lfs"], check=True)
    subprocess.run(["git", "lfs", "install"], cwd=repo_dir, check=True)
    subprocess.run(["git", "lfs", "pull"], cwd=repo_dir, check=True)


def build_athyg():
    repo_dir = "/tmp/athyg_repo"
    if os.path.exists(repo_dir):
        shutil.rmtree(repo_dir)

    print("Cloning AT-HYG (2.43M+ Tycho-2 + Hipparcos + Gaia stars) from Codeberg...")
    subprocess.run(
        ["git", "clone", "--depth", "1", "https://codeberg.org/astronexus/athyg.git", repo_dir],
        check=True,
    )

    parts = find_athyg_parts(repo_dir)
    if not parts:
        raise RuntimeError("No .csv.gz catalog files found in AT-HYG repository")

    ensure_lfs_fetched(repo_dir, parts)
    print(f"Found {len(parts)} AT-HYG part(s): {[os.path.basename(p) for p in parts]}")

    count = 0
    with open(OUT_PATH, "wb") as out:
        for i, path in enumerate(parts, 1):
            print(f"[{i}/{len(parts)}] Packing {os.path.basename(path)} ({os.path.getsize(path)/1e6:.1f} MB)...")
            with gzip.open(path, "rt", encoding="utf-8", errors="ignore") as f:
                reader = csv.DictReader(f)
                for row in reader:
                    try:
                        ra_s = row.get("ra")
                        dec_s = row.get("dec")
                        mag_s = row.get("mag")
                        if not ra_s or not dec_s or not mag_s:
                            continue
                        mag = float(mag_s)
                        if mag < -2.0:
                            continue
                        ci_s = row.get("ci")
                        bv = float(ci_s) if ci_s else 0.35
                        out.write(pack_star(float(ra_s) * 15.0, float(dec_s), mag, bv))
                        count += 1
                    except Exception:
                        continue

    size_mb = os.path.getsize(OUT_PATH) / 1e6
    print(f"Packed {count:,} AT-HYG stars into {OUT_PATH} ({size_mb:.1f} MB)")
    if count < MIN_STARS:
        raise RuntimeError(f"Expected >= {MIN_STARS:,} stars, only packed {count:,}")
    return count


def build_vizier_tycho2():
    base = "https://vizier.cfa.harvard.edu/ftp/cats/I/259/"
    count = 0
    with open(OUT_PATH, "wb") as out:
        for idx in range(20):
            fname = f"tyc2.dat.{idx:02d}.gz"
            tmp = f"/tmp/{fname}"
            print(f"[{idx+1}/20] Downloading {base + fname}...")
            req = urllib.request.Request(base + fname, headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=60) as resp, open(tmp, "wb") as dst:
                shutil.copyfileobj(resp, dst)
            with gzip.open(tmp, "rt", encoding="ascii", errors="ignore") as f:
                for line in f:
                    try:
                        ra_s = line[15:27].strip()
                        dec_s = line[28:40].strip()
                        vt_s = line[123:129].strip()
                        bt_s = line[110:116].strip()
                        if not ra_s or not dec_s or not vt_s:
                            continue
                        vt = float(vt_s)
                        bt = float(bt_s) if bt_s else vt + 0.5
                        out.write(pack_star(float(ra_s), float(dec_s), vt - 0.090 * (bt - vt), 0.85 * (bt - vt)))
                        count += 1
                    except Exception:
                        continue

    size_mb = os.path.getsize(OUT_PATH) / 1e6
    print(f"Packed {count:,} Tycho-2 stars into {OUT_PATH} ({size_mb:.1f} MB)")
    if count < MIN_STARS:
        raise RuntimeError(f"Expected >= {MIN_STARS:,} stars, only packed {count:,}")
    return count


def pack_all_88_constellations():
    base = "https://cdn.jsdelivr.net/npm/d3-celestial@0.7.35/data/"
    try:
        req_l = urllib.request.Request(base + "constellations.lines.json", headers={"User-Agent": "Mozilla/5.0"})
        req_c = urllib.request.Request(base + "constellations.json", headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req_l, timeout=30) as rl:
            lines_j = json.loads(rl.read().decode("utf-8"))
        with urllib.request.urlopen(req_c, timeout=30) as rc:
            labels_j = json.loads(rc.read().decode("utf-8"))

        label_map = {}
        for feat in labels_j.get("features", []):
            cid = str(feat.get("id", ""))
            props = feat.get("properties") or {}
            coords = (feat.get("geometry") or {}).get("coordinates") or [0.0, 0.0]
            label_map[cid] = {
                "name": props.get("name") or cid,
                "ra": ((float(coords[0]) % 360.0) + 360.0) % 360.0,
                "dec": float(coords[1]),
            }

        out_list = []
        for feat in lines_j.get("features", []):
            cid = str(feat.get("id", ""))
            meta = label_map.get(cid, {"name": cid, "ra": 0.0, "dec": 0.0})
            raw_lines = (feat.get("geometry") or {}).get("coordinates") or []
            polylines = []
            for seg in raw_lines:
                pts = []
                for pt in seg:
                    ra = ((float(pt[0]) % 360.0) + 360.0) % 360.0
                    dec = float(pt[1])
                    pts.append([round(ra, 4), round(dec, 4)])
                if len(pts) >= 2:
                    polylines.append(pts)
            out_list.append({
                "id": cid,
                "name": meta["name"],
                "ra": round(meta["ra"], 4),
                "dec": round(meta["dec"], 4),
                "lines": polylines,
            })

        with open(CONST_PATH, "w", encoding="utf-8") as f:
            json.dump(out_list, f, separators=(",", ":"))
        print(f"Packed {len(out_list)} IAU constellations into {CONST_PATH} ({os.path.getsize(CONST_PATH)/1e3:.1f} KB)")
    except Exception as e:
        print(f"Warning: could not fetch 88 constellations ({e}); app will use built-in fallback.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--catalog", default="tycho2")
    ap.parse_args()
    os.makedirs(RES_DIR, exist_ok=True)
    try:
        build_athyg()
    except Exception as e:
        print(f"AT-HYG fetch failed ({e}); trying Harvard VizieR Tycho-2 mirror...")
        build_vizier_tycho2()
    pack_all_88_constellations()


if __name__ == "__main__":
    main()
