# rivers.json a partir do HydroRIVERS v1.0 (HydroSHEDS, WWF): rios com vazão média de 50 m³/s ou mais, juntados em
# cursos contínuos (de uma confluência à seguinte), traçado simplificado (~1 km) e coordenadas inteiras em milésimos de
# grau, cada uma relativa à anterior. Usados pelas regras de construção (hidrelétrica pela vazão real, água para
# resfriamento), pelas represas e pelas enchentes.
# Licença: HydroSHEDS License Agreement (WWF) — uso comercial permitido integrado a um produto, com EULA e a
# atribuição do Exhibit B (desktop/LICENCA.txt, public/data/SOURCES.geo.md).
# Requer: pyshp. Baixa HydroRIVERS_v10_shp.zip (544 MB) para tools/.cache/hydro.
import json, os, sys, urllib.request, zipfile, collections
import shapefile
sys.setrecursionlimit(200000)
from common import DATA, HERE
QMIN = 50.0
TOL = 0.008          # Douglas-Peucker, graus (~0,9 km)
URL = "https://data.hydrosheds.org/file/HydroRIVERS/HydroRIVERS_v10_shp.zip"
CACHE = os.path.join(HERE, "..", ".cache", "hydro")
os.makedirs(CACHE, exist_ok=True)
zpath = os.path.join(CACHE, "HydroRIVERS_v10_shp.zip")
shp = os.path.join(CACHE, "HydroRIVERS_v10_shp", "HydroRIVERS_v10")
if not os.path.exists(shp + ".shp"):
    if not os.path.exists(zpath):
        urllib.request.urlretrieve(URL, zpath)
    zipfile.ZipFile(zpath).extractall(CACHE)

r = shapefile.Reader(shp)
names = [f[0] for f in r.fields[1:]]
iid, inext, iq = names.index("HYRIV_ID"), names.index("NEXT_DOWN"), names.index("DIS_AV_CMS")
reach = {}   # id -> (next, q, [(lon,lat),...])
for i, rec in enumerate(r.iterRecords()):
    if rec[iq] >= QMIN:
        reach[rec[iid]] = [rec[inext], float(rec[iq]), i]
for rid, v in reach.items():
    v[2] = r.shape(v[2]).points
print("trechos", len(reach), file=sys.stderr)

ups = collections.Counter(v[0] for v in reach.values() if v[0] in reach)
def starts_chain(rid):
    return ups.get(rid, 0) != 1
def dp(pts, tol):
    if len(pts) < 3: return pts
    a, b = pts[0], pts[-1]
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = (dx * dx + dy * dy) ** 0.5 or 1e-12
    k, dmax = 0, -1.0
    for i in range(1, len(pts) - 1):
        d = abs(dy * (pts[i][0] - a[0]) - dx * (pts[i][1] - a[1])) / n
        if d > dmax: k, dmax = i, d
    if dmax <= tol: return [a, b]
    return dp(pts[:k + 1], tol)[:-1] + dp(pts[k:], tol)

chains, chain_of_head = [], {}
for rid in reach:
    if not starts_chain(rid): continue
    ids, cur = [rid], reach[rid][0]
    while cur in reach and not starts_chain(cur):
        ids.append(cur); cur = reach[cur][0]
    chain_of_head[rid] = len(chains)
    chains.append((ids, cur if cur in reach else 0))
q0, q1, nxt, start, ln, flat = [], [], [], [], [], []
lx = ly = 0
for ids, down in chains:
    pts = []
    for rid in ids:
        p = reach[rid][2]
        pts.extend(p if not pts else p[1:])
    pts = dp(pts, TOL)
    q0.append(round(reach[ids[0]][1])); q1.append(round(reach[ids[-1]][1]))
    nxt.append(chain_of_head.get(down, -1))
    start.append(len(flat) // 2); ln.append(len(pts))
    for x, y in pts:
        ix, iy = round(x * 1000), round(y * 1000)
        flat.append(ix - lx); flat.append(iy - ly); lx, ly = ix, iy
out = {"n": len(chains), "qmin": QMIN, "scale": 1000, "q0": q0, "q1": q1, "next": nxt, "start": start, "len": ln, "pts": flat,
       "source": "HydroRIVERS v1.0 (Lehner & Grill 2013), HydroSHEDS v1 © WWF 2006-2022, used under license"}
with open(os.path.join(DATA, "rivers.json"), "w", encoding="utf-8") as f:
    json.dump(out, f, separators=(",", ":"))
print(len(chains), "cursos", len(flat) // 2, "pontos", os.path.getsize(os.path.join(DATA, "rivers.json")) // 1024, "KB")
