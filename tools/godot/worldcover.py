"""Global rasters read straight from public COGs on AWS Open Data, fetching only the tiles that cover the field:
ESA WorldCover 2021 (10 m land cover, CC-BY 4.0) and Copernicus GLO-30 (30 m relief, free licence, (c) ESA/Airbus).

Only the 1024 px tiles that cover the field are fetched (HTTP range requests, ~10-30 tiles, a few MB).
Classes: 10 tree, 20 shrub, 30 grass, 40 crop, 50 built-up, 60 bare/sparse, 70 snow, 80 water,
90 herbaceous wetland, 95 mangrove, 100 moss/lichen, 0 no data.
"""
import math, ssl, struct, urllib.request, zlib
from concurrent.futures import ThreadPoolExecutor
import numpy as np

URL = 'https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_{ns}{lat:02d}{ew}{lon:03d}_Map.tif'
PX = 1.0 / 12000         # degrees per pixel; each file covers 3 x 3 degrees (36000 px)
try:
    import certifi
    _CTX = ssl.create_default_context(cafile=certifi.where())
except ImportError:
    _CTX = ssl.create_default_context()


def _get(url, a=None, b=None):
    h = {'User-Agent': 'meridiano-tools'}
    if a is not None:
        h['Range'] = f'bytes={a}-{b}'
    for k in range(3):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=60, context=_CTX).read()
        except Exception:
            if k == 2:
                raise


class _Cog:
    """Minimal tiled GeoTIFF reader: classic TIFF, deflate, uint8 or float32, predictor none or floating point."""

    def __init__(self, url):
        self.url = url
        head = _get(url, 0, 65535)
        assert head[:4] == b'II*\x00', 'unexpected TIFF header'
        off = struct.unpack('<I', head[4:8])[0]
        tags = {}
        for i in range(struct.unpack('<H', head[off:off + 2])[0]):
            tag, typ, cnt = struct.unpack('<HHI', head[off + 2 + 12 * i:off + 10 + 12 * i])
            tags[tag] = (typ, cnt, head[off + 10 + 12 * i:off + 14 + 12 * i])
        val = lambda t: struct.unpack('<H' if tags[t][0] == 3 else '<I', tags[t][2][:2 if tags[t][0] == 3 else 4])[0]
        self.w, self.h, self.tw = val(256), val(257), val(322)
        self.float = 339 in tags and val(339) == 3
        self.pred = val(317) if 317 in tags else 1
        assert val(259) == 8 and self.pred in (1, 3), 'expected deflate, no or floating-point predictor'
        dbl = lambda t: struct.unpack(f'<{tags[t][1]}d', head[struct.unpack('<I', tags[t][2])[0]:][:8 * tags[t][1]])
        if 33922 in tags and 33550 in tags:
            tp, sc = dbl(33922), dbl(33550)
            self.x0, self.y0, self.sx, self.sy = tp[3] - tp[0] * sc[0], tp[4] + tp[1] * sc[1], sc[0], sc[1]
            # GeoKey 1025 RasterPixelIsPoint (2): the tie point is a pixel centre, not a corner
            if 34735 in tags:
                k = np.frombuffer(head[struct.unpack('<I', tags[34735][2])[0]:][:2 * tags[34735][1]], '<u2')
                for i in range(4, len(k), 4):
                    if k[i] == 1025 and k[i + 3] == 2:
                        self.x0 -= sc[0] / 2
                        self.y0 += sc[1] / 2
        n = tags[324][1]
        p = struct.unpack('<I', tags[324][2])[0]
        q = struct.unpack('<I', tags[325][2])[0]
        self.offs = np.frombuffer(head[p:p + 4 * n], '<u4')
        self.cnts = np.frombuffer(head[q:q + 4 * n], '<u4')
        self.across = math.ceil(self.w / self.tw)

    def tile(self, tx, ty):
        k = ty * self.across + tx
        o, c = int(self.offs[k]), int(self.cnts[k])
        if c == 0:
            return np.zeros((self.tw, self.tw), np.float32 if self.float else np.uint8)
        raw = np.frombuffer(zlib.decompress(_get(self.url, o, o + c - 1)), np.uint8)
        if not self.float:
            return raw.reshape(self.tw, self.tw)
        b = raw.reshape(self.tw, 4 * self.tw)
        if self.pred == 3:     # byte planes (most significant first), each row differenced byte by byte
            b = np.cumsum(b, axis=1, dtype=np.uint8)
            b = b.reshape(self.tw, 4, self.tw).transpose(0, 2, 1).copy()
            return b.view('>f4')[..., 0].astype(np.float32)
        return b.view('<f4').astype(np.float32)


def read(lat, lon):
    """Class at each (lat, lon) of the given arrays (nearest 10 m pixel). Fetches only the tiles touched."""
    out = np.zeros(lat.shape, np.uint8)
    flat_lat, flat_lon = lat.ravel(), lon.ravel()
    # file origin (south-west corner, multiple of 3 degrees) of every sample
    f_lat = (np.floor(flat_lat / 3) * 3).astype(int)
    f_lon = (np.floor(flat_lon / 3) * 3).astype(int)
    files = {}
    for la, lo in set(zip(f_lat.tolist(), f_lon.tolist())):
        files[(la, lo)] = _Cog(URL.format(ns='N' if la >= 0 else 'S', lat=abs(la), ew='E' if lo >= 0 else 'W', lon=abs(lo)))
    jobs = []
    rows = np.empty(flat_lat.shape, np.int64)
    cols = np.empty(flat_lat.shape, np.int64)
    for (la, lo), cog in files.items():
        sel = (f_lat == la) & (f_lon == lo)
        rows[sel] = np.clip(((la + 3 - flat_lat[sel]) / PX).astype(np.int64), 0, cog.w - 1)
        cols[sel] = np.clip(((flat_lon[sel] - lo) / PX).astype(np.int64), 0, cog.w - 1)
        for ty, tx in set(zip((rows[sel] // cog.tw).tolist(), (cols[sel] // cog.tw).tolist())):
            jobs.append((la, lo, tx, ty))
    with ThreadPoolExecutor(16) as ex:
        tiles = dict(zip(jobs, ex.map(lambda j: files[j[:2]].tile(j[2], j[3]), jobs)))
    res = out.ravel()
    for (la, lo, tx, ty), t in tiles.items():
        tw = files[(la, lo)].tw
        sel = (f_lat == la) & (f_lon == lo) & (rows // tw == ty) & (cols // tw == tx)
        res[sel] = t[rows[sel] - ty * tw, cols[sel] - tx * tw]
    return res.reshape(lat.shape)


# ---------------------------------------------------------------------------------------------------------------
# Relief: Copernicus GLO-30 (30 m, 1 x 1 degree files). Three times finer than the 90 m SRTM behind Terrarium in most
# of the world outside the USA, and without its radar smoothing of ridges and faces.
DEM_URL = ('https://copernicus-dem-30m.s3.amazonaws.com/Copernicus_DSM_COG_10_{ns}{lat:02d}_00_{ew}{lon:03d}_00_DEM/'
           'Copernicus_DSM_COG_10_{ns}{lat:02d}_00_{ew}{lon:03d}_00_DEM.tif')


def _catmull(f):
    return [((-f + 2) * f - 1) * f / 2, ((3 * f - 5) * f * f + 2) / 2, ((-3 * f + 4) * f + 1) * f / 2, (f - 1) * f * f / 2]


def dem(lat, lon):
    """Height (m) at each (lat, lon), bicubic between the 30 m posts. Raises when a file is missing (sea, or one of
    the few countries left out of the public GLO-30): the caller falls back to Terrarium."""
    out = np.zeros(lat.shape, np.float32)
    f_lat, f_lon = np.floor(lat).astype(int), np.floor(lon).astype(int)
    for la, lo in set(zip(f_lat.ravel().tolist(), f_lon.ravel().tolist())):
        cog = _Cog(DEM_URL.format(ns='N' if la >= 0 else 'S', lat=abs(la), ew='E' if lo >= 0 else 'W', lon=abs(lo)))
        sel = (f_lat == la) & (f_lon == lo)
        x = (lon[sel] - cog.x0) / cog.sx - 0.5            # pixel-centre coordinates
        y = (cog.y0 - lat[sel]) / cog.sy - 0.5
        x0, x1 = max(int(x.min()) - 2, 0), min(int(x.max()) + 3, cog.w - 1)
        y0, y1 = max(int(y.min()) - 2, 0), min(int(y.max()) + 3, cog.h - 1)
        tx0, tx1, ty0, ty1 = x0 // cog.tw, x1 // cog.tw, y0 // cog.tw, y1 // cog.tw
        keys = [(tx, ty) for ty in range(ty0, ty1 + 1) for tx in range(tx0, tx1 + 1)]
        with ThreadPoolExecutor(8) as ex:
            got = dict(zip(keys, ex.map(lambda k: cog.tile(*k), keys)))
        mos = np.zeros(((ty1 - ty0 + 1) * cog.tw, (tx1 - tx0 + 1) * cog.tw), np.float32)
        for (tx, ty), t in got.items():
            mos[(ty - ty0) * cog.tw:(ty - ty0 + 1) * cog.tw, (tx - tx0) * cog.tw:(tx - tx0 + 1) * cog.tw] = t
        u, v = x - tx0 * cog.tw, y - ty0 * cog.tw
        iu, iv = np.floor(u).astype(int), np.floor(v).astype(int)
        wu, wv = _catmull(u - iu), _catmull(v - iv)
        # last tile row/column of a file is only partly filled: never read past the real data
        hmax = min(mos.shape[0], cog.h - ty0 * cog.tw) - 1
        wmax = min(mos.shape[1], cog.w - tx0 * cog.tw) - 1
        acc = np.zeros(u.shape, np.float32)
        for j in range(4):
            row = np.zeros(u.shape, np.float32)
            for i in range(4):
                row += wu[i] * mos[np.clip(iv + j - 1, 0, hmax), np.clip(iu + i - 1, 0, wmax)]
            acc += wv[j] * row
        out[sel] = acc
    return out


# ---------------------------------------------------------------------------------------------------------------
# Climate: Köppen-Geiger class from 10 years of ERA5 daily means (Open-Meteo archive, free, no key, one request).
# WorldCover says WHAT covers the ground (tree, crop, bare); the climate says WHICH kind (palm vs pine, sand vs mud).
ARCHIVE = ('https://archive-api.open-meteo.com/v1/archive?latitude={lat:.4f}&longitude={lon:.4f}'
           '&start_date=2014-01-01&end_date=2023-12-31&daily=temperature_2m_mean,precipitation_sum&timezone=UTC')
# Köppen first letter -> biome group used by the game
GROUP = {'A': 'tropical', 'B': 'arid', 'C': 'temperate', 'D': 'boreal', 'E': 'polar'}


def climate(lat, lon):
    """{'koppen': 'BWh', 'group': 'arid', 't_mean', 't_hot', 't_cold', 'rain_mm'} (Peel et al. 2007 rules)."""
    import json
    d = json.loads(_get(ARCHIVE.format(lat=lat, lon=lon)))['daily']
    month = np.array([int(s[5:7]) for s in d['time']])
    t = np.array([np.nan if v is None else v for v in d['temperature_2m_mean']], float)
    p = np.array([0.0 if v is None else v for v in d['precipitation_sum']], float)
    years = len(d['time']) / 365.25
    T = np.array([np.nanmean(t[month == m]) for m in range(1, 13)])
    P = np.array([p[month == m].sum() / years for m in range(1, 13)])
    mat, map_ = float(T.mean()), float(P.sum())
    summer = np.arange(3, 9) if lat >= 0 else np.r_[0:3, 9:12]          # Apr-Sep in the north, Oct-Mar in the south
    winter = np.setdiff1d(np.arange(12), summer)
    ps, pw = P[summer].sum(), P[winter].sum()
    pth = 2 * mat + (28 if ps >= 0.7 * map_ else 0 if pw >= 0.7 * map_ else 14)
    hot, cold = float(T.max()), float(T.min())
    if hot < 10:
        k = 'ET' if hot > 0 else 'EF'
    elif map_ < 10 * pth:
        k = ('BW' if map_ < 5 * pth else 'BS') + ('h' if mat >= 18 else 'k')
    elif cold >= 18:
        k = 'Af' if P.min() >= 60 else 'Am' if P.min() >= 100 - map_ / 25 else 'Aw'
    else:
        k = 'C' if cold > 0 else 'D'
        dry_s = P[summer].min() < 40 and P[summer].min() < P[winter].max() / 3
        dry_w = P[winter].min() < P[summer].max() / 10
        k += 's' if dry_s else 'w' if dry_w else 'f'
        warm = int((T > 10).sum())
        k += 'a' if hot >= 22 else 'b' if warm >= 4 else 'c'
    g = GROUP[k[0]]
    if k[:2] == 'Cs':
        g = 'mediterranean'
    return {'koppen': k, 'group': g, 't_mean': round(mat, 1), 't_hot': round(hot, 1), 't_cold': round(cold, 1), 'rain_mm': round(map_)}
