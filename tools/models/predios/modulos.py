"""Facade modules cut from an artist building model (called by preparar_predio.py inside Blender).

The game builds every footprint the model cannot cover whole (L / T / courtyard shapes, curves, odd sizes) with
these pieces: along each wall of the exact OSM outline it repeats the model's facade bay, and it stacks its
storeys up to the exact height, so the outline and the height are the real ones and the look is the artist's.

The model arrives turned with its long side along X, base centred at the origin, metres. Each long facade
(A = the -Y side, B = the +Y side) is read on a grid of rays shot at it:
  - depth from the bounding plane, the hit's colour (texture under the hit's UV, or the material colour) and
    whether its material is glass give an "opening" map (windows, doors, recesses);
  - the storey height is the strongest repeat of that map up the facade (2.6 - 4.8 m), the floor lines sit on
    the solid bands between window rows; the bay width is the strongest repeat along it (1.8 - 9 m), bay limits
    on the solid piers between windows. A facade with no clear repeat is kept as one panel.
Pieces (thin slabs: from the outermost relief to 0.9 m behind the wall plane):
  <S>_g ground storey bay, <S>_m typical storey bay, <S>_t top (last storey and parapet / eave), <S>_d the
  ground bay with the entrance. Each piece has its origin at the bay's left end, on the wall plane, at the
  band's bottom; in Godot X runs along the wall, Y up, +Z out of the building.
"""
import bmesh, bpy, math
import numpy as np
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree

SLAB_BEHIND = 0.9          # slab depth kept behind the wall plane (window recesses)


def _image_of(mat):
    """The image feeding the material's base colour, if any."""
    if mat is None or not mat.use_nodes:
        return None
    out = [n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED']
    if not out:
        return None
    stack, seen = [out[0].inputs['Base Color']], set()
    while stack:
        sock = stack.pop()
        for l in sock.links:
            n = l.from_node
            if n.name in seen:
                continue
            seen.add(n.name)
            if n.type == 'TEX_IMAGE' and n.image is not None:
                return n.image
            stack.extend(n.inputs)
    return None


def _base_colour(mat):
    if mat is None:
        return (0.6, 0.6, 0.6)
    if mat.use_nodes:
        for n in mat.node_tree.nodes:
            if n.type == 'BSDF_PRINCIPLED':
                c = n.inputs['Base Color'].default_value
                return (c[0], c[1], c[2])
    c = mat.diffuse_color
    return (c[0], c[1], c[2])


def _is_glass(mat):
    if mat is None:
        return False
    if any(k in mat.name.lower() for k in ('glass', 'window', 'vidro', 'janela', 'vitre', 'glas', 'fenster')):
        return True
    if mat.use_nodes:
        for n in mat.node_tree.nodes:
            if n.type == 'BSDF_PRINCIPLED':
                a = n.inputs.get('Alpha')
                t = n.inputs.get('Transmission Weight') or n.inputs.get('Transmission')
                if (a is not None and not a.links and a.default_value < 0.7) or \
                        (t is not None and not t.links and t.default_value > 0.5):
                    return True
    return mat.blend_method in ('BLEND',) if hasattr(mat, 'blend_method') else False


class _Sampler:
    """Colour of the model where a ray hits it (texture under the UV, else the material colour)."""

    def __init__(self, ob):
        self.bm = bmesh.new()
        self.bm.from_mesh(ob.data)
        bmesh.ops.triangulate(self.bm, faces=self.bm.faces[:])
        self.bm.faces.ensure_lookup_table()
        self.uv = self.bm.loops.layers.uv.active
        self.tree = BVHTree.FromBMesh(self.bm)
        self.mats = [s.material for s in ob.material_slots]
        self.img = {}
        for i, m in enumerate(self.mats):
            im = _image_of(m)
            if im is not None and im.size[0] > 0:
                try:
                    buf = np.empty(im.size[0] * im.size[1] * 4, dtype=np.float32)
                    im.pixels.foreach_get(buf)
                    self.img[i] = buf.reshape(im.size[1], im.size[0], 4)
                except Exception:
                    pass
        self.col = [_base_colour(m) for m in self.mats] or [(0.6, 0.6, 0.6)]
        self.glass = [_is_glass(m) for m in self.mats] or [False]

    def hit(self, origin, direction, dist):
        loc, nrm, idx, d = self.tree.ray_cast(origin, direction, dist)
        if loc is None:
            return None
        f = self.bm.faces[idx]
        mi = min(f.material_index, len(self.col) - 1)
        lum = None
        if mi in self.img and self.uv is not None:
            a, b, c = (l.vert.co for l in f.loops)
            w = _bary(loc, a, b, c)
            uv = sum((l[self.uv].uv * wk for l, wk in zip(f.loops, w)), Vector((0.0, 0.0)))
            px = self.img[mi]
            x = int((uv.x % 1.0) * (px.shape[1] - 1))
            y = int((uv.y % 1.0) * (px.shape[0] - 1))
            p = px[y, x]
            lum = 0.3 * p[0] + 0.59 * p[1] + 0.11 * p[2]
        if lum is None:
            c = self.col[mi]
            lum = 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]
        return d, nrm, lum, self.glass[mi] if mi < len(self.glass) else False

    def free(self):
        self.bm.free()


def _bary(p, a, b, c):
    v0, v1, v2 = b - a, c - a, p - a
    d00, d01, d11 = v0.dot(v0), v0.dot(v1), v1.dot(v1)
    d20, d21 = v2.dot(v0), v2.dot(v1)
    den = d00 * d11 - d01 * d01
    if abs(den) < 1e-12:
        return (1.0, 0.0, 0.0)
    v = (d11 * d20 - d01 * d21) / den
    w = (d00 * d21 - d01 * d20) / den
    return (1.0 - v - w, v, w)


def _period(sig, step, lo, hi):
    """Strongest repeat of a 1D signal between lo and hi metres: (period, strength 0..1)."""
    s = np.asarray(sig, dtype=np.float64)
    s = s - s.mean()
    den = (s * s).sum()
    if den < 1e-9 or len(s) < 4:
        return 0.0, 0.0

    def ac(lag):
        if lag < 1 or lag >= len(s) - 1:
            return 0.0
        return (s[:-lag] * s[lag:]).sum() / den * len(s) / (len(s) - lag)

    best, bl = 0.0, 0
    for lag in range(max(1, int(lo / step)), min(len(s) - 2, int(hi / step)) + 1):
        c = ac(lag)
        if c > best:
            best, bl = c, lag
    if bl == 0:
        return 0.0, 0.0
    # a multiple of the true period scores alike: take the shortest lag scoring within 85 % of the best
    for lag in range(max(1, int(lo / step)), bl):
        if ac(lag) > best * 0.85 and bl % lag in (0, 1, lag - 1):
            bl = lag
            break
    # below the grid step: the peak of a parabola through the three lags around it
    a, b, c = ac(bl - 1), ac(bl), ac(bl + 1)
    k = a - 2 * b + c
    off = 0.5 * (a - c) / k if abs(k) > 1e-9 else 0.0
    return (bl + max(-0.5, min(0.5, off))) * step, float(best)


def _phase(open_sig, step, period, lo, hi):
    """Offset of the repeating lines (floor slabs / piers) that fall on the most solid places."""
    n = max(1, int(round(period / step)))
    best, ph = 1e9, 0
    for k in range(n):
        idx = [i for i in range(k, len(open_sig), n) if lo <= i * step <= hi]
        if not idx:
            continue
        v = float(np.mean([open_sig[i] for i in idx]))
        if v < best:
            best, ph = v, k
    return ph * step


def _read_face(S, W, D, H, side):
    """Opening map of one long facade: rows z (bottom up), columns x (left to right seen from outside)."""
    step = max(0.08, max(W, H) / 300.0)
    nx, nz = max(4, int(W / step)), max(4, int(H / step))
    sgn = -1.0 if side == 'A' else 1.0
    depth = np.full((nz, nx), np.nan)
    lum = np.full((nz, nx), np.nan)
    glass = np.zeros((nz, nx), dtype=bool)
    roofish = np.zeros((nz, nx), dtype=bool)
    for j in range(nz):
        z = (j + 0.5) * step
        for i in range(nx):
            # seen from outside, left to right: on side A that is +X, on side B -X
            x = (i + 0.5) * step - W / 2
            if side == 'B':
                x = -x
            r = S.hit(Vector((x, sgn * (D / 2 + 1.0), z)), Vector((0, -sgn, 0)), D + 2.0)
            if r is None:
                continue
            d, nrm, l, g = r
            depth[j, i] = d - 1.0
            lum[j, i] = l
            glass[j, i] = g
            roofish[j, i] = abs(nrm.z) > 0.5
    return step, depth, lum, glass, roofish


def _analyse(S, W, D, H, roof, side):
    step, depth, lum, glass, roofish = _read_face(S, W, D, H, side)
    facing = ~np.isnan(depth) & ~roofish
    if facing.sum() < 20:
        return None
    w0 = float(np.nanmedian(depth[facing]))
    wallish = facing & (depth < w0 + 1.5)
    rows = wallish.mean(axis=1)
    top_rows = np.where(rows > 0.5)[0]
    if len(top_rows) == 0:
        return None
    eave = (top_rows.max() + 1) * step
    top_z = H if roof == 'flat' else eave
    ml = float(np.nanmedian(lum[facing])) if np.isfinite(lum[facing]).any() else 0.5
    opening = facing & ((depth > w0 + 0.12) | glass | (lum < ml * 0.55))
    # a hole straight through (no hit) inside the facade is an opening too (open windows, arcades)
    opening |= np.isnan(depth) & (np.arange(depth.shape[0])[:, None] * step < eave)
    op = opening.astype(np.float64)
    nz, nx = op.shape
    c0, c1 = int(nx * 0.15), max(int(nx * 0.85), int(nx * 0.15) + 1)
    rsig = op[:int(eave / step), c0:c1].mean(axis=1)
    # storeys
    f, fs = _period(rsig, step, 2.6, 4.8) if eave > 5.5 else (0.0, 0.0)
    if fs < 0.25:
        storeys = max(1, round(eave / 3.1))
        f = eave / storeys
        lines = [f * k for k in range(1, storeys)]
    else:
        ph = _phase(rsig, step, f, 2.2, eave - 1.0)
        lines = [ph + f * k for k in range(0, int(eave / f) + 2) if 2.4 <= ph + f * k <= top_z - 1.0]
    if not lines:
        g, mid, t0 = top_z, None, top_z
    else:
        g = lines[0]
        t0 = lines[-1]
        k = len(lines) // 2
        if k < len(lines) - 1:
            mid = (lines[k], lines[k + 1])
        elif t0 - g >= f * 0.8:
            mid = (t0 - f, t0)
        else:
            mid = None
    # bays, read on the typical storey (or the ground one)
    zb = mid if mid else (0.3, g)
    csig = op[int(zb[0] / step):max(int(zb[1] / step), int(zb[0] / step) + 1), :].mean(axis=0)
    b, bs = _period(csig, step, 1.8, min(9.0, W / 2.0)) if W > 6.0 else (0.0, 0.0)
    panel = bs < 0.25 or b <= 0.0
    if panel:
        bays = [(0.0, W)]
    else:
        ps = _phase(csig, step, b, 0.0, W)
        edges = [ps + b * k for k in range(-1, int(W / b) + 2)]
        bays = [(e, e + b) for e in edges if e >= -0.01 and e + b <= W + 0.01]
        if not bays:
            panel, bays = True, [(0.0, W)]
    # the bay for every storey: the middle one; the entrance: the ground bay most open down at the floor
    inner = bays[1:-1] if len(bays) > 2 else bays
    main = inner[len(inner) // 2]
    low = op[int(0.2 / step):max(int(1.2 / step), 1), :]
    door_score = [float(low[:, int(x0 / step):max(int(x1 / step), int(x0 / step) + 1)].mean()) for x0, x1 in bays]
    di = int(np.argmax(door_score))
    gi = int(np.argmin([door_score[bays.index(x)] for x in inner]))
    ground = inner[gi]
    door = bays[di] if not panel and door_score[di] > 0.25 and door_score[di] > door_score[bays.index(ground)] + 0.15 else None
    return {'w0': w0, 'step': step, 'eave': eave, 'top': top_z, 'g': g, 'mid': mid, 't0': t0, 'f': f,
            'bay': main, 'ground': ground, 'door': door, 'panel': panel}


def _cut(ob, side, W, D, w0, x0, x1, z0, z1, name):
    """Copy of the slab x0..x1 (metres from the facade's left end seen from outside), z0..z1, from the outer
    relief to SLAB_BEHIND behind the wall plane. Side B is turned half round first, so both face -Y."""
    bm = bmesh.new()
    bm.from_mesh(ob.data)
    if side == 'B':
        bm.transform(Matrix.Rotation(math.pi, 4, 'Z'))
    xa, xb = x0 - W / 2, x1 - W / 2
    yw = -D / 2 + w0
    for co, no, inner in (((xa, 0, 0), (1, 0, 0), False), ((xb, 0, 0), (1, 0, 0), True),
                          ((0, 0, z0), (0, 0, 1), False), ((0, 0, z1), (0, 0, 1), True),
                          ((0, yw + SLAB_BEHIND, 0), (0, 1, 0), True)):
        geom = bm.verts[:] + bm.edges[:] + bm.faces[:]
        bmesh.ops.bisect_plane(bm, geom=geom, plane_co=co, plane_no=no, clear_outer=inner, clear_inner=not inner)
    if len(bm.faces) < 2:
        bm.free()
        return None
    # origin: bay's left end, wall plane, band bottom
    bm.transform(Matrix.Translation(Vector((-xa, -yw, -z0))))
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in ob.data.materials:
        me.materials.append(m)
    o = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(o)
    return o


def extract(ob, size, roof):
    """Module objects of both long facades and their measures for the catalogue ({} when none could be read)."""
    W, D, H = size.x, size.y, size.z
    if W < 3.0 or H < 2.4:
        return [], {}
    S = _Sampler(ob)
    meta, objs = {}, []
    try:
        for side in ('A', 'B'):
            a = _analyse(S, W, D, H, roof, side)
            if a is None:
                continue
            w0 = a['w0']
            pieces = {'g': (a['ground'], 0.0, a['g'])}
            if a['mid']:
                pieces['m'] = (a['bay'], a['mid'][0], a['mid'][1])
            if a['t0'] < a['top'] - 0.3:
                pieces['t'] = (a['bay'], a['t0'], a['top'])
            if a['door']:
                pieces['d'] = (a['door'], 0.0, a['g'])
            got = {}
            for k, (bay, z0, z1) in pieces.items():
                o = _cut(ob, side, W, D, w0, bay[0], bay[1], z0, z1, f'{side}_{k}')
                if o is not None:
                    objs.append(o)
                    got[k] = [round(bay[1] - bay[0], 3), round(z1 - z0, 3)]
            if 'g' not in got:
                continue
            meta[side] = {'parts': got, 'floor': round(a['f'], 3), 'panel': a['panel'],
                          'eave': round(a['eave'], 3)}
    finally:
        S.free()
    return objs, meta
