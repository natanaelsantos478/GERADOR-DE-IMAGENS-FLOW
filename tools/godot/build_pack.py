"""Production entry point: the campaign supplies forces and coordinates, never demo defaults."""
import json, math, os, re, sys, time, shutil, hashlib
from pathlib import Path
try:
    import truststore
    truststore.inject_into_ssl()
except ImportError:
    pass
import test_pack

def progress(value, message):
    print(f"PROGRESS {value} {message}", flush=True)

def place_sites(out, data):
    """Structures of the campaign standing in the area (plants, ports, factories...): local metres and their models,
    copied next to the pack so the battle loads them without reaching back into the game."""
    lat0, lon0 = data["lat"], data["lon"]
    m_lat = 111132.954 - 559.822 * math.cos(2 * math.radians(lat0))
    m_lon = 111412.84 * math.cos(math.radians(lat0))
    root = Path(__file__).resolve().parents[2]
    models = next((d for d in (root / "dist" / "models", root / "public" / "models") if d.is_dir()), None)
    sites = []
    for st in data.get("sites") or []:
        model = str(st.get("model", ""))
        if not re.fullmatch(r"[a-z_]+", model):
            continue
        x, z = (st["lon"] - lon0) * m_lon, (lat0 - st["lat"]) * m_lat
        if abs(x) > 5400 or abs(z) > 5400:
            continue
        glb = models / f"{model}.glb" if models else None
        if glb is None or not glb.is_file():
            continue
        (out / "sites").mkdir(exist_ok=True)
        if not (out / "sites" / glb.name).is_file():
            shutil.copy2(glb, out / "sites" / glb.name)
        sites.append({"ref": st["ref"], "model": model, "name": st.get("name", ""), "country": st.get("country"),
                      "x": round(x, 1), "z": round(z, 1), "size": float(st.get("sizeM", 200)), "health": max(0.0, min(1.0, float(st.get("health", 1)))),
                      **({"heading": float(st["heading"])} if isinstance(st.get("heading"), (int, float)) else {})})
    return sites


def game_water(out, meta, data):
    """The campaign's reservoirs and floods crossing the area: the water grid rises there. A lake fills the cells of
    its valley lying below its level (the river at the dam + how high it stands); a flood covers its band with water
    above the ground. Returns the water metadata (None when the place has no water at all)."""
    bands = data.get("water") or []
    wmeta = meta.get("water")
    if not bands:
        return wmeta
    import numpy as np
    span = float(meta["height"]["spanM"]); nh = int(meta["height"]["n"])
    H = np.fromfile(out / meta["height"]["file"], dtype="<f4").reshape(nh, nh)
    n = int(wmeta["n"]) if wmeta else 512
    grid = np.fromfile(out / "water.bin", dtype="<f4").reshape(n, n) if wmeta and (out / "water.bin").is_file() else np.full((n, n), np.nan, "<f4")
    lat0, lon0 = data["lat"], data["lon"]
    m_lat = 111132.954 - 559.822 * math.cos(2 * math.radians(lat0))
    m_lon = 111412.84 * math.cos(math.radians(lat0))
    half = span / 2
    c = (np.arange(n) + 0.5) / n * span - half
    X, Z = np.meshgrid(c, c)
    hi = np.clip(((Z + half) / span * (nh - 1)).round().astype(int), 0, nh - 1)
    hj = np.clip(((X + half) / span * (nh - 1)).round().astype(int), 0, nh - 1)
    G = H[hi, hj]
    def at(x, z):
        i = int(np.clip(round((z + half) / span * (nh - 1)), 0, nh - 1)); j = int(np.clip(round((x + half) / span * (nh - 1)), 0, nh - 1))
        return float(H[i, j])
    touched = 0
    for b in bands:
        pts = [((p[0] - lon0) * m_lon, (lat0 - p[1]) * m_lat) for p in b["pts"]]
        level = float(b.get("level", 1))
        if not any(abs(x) < half + 3000 and abs(z) < half + 3000 for x, z in pts):
            continue
        # distance from every cell to the band's centre line, and the half width at the nearest segment
        D = np.full((n, n), np.inf); W = np.zeros((n, n))
        for k in range(len(pts) - 1):
            (ax, az), (bx, bz) = pts[k], pts[k + 1]
            w = max(b["w"][k], b["w"][k + 1]) * 1000 * max(0.15, level) / 2
            if min(ax, bx) > half + w or max(ax, bx) < -half - w or min(az, bz) > half + w or max(az, bz) < -half - w:
                continue
            dx, dz = bx - ax, bz - az
            L2 = dx * dx + dz * dz or 1e-9
            t = np.clip(((X - ax) * dx + (Z - az) * dz) / L2, 0, 1)
            d = np.hypot(X - (ax + t * dx), Z - (az + t * dz))
            closer = d < D
            D = np.where(closer, d, D); W = np.where(closer, w, W)
        inside = D <= W
        if not inside.any():
            continue
        if b["kind"] == "drained":
            # a lake whose dam broke: its water is gone from the valley (the river's own channel stays)
            if float(b.get("level", 1)) >= 0.5:
                grid = np.where(inside & ~(D <= 60.0), np.nan, grid).astype("<f4")
                touched += int(inside.sum())
            continue
        if b["kind"] == "reservoir":
            # the lake stands at the river's height at the dam plus its rise; it covers what lies below that
            dam = pts[0]
            base = at(*dam) if abs(dam[0]) <= half and abs(dam[1]) <= half else float(np.nanmin(np.where(inside, G, np.nan)))
            lake = base + float(b.get("rise", 20))
            wet = inside & (G < lake)
            surf = np.full((n, n), lake, "<f4")
        else:
            wet = inside
            surf = (G + float(b.get("rise", 2))).astype("<f4")
        grid = np.where(wet, np.fmax(grid, surf), grid).astype("<f4")
        touched += int(wet.sum())
    if not touched:
        return wmeta
    grid.tofile(out / "water.bin")
    print("GAME WATER cells", touched, flush=True)
    return wmeta or {"file": "water.bin", "n": n, "depth": 3.0}


def local_scars(data):
    """Marks earlier battles left here (lon/lat from the campaign) in this battle's local metres."""
    s = data.get("scars") or {}
    lat0, lon0 = data["lat"], data["lon"]
    m_lat = 111132.954 - 559.822 * math.cos(2 * math.radians(lat0))
    m_lon = 111412.84 * math.cos(math.radians(lat0))
    out = {}
    for k in ("craters", "ruins", "burned"):
        rows = []
        for m in s.get(k) or []:
            if not isinstance(m, list) or len(m) < 3 or not all(isinstance(v, (int, float)) for v in m):
                continue
            x, z = (m[0] - lon0) * m_lon, (lat0 - m[1]) * m_lat
            if abs(x) <= 5500 and abs(z) <= 5500:
                rows.append([round(x, 1), round(z, 1)] + [float(v) for v in m[2:]])
        out[k] = rows
    return out


def main():
    source, session = Path(sys.argv[1]), sys.argv[2]
    data = json.loads(source.read_text(encoding="utf-8"))
    out = Path(test_pack.cache_root()) / "packs" / session
    progress(0.02, "Baixando relevo, satélite e dados reais do local")
    # The existing generator retains optional AI inference as opt-in; playing needs no paid API.
    os.environ["MERIDIANO_ENABLE_REGION_AI"] = "0"
    os.environ["MERIDIANO_FAST_MAP"] = "1"
    started = time.monotonic()
    cache = Path(test_pack.cache_root()) / "terrain"
    key = hashlib.sha256(f"geo-v1:{data['lat']:.4f}:{data['lon']:.4f}:11000".encode()).hexdigest()[:20]
    stored = cache / key
    required = ("battle.json", "height.bin", "cover.png", "landcover.png", "tint.png", "world.json")
    optional = ("water.bin",)  # rivers and lakes of the place (absent where there is no water)
    if all((stored / name).is_file() for name in required):
        progress(0.2, "Reutilizando dados geográficos validados; preparando nova batalha")
        out.mkdir(parents=True, exist_ok=True)
        for name in required + optional:
            if (stored / name).is_file():
                shutil.copy2(stored / name, out / name)
    else:
        test_pack.main(str(out), data["lat"], data["lon"], data["name"])
        meta = json.loads((out / "battle.json").read_text(encoding="utf-8"))
        if (out / "height.bin").stat().st_size != int(meta["height"]["n"]) ** 2 * 4:
            raise RuntimeError("Grade de relevo incompleta")
        stored.mkdir(parents=True, exist_ok=True)
        for name in required + optional:
            if (out / name).is_file():
                shutil.copy2(out / name, stored / name)
        (stored / "cache.json").write_text(json.dumps({"format":1,"lat":data["lat"],"lon":data["lon"]}), encoding="utf-8")
    progress(0.90, "Transferindo tropas e condições da campanha")
    metadata_path = out / "battle.json"
    meta = json.loads(metadata_path.read_text(encoding="utf-8"))
    world = json.loads((out / "world.json").read_text(encoding="utf-8"))
    meta["buildingCount"] = len(world.get("buildings", []))
    meta.update({"battle": data["battle"], "time": data["time"], "weather": data["weather"], "session":session, "sites": place_sites(out, data)})
    meta["water"] = game_water(out, meta, data)
    meta["scars"] = local_scars(data)
    # All positions use local metres: +X east, +Z south. Preserve campaign references on every unit.
    metadata_path.write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
    (out / "keep").touch()
    progress(1.0, f"Cenário validado em {time.monotonic()-started:.0f} s")

if __name__ == "__main__":
    main()

