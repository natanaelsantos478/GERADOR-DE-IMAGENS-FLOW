"""Rasterises Natural Earth 1:10m rivers and lake centrelines (public domain) into src/sim/economy/rivers.data.ts.

Usage (python 3, no extra packages):
  curl -L -o rivers10.geojson https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_10m_rivers_lake_centerlines.geojson
  python tools/rivers/rasterize.py rivers10.geojson src/sim/economy/rivers.data.ts
Grid: 0.1° (3600 × 1800), row 0 = north, column 0 = lon -180. Size per cell: scalerank <= 3 large (3), <= 6 medium (2),
else small (1). Encoding: sorted cell indices, LEB128 varints of ((index - previous - 1) * 4 + size), base64.
"""
import base64, json, math, sys

RES = 0.1
W, H = int(round(360 / RES)), int(round(180 / RES))


def size_of(sr):
    sr = 9 if sr is None else sr
    return 3 if sr <= 3 else 2 if sr <= 6 else 1


def main(src, dst):
    j = json.load(open(src, encoding='utf-8'))
    cells = {}
    for ft in j['features']:
        g, s = ft['geometry'], size_of(ft['properties'].get('scalerank'))
        lines = g['coordinates'] if g['type'] == 'MultiLineString' else [g['coordinates']]
        for ln in lines:
            for (x0, y0), (x1, y1) in zip(ln, ln[1:]):
                n = max(1, int(math.hypot(x1 - x0, y1 - y0) / (RES / 3)) + 1)
                for k in range(n + 1):
                    t = k / n
                    lon, lat = x0 + (x1 - x0) * t, y0 + (y1 - y0) * t
                    cx = int((lon + 180) / RES) % W
                    cy = min(H - 1, max(0, int((90 - lat) / RES)))
                    i = cy * W + cx
                    if cells.get(i, 0) < s:
                        cells[i] = s
    buf, prev = bytearray(), -1
    for i in sorted(cells):
        v = (i - prev - 1) * 4 + cells[i]
        prev = i
        while True:
            b = v & 0x7F
            v >>= 7
            if v:
                buf.append(b | 0x80)
            else:
                buf.append(b)
                break
    data = base64.b64encode(bytes(buf)).decode()
    body = ' +\n'.join(f"  '{data[i:i + 120]}'" for i in range(0, len(data), 120))
    open(dst, 'w', encoding='utf-8', newline='\n').write(f"""/**
 * Rivers and lake centrelines of Natural Earth 1:10m (public domain, naturalearthdata.com), rasterised by
 * tools/rivers (see public/data/SOURCES.geo.md) on a {W}×{H} grid (0.1°, row 0 = north, column 0 = lon −180).
 * `data` is base64 of sorted cell indices as LEB128 varints of ((index − previous − 1) × 4 + size),
 * size 1 = small, 2 = medium, 3 = large river ({len(cells)} cells).
 */
export const RIVERS = {{
  w: {W},
  h: {H},
  data:
{body},
}};
""")
    print(len(cells), 'cells,', len(data), 'base64 chars')


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
