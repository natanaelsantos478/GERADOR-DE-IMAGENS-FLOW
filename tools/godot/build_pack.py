"""Production entry point: the campaign supplies forces and coordinates, never demo defaults."""
import json, os, sys, time, shutil, hashlib
from pathlib import Path
try:
    import truststore
    truststore.inject_into_ssl()
except ImportError:
    pass
import test_pack

def progress(value, message):
    print(f"PROGRESS {value} {message}", flush=True)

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
    if all((stored / name).is_file() for name in required):
        progress(0.2, "Reutilizando dados geográficos validados; preparando nova batalha")
        out.mkdir(parents=True, exist_ok=True)
        for name in required:
            shutil.copy2(stored / name, out / name)
    else:
        test_pack.main(str(out), data["lat"], data["lon"], data["name"])
        meta = json.loads((out / "battle.json").read_text(encoding="utf-8"))
        if (out / "height.bin").stat().st_size != int(meta["height"]["n"]) ** 2 * 4:
            raise RuntimeError("Grade de relevo incompleta")
        stored.mkdir(parents=True, exist_ok=True)
        for name in required:
            shutil.copy2(out / name, stored / name)
        (stored / "cache.json").write_text(json.dumps({"format":1,"lat":data["lat"],"lon":data["lon"]}), encoding="utf-8")
    progress(0.90, "Transferindo tropas e condições da campanha")
    metadata_path = out / "battle.json"
    meta = json.loads(metadata_path.read_text(encoding="utf-8"))
    world = json.loads((out / "world.json").read_text(encoding="utf-8"))
    meta["buildingCount"] = len(world.get("buildings", []))
    meta.update({"battle": data["battle"], "time": data["time"], "weather": data["weather"], "session":session})
    # All positions use local metres: +X east, +Z south. Preserve campaign references on every unit.
    metadata_path.write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
    (out / "keep").touch()
    progress(1.0, f"Cenário validado em {time.monotonic()-started:.0f} s")

if __name__ == "__main__":
    main()

