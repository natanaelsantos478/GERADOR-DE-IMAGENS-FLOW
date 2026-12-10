# dams.json a partir de facilities.json (06_facilities.py): as barragens reais que o jogo usa como sinal de rio
# com represa (regras de construção, hidrelétricas). size: 2 = barragem com 1 km ou mais, 1 = 0,3 a 1 km.
import json, os
from common import DATA
src = json.load(open(os.path.join(DATA, "facilities.json"), encoding="utf-8"))["cols"]
keep = [i for i, k in enumerate(src["kind"]) if k == "dam"]
cols = {k: [src[k][i] for i in keep] for k in ("name", "lon", "lat", "size", "iso3")}
cols["name"] = ["" if (n or "").strip() in ("", "?") else n for n in cols["name"]]
with open(os.path.join(DATA, "dams.json"), "w", encoding="utf-8") as f:
    json.dump({"n": len(keep), "cols": cols}, f, ensure_ascii=False, separators=(",", ":"))
print(len(keep), "barragens", os.path.getsize(os.path.join(DATA, "dams.json")) // 1024, "KB")
