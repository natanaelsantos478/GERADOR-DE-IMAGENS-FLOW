"""ESA WorldCover 2021 (10 m, global, CC-BY 4.0) read straight from the public COGs on AWS Open Data.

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
    """Minimal reader for the WorldCover GeoTIFFs: classic TIFF, uint8, deflate, no predictor, 1024 px tiles."""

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
        self.w, self.tw = val(256), val(322)
        assert val(259) == 8 and val(317) == 1, 'expected deflate without predictor'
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
            return np.zeros((self.tw, self.tw), np.uint8)
        return np.frombuffer(zlib.decompress(_get(self.url, o, o + c - 1)), np.uint8).reshape(self.tw, self.tw)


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
