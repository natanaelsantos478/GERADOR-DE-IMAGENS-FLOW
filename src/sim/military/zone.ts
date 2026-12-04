/**
 * Ground taken in war, finer than provinces: a 0.05Â° grid (~5.5 km) of cells held by a country other than the
 * province's controller. Each land formation at war spreads its hold a few cells per update from the cells it already
 * holds, cheapest terrain first (flat ground before ridges, never across the sea), so the front line moves with the
 * troops and follows the relief. When most of a province is held by an enemy, the province changes hands.
 */
import type { CountryId, Ctx, LonLat, ProvinceId, WorldStatic } from '../../core/contracts';
import { type Apis3, envOf } from './env';
import { formationsOf, S, strengthOf } from './forces';
import type { Formation } from './types';

export const ZCELL = 0.05;
/** Cost radius of a formation's hold (in flat cells): ~6 cells â‰ˆ 33 km. */
const REACH = 6;
const SHARE_TO_FLIP = 0.6;

export const zkey = (ix: number, iy: number) => ix * 4000 + iy;
export const zcell = (lon: number, lat: number): [number, number] => [Math.floor((lon + 180) / ZCELL), Math.floor((lat + 90) / ZCELL)];
export const zcentre = (ix: number, iy: number): LonLat => [(ix + 0.5) * ZCELL - 180, (iy + 0.5) * ZCELL - 90];

interface CellInfo { pr: ProvinceId | null; el: number }
const infoCache = new WeakMap<WorldStatic, Map<number, CellInfo>>();
function info(w: WorldStatic, ix: number, iy: number): CellInfo {
  let m = infoCache.get(w);
  if (!m) infoCache.set(w, (m = new Map()));
  const k = zkey(ix, iy);
  let c = m.get(k);
  if (!c) {
    const [lon, lat] = zcentre(ix, iy);
    c = w.isSea(lon, lat) ? { pr: null, el: 0 } : { pr: w.locateProvince(lon, lat), el: w.elevationAt(lon, lat) };
    m.set(k, c);
  }
  return c;
}

/** Province of a land cell (null at sea / outside every province). */
export const zoneProvince = (w: WorldStatic, ix: number, iy: number) => info(w, ix, iy).pr;

/** Who holds a cell: the zone entry, else the province's controller. */
export function holderOf(ctx: Ctx, ix: number, iy: number): CountryId | null {
  const z = S(ctx).zone?.[zkey(ix, iy)];
  if (z) return z;
  const pr = info(ctx.world, ix, iy).pr;
  return pr ? (ctx.state.world.controller[pr] ?? null) : null;
}

/** Estimated land cells of a province (its area over the cell area at its latitude). */
function cellsOf(w: WorldStatic, pr: ProvinceId): number {
  const p = w.provinceById.get(pr);
  if (!p) return 1;
  const side = ZCELL * 111.32;
  return Math.max(1, p.areaKm2 / (side * side * Math.cos((p.centroid[1] * Math.PI) / 180)));
}

/** Formations whose last search took nothing: formation â†’ `cell|zv` of that search (skipped while unchanged). */
const idle = new WeakMap<object, Map<string, string>>();
/** Front proximity by country and cell, valid while `sig` holds. */
const nearCache = new WeakMap<object, { sig: string; map: Map<CountryId, Map<number, boolean>> }>();

const N8: [number, number, number][] = [[1, 0, 1], [-1, 0, 1], [0, 1, 1], [0, -1, 1], [1, 1, 1.41], [1, -1, 1.41], [-1, 1, 1.41], [-1, -1, 1.41]];

/** May `f` take this cell? Enemy ground (or its own ground held by an enemy) while at war. */
function takeable(war: (a: CountryId, b: CountryId) => boolean, ctx: Ctx, f: Formation, ix: number, iy: number): boolean {
  const pr = info(ctx.world, ix, iy).pr;
  if (!pr) return false;
  const base = ctx.state.world.controller[pr];
  if (base === undefined) return false;
  const holder = S(ctx).zone?.[zkey(ix, iy)] ?? base;
  if (holder === f.c) return false;
  if (!war(f.c, holder)) return false;
  return base === f.c || war(f.c, base);
}

function hold(ctx: Ctx, ix: number, iy: number, c: CountryId): void {
  const z = (S(ctx).zone ??= {});
  const pr = info(ctx.world, ix, iy).pr!;
  if (ctx.state.world.controller[pr] === c) delete z[zkey(ix, iy)];
  else z[zkey(ix, iy)] = c;
}

/** One step of every formation's hold (called every few game hours). */
export function zoneTick(ctx: Ctx, A: Apis3, contested: (f: Formation, at: LonLat) => boolean, onFlip: (pr: ProvinceId, by: CountryId) => void): void {
  if (!A.dip) return;
  const st = S(ctx), w = ctx.world, z = (st.zone ??= {});
  let changed = false;
  const held = new Set<string>();
  const warMemo = new Map<string, boolean>();
  const war = (a: CountryId, b: CountryId): boolean => {
    const k = `${a}|${b}`;
    let r = warMemo.get(k);
    if (r === undefined) warMemo.set(k, (r = A.dip!.atWar(a, b)));
    return r;
  };
  // quick test before the terrain search: any ground this formation could take within reach (sampled every 2 cells,
  // cached per country and cell, so formations far from every front cost almost nothing); kept across updates while
  // nothing that decides it changes: the zone, the occupied provinces and who fights whom
  let sig = `${st.zv ?? 0}`;
  const own = ctx.state.world.owner, ctl = ctx.state.world.controller;
  for (const p of w.provinces) if (ctl[p.id] !== own[p.id]) sig += `|${p.id}:${ctl[p.id]}`;
  for (const c of envOf(w).warring.set) sig += `|${c}>${A.dip.enemies(c).join(',')}`;
  let nm = nearCache.get(st);
  if (!nm || nm.sig !== sig) nearCache.set(st, (nm = { sig, map: new Map() }));
  for (const c of envOf(w).warring.set) {
    let nearMemo = nm.map.get(c);
    if (!nearMemo) nm.map.set(c, (nearMemo = new Map()));
    for (const f of formationsOf(ctx, c)) {
      if (f.d !== 'land' || f.bt || f.cr || f.reb || f.o < 0.2) continue;
      const fx = Math.floor((f.p[0] + 180) / ZCELL), fy = Math.floor((f.p[1] + 90) / ZCELL), fk = zkey(fx, fy);
      let near = nearMemo.get(fk);
      if (near === undefined) {
        near = false;
        for (let dx = -REACH; dx <= REACH && !near; dx += 2) for (let dy = -REACH; dy <= REACH && !near; dy += 2) near = takeable(war, ctx, f, fx + dx, fy + dy);
        nearMemo.set(fk, near);
      }
      if (!near || st.forms[f.id] !== f || contested(f, f.p)) continue;
      // the corridor it marched through since the last update stays held (the line stretches behind the column)
      const trail = (st.zt ??= {});
      held.add(f.id);
      const prev = trail[f.id];
      trail[f.id] = [f.p[0], f.p[1]];
      if (prev) {
        const steps = Math.min(400, Math.ceil(Math.hypot(f.p[0] - prev[0], f.p[1] - prev[1]) / (ZCELL / 2)));
        for (let i = 0; i < steps; i++) {
          const [x, y] = zcell(prev[0] + ((f.p[0] - prev[0]) * i) / steps, prev[1] + ((f.p[1] - prev[1]) * i) / steps);
          if (takeable(war, ctx, f, x, y)) { hold(ctx, x, y, f.c); changed = true; }
        }
      }
      const fi = info(w, fx, fy);
      if (!fi.pr) continue;
      let idl = idle.get(st);
      if (!idl) idle.set(st, (idl = new Map()));
      // nothing to take last time, same cell and the same front: skip the search
      const isig = `${fk}|${st.zv ?? 0}`;
      if (!changed && idl.get(f.id) === isig) continue;
      // cells within reach by terrain cost, cheapest first (Dijkstra on the 8-neighbour grid)
      const budget = 2 + Math.round(6 * f.o * Math.min(1, strengthOf(f) * 1.5));
      const best = new Map<number, number>([[zkey(fx, fy), 0]]);
      const open: [number, number, number][] = [[0, fx, fy]];
      const order: [number, number][] = [];
      while (open.length) {
        let bi = 0;
        for (let i = 1; i < open.length; i++) if (open[i][0] < open[bi][0]) bi = i;
        const [cost, x, y] = open[bi];
        open[bi] = open[open.length - 1];
        open.pop();
        if (cost > (best.get(zkey(x, y)) ?? Infinity)) continue;
        order.push([x, y]);
        const here = info(w, x, y);
        for (const [dx, dy, step] of N8) {
          const nx = x + dx, ny = y + dy, nk = zkey(nx, ny);
          const ni = info(w, nx, ny);
          if (!ni.pr) continue;
          // climbing and descending cost more: a ridge or an escarpment holds the line
          const nc = cost + step * (1 + Math.min(4, Math.abs(ni.el - here.el) / 120));
          if (nc > REACH || nc >= (best.get(nk) ?? Infinity)) continue;
          best.set(nk, nc);
          open.push([nc, nx, ny]);
        }
      }
      // take up to `budget` cells, cheapest first, each touching ground already held (or the formation's own cell)
      let took = 0;
      for (const [x, y] of order) {
        if (took >= budget) break;
        if (!takeable(war, ctx, f, x, y)) continue;
        const own = x === fx && y === fy;
        if (!own && !N8.some(([dx, dy]) => holderOf(ctx, x + dx, y + dy) === f.c)) continue;
        hold(ctx, x, y, f.c);
        took++;
        changed = true;
      }
      if (took) idl.delete(f.id);
      else idl.set(f.id, isig);
    }
  }
  // a formation that stopped taking ground (battle, peace, destroyed) starts a new corridor next time
  for (const id in st.zt ?? {}) if (!held.has(id)) delete st.zt![id];
  // peace returns the ground; flips settle it
  const count = new Map<string, number>();
  for (const k in z) {
    const key = +k, ix = Math.floor(key / 4000), iy = key % 4000;
    const pr = info(w, ix, iy).pr;
    const base = pr ? ctx.state.world.controller[pr] : undefined;
    if (!pr || base === undefined || base === z[k] || !war(z[k], base)) { delete z[k]; changed = true; continue; }
    const ck = `${pr}|${z[k]}`;
    count.set(ck, (count.get(ck) ?? 0) + 1);
  }
  for (const [ck, n] of count) {
    const [pr, by] = ck.split('|');
    if (n >= SHARE_TO_FLIP * cellsOf(w, pr)) onFlip(pr, by);
  }
  if (changed) st.zv = (st.zv ?? 0) + 1;
}
