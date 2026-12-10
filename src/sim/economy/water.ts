/** Water on the real rivers (HydroRIVERS): a hydro plant holds a reservoir that fills up the valley above it, and a
 * dam that breaks sends a flood wave down the river — cities, plants, ports, roads, buildings and troops in its way
 * take the blow, harder near the dam. */
import type { CountryId, Ctx, LonLat, StructureId } from '../../core/contracts';
import { haversineKm } from '../../core/geo';
import { riverPath } from '../../data/rivers';
import { damHead } from './siteRules';

export interface Reservoir {
  id: number;
  country: CountryId;
  struct: StructureId;
  /** The valley it covers, from the dam upstream, with the full width (km) at each point. */
  pts: LonLat[];
  w: number[];
  /** 0..1: how full it is (it fills over ~4 months). */
  fill: number;
  /** Capacity of the dam (MW): the size of the wave if it breaks. */
  mw: number;
  /** Height of the dam (m): how far the lake rises above the river at the dam. */
  head?: number;
  /** Cities its water has covered (displaced once). */
  under: number[];
  /** Broken: the lake empties downstream. */
  drain?: boolean;
}
export interface Flood {
  id: number;
  pts: LonLat[];
  w: number[];
  /** Game day it struck and how long the water stays. */
  day0: number;
  days: number;
  /** km from the dam of each point; km the wave has reached; hour it started. */
  cum?: number[];
  front?: number;
  t0?: number;
  /** What lies in its way, struck when the wave gets there: [kind 0 city 1 plant 2 port 3 structure 4 road, id, km, blow]. */
  hits?: (string | number)[][];
  dead?: number;
  names?: string[];
  cause?: string;
}
export interface WaterState { res: Reservoir[]; floods: Flood[]; next: number; /** real hydro plants already burst */ burst: number[]; /** hour each real dam burst (its lake drains) */ burstAt?: Record<number, number> }

const FILL_DAYS = 120, FLOOD_DAYS = 15, BREAK = 0.8;

export function waterOf(ctx: Ctx): WaterState {
  const s = ctx.state.economy as typeof ctx.state.economy & { water?: WaterState };
  return (s.water ??= { res: [], floods: [], next: 1, burst: [] });
}

/** Distance (km) from a point to a path, and the index of the nearest point. */
function nearPath(pts: LonLat[], lon: number, lat: number): [number, number] {
  let best = Infinity, k = 0;
  for (let i = 0; i < pts.length; i++) {
    const d = haversineKm(lon, lat, pts[i][0], pts[i][1]);
    if (d < best) (best = d), (k = i);
  }
  return [best, k];
}

/** Cities near a path: their index, how deep in the water (0..1: centre of the band = 1) and the share along it. */
function citiesAlong(ctx: Ctx, pts: LonLat[], w: number[]): { i: number; depth: number; along: number }[] {
  const w0 = ctx.world, seen = new Set<number>(), out: { i: number; depth: number; along: number }[] = [];
  const provs = new Set<string>();
  for (let k = 0; k < pts.length; k += 2) {
    const p = w0.locateProvince(pts[k][0], pts[k][1]) ?? w0.nearestProvince(pts[k][0], pts[k][1], 20);
    if (p) { provs.add(p); for (const n of w0.provinceById.get(p)?.neighbors ?? []) provs.add(n); }
  }
  for (const p of provs) for (const i of w0.citiesByProvince.get(p) ?? []) {
    if (seen.has(i)) continue;
    seen.add(i);
    const c = w0.cities[i];
    const [d, k] = nearPath(pts, c.lon, c.lat);
    // a city spreads around its centre: a quarter of a million people cover ~3 km of riverside
    const half = w[k] / 2 + 1 + 2 * Math.sqrt(c.pop / 1e5);
    if (d <= half) out.push({ i, depth: 1 - d / half, along: k / Math.max(1, pts.length - 1) });
  }
  return out;
}

/** A finished hydro plant on a mapped river makes a reservoir up its valley. */
export function startReservoir(ctx: Ctx, id: StructureId): void {
  const rec = ctx.state.economy.structures[id];
  if (!rec || rec.kind !== 'powerPlant' || rec.fuel !== 'hydro' || waterOf(ctx).res.some((r) => r.struct === id)) return;
  const hit = ctx.world.nearestRiver(rec.lon, rec.lat, 6);
  if (!hit) return;
  const head = damHead(ctx, rec.lon, rec.lat);
  const len = Math.max(8, Math.min(120, head * 0.6));
  const path = riverPath(ctx.world.rivers, hit.vertex, len, 'up');
  if (path.length < 2) return;
  const total = path.length - 1;
  const st = waterOf(ctx);
  st.res.push({
    id: st.next++, country: rec.country, struct: id, pts: path.map((x) => x.p), mw: rec.mw ?? 100, fill: 0, under: [], head: Math.round(head),
    // wider where more water flows and near the dam, narrowing toward the tail of the lake
    w: path.map((x, k) => Math.round(Math.max(0.4, Math.min(8, 0.4 + Math.sqrt(x.q) / 25)) * (1 - 0.6 * (k / total)) * 100) / 100),
  });
}

/** Wave speed (km/h) at `km` of `L` from the dam: fast at first, slower as it spreads. */
const waveSpeed = (km: number, L: number) => 18 * (1 - 0.5 * Math.min(1, km / L));

/** A dam breaks: a wave starts down the river. Everything in its way is listed with the km where the water reaches
 * it; the hourly tick strikes each as the wave gets there (troops that move off in time escape). */
export function floodFrom(ctx: Ctx, lon: number, lat: number, mw: number, cause: string): Flood | null {
  const hit = ctx.world.nearestRiver(lon, lat, 8);
  if (!hit) return null;
  const L = Math.max(40, Math.min(350, 40 + mw * 0.03));
  const path = riverPath(ctx.world.rivers, hit.vertex, L, 'down');
  if (path.length < 2) return null;
  const total = path.length - 1;
  const pts = path.map((x) => x.p);
  const cum = [0];
  for (let k = 1; k < pts.length; k++) cum.push(cum[k - 1] + haversineKm(pts[k - 1][0], pts[k - 1][1], pts[k][0], pts[k][1]));
  // the wave spreads over the flood plain: wider on big rivers, narrowing as it loses strength
  const w = path.map((x, k) => Math.round(Math.max(1.5, Math.min(20, 1.5 + Math.sqrt(x.q) / 8)) * (1 - 0.6 * (k / total)) * 100) / 100);
  const blow = (along: number, depth: number) => Math.max(0, 0.7 * (1 - along) * (0.4 + 0.6 * depth));
  const hits: (string | number)[][] = [];
  for (const c of citiesAlong(ctx, pts, w)) {
    const b = blow(c.along, c.depth);
    if (b >= 0.02) hits.push([0, c.i, Math.round(c.along * cum[total] * 10) / 10, Math.round(b * 1000) / 1000]);
  }
  const inBand = (lon2: number, lat2: number): [number, number] => { const [d, k] = nearPath(pts, lon2, lat2); return d <= w[k] / 2 + 0.5 ? [blow(k / total, 1 - d / (w[k] / 2 + 0.5)), cum[k]] : [0, 0]; };
  const add = (kind: number, id: string | number, x: number, y: number, min = 0.02) => { const [b, km] = inBand(x, y); if (b > min) hits.push([kind, id, Math.round(km * 10) / 10, Math.round(b * 1000) / 1000]); };
  ctx.world.plants.forEach((p, i) => { if (Math.abs(p.lat - lat) < 4 && Math.abs(p.lon - lon) < 5) add(1, i, p.lon, p.lat); });
  ctx.world.ports.forEach((p, i) => { if (Math.abs(p.lat - lat) < 4 && Math.abs(p.lon - lon) < 5) add(2, i, p.lon, p.lat); });
  for (const s of Object.values(ctx.state.economy.structures)) if (Math.abs(s.lat - lat) <= 4 && Math.abs(s.lon - lon) <= 5) add(3, s.id, s.lon, s.lat);
  // roads: any stretch whose course runs through the water (bridges, riverside roads)
  const r = ctx.world.roads;
  for (let e = 0; e < r.edgeCount; e++) {
    const a = r.edgeA[e];
    if (Math.abs(r.nodeLat[a] - lat) > 4 || Math.abs(r.nodeLon[a] - lon) > 5) continue;
    let best: [number, number] = [0, 0];
    for (let k = r.edgeGeomStart[e], end = k + r.edgeGeomLen[e]; k < end; k++) { const x = inBand(r.geom[2 * k], r.geom[2 * k + 1]); if (x[0] > best[0]) best = x; }
    if (best[0] > 0.05) hits.push([4, e, Math.round(best[1] * 10) / 10, Math.round(Math.min(1, best[0] * 1.2) * 1000) / 1000]);
  }
  const st = waterOf(ctx);
  const f: Flood = { id: st.next++, pts, w, day0: Math.floor(ctx.state.time.hours / 24), days: FLOOD_DAYS, cum, front: 0, t0: ctx.state.time.hours, hits, dead: 0, names: [], cause };
  st.floods.push(f);
  const where = ctx.world.locateProvince(lon, lat);
  const owner = where ? ctx.api.worldDyn.controllerOf(where) : null;
  ctx.news('disaster', 'eco.news.damBreak', { km: Math.round(cum[total]) }, { lon, lat }, { countries: owner ? [owner] : [], importance: 2 });
  floodTick(ctx, f, 0);
  return f;
}

/** Moves a wave on by `hours` and strikes what it reaches. */
function floodTick(ctx: Ctx, f: Flood, hours: number): void {
  if (!f.cum || f.front === undefined || !f.hits) return;
  const L = f.cum[f.cum.length - 1];
  if (f.front >= L && !f.hits.length) return;
  const before = f.front;
  f.front = Math.min(L, f.front + waveSpeed(f.front, L) * hours);
  const wd = ctx.api.worldDyn, eco = ctx.api.economy, cause = f.cause ?? 'eco.damBurst';
  const left: (string | number)[][] = [];
  for (const h of f.hits) {
    const [kind, id, km, b] = h as [number, string | number, number, number];
    if (km > f.front) { left.push(h); continue; }
    if (kind === 0) {
      wd.damage('city', id as number, b, cause);
      const city = ctx.world.cities[id as number];
      f.dead = (f.dead ?? 0) + Math.round(city.pop * b * 0.01);
      if ((f.names ??= []).length < 4) f.names.push(city.name);
      if (city.provinceId) eco.addUnrest({ province: city.provinceId }, 6 * b + 2, 'eco.cause.flood', 120);
    } else if (kind === 1) wd.damage('plant', id as number, b, cause);
    else if (kind === 2) wd.damage('port', id as number, b, cause);
    else if (kind === 3) eco.damageStructure(id as string, b, cause);
    else wd.damage('road', id as number, b, cause);
  }
  f.hits = left;
  // troops in the stretch the water just covered
  const i0 = f.cum.findIndex((c) => c >= before), i1 = f.cum.findIndex((c) => c > f.front!);
  const seg = f.pts.slice(Math.max(0, i0 - 1), i1 < 0 ? f.pts.length : i1 + 1), sw = f.w.slice(Math.max(0, i0 - 1), i1 < 0 ? f.w.length : i1 + 1);
  if (seg.length >= 2) ctx.bus.emit({ type: 'eco.flood', pts: seg, w: sw, cause });
  if (f.front >= L && !left.length) {
    ctx.news('disaster', 'eco.news.flood', { cities: (f.names ?? []).join(', ') || '—', dead: f.dead ?? 0, km: Math.round(L) }, { lon: f.pts[0][0], lat: f.pts[0][1] }, { importance: 2 });
  }
}

/** Hourly: waves run down their rivers, broken lakes empty, broken dams are found. */
export function waterHour(ctx: Ctx): void {
  const st = waterOf(ctx), s = ctx.state.economy;
  for (const r of st.res.slice()) {
    const rec = s.structures[r.struct];
    if (!rec) { st.res.splice(st.res.indexOf(r), 1); continue; }
    if (r.drain) {
      r.fill = Math.max(0, r.fill - 0.04);
      if (r.fill <= 0) st.res.splice(st.res.indexOf(r), 1);
      continue;
    }
    if (rec.damage >= BREAK) {
      // the wall gives way: the lake pours down the valley (the bigger and fuller, the stronger the wave)
      r.drain = true;
      floodFrom(ctx, r.pts[0][0], r.pts[0][1], r.mw * r.fill + 200, 'eco.damBurst');
    }
  }
  // real dams: a hydro plant wrecked by war lets its old reservoir go
  for (const k in ctx.state.world.plantDamage) {
    const i = +k, p = ctx.world.plants[i];
    if (p.fuel !== 'hydro' || ctx.state.world.plantDamage[i] < BREAK || st.burst.includes(i)) continue;
    st.burst.push(i);
    (st.burstAt ??= {})[i] = ctx.state.time.hours;
    floodFrom(ctx, p.lon, p.lat, p.mw, 'eco.damBurst');
  }
  for (const f of st.floods) floodTick(ctx, f, 1);
}

/** Daily: reservoirs fill (covering the valley), old flood water recedes. */
export function waterDay(ctx: Ctx): void {
  const st = waterOf(ctx), wd = ctx.api.worldDyn;
  const day = Math.floor(ctx.state.time.hours / 24);
  for (const r of st.res) {
    if (r.fill >= 1 || r.drain) continue;
    const before = r.fill;
    r.fill = Math.min(1, r.fill + 1 / FILL_DAYS);
    // as the water rises it reaches the towns of the valley: their people move out
    const covered = r.w.map((x) => x * r.fill);
    const hit = citiesAlong(ctx, r.pts, covered).filter((c) => c.depth > 0.3 && !r.under.includes(c.i));
    for (const c of hit) {
      r.under.push(c.i);
      wd.damage('city', c.i, 0.35, 'eco.reservoir');
      const city = ctx.world.cities[c.i];
      if (city.provinceId) ctx.api.economy.addUnrest({ province: city.provinceId }, 4, 'eco.cause.reservoir', 120);
    }
    if (hit.length || (before < 1 && r.fill >= 1)) {
      ctx.news('economy', hit.length ? 'eco.news.reservoirCovers' : 'eco.news.reservoirFull', { cities: hit.map((c) => ctx.world.cities[c.i].name).join(', ') }, { lon: r.pts[0][0], lat: r.pts[0][1] }, { countries: [r.country], importance: 1 });
    }
  }
  st.floods = st.floods.filter((f) => (f.hits?.length ?? 0) > 0 || day < f.day0 + f.days);
}

/** Reservoirs and recent floods to draw (globe, battle): their bands and how full / how fresh they are. */
export interface WaterBand { kind: 'reservoir' | 'flood' | 'drained'; pts: LonLat[]; w: number[]; level: number; /** metres: how high the lake stands above the river at the dam, or how deep the flood is */ rise: number }

/** Real lakes behind burst dams: the valley upstream, generous enough to cover the lake, and how dry it is
 * (empty in about a day). Cached per burst. */
const drainedCache = new Map<number, { pts: LonLat[]; w: number[] }>();
function drainedLakes(ctx: Ctx, st: WaterState): WaterBand[] {
  const out: WaterBand[] = [];
  for (const [k, at] of Object.entries(st.burstAt ?? {})) {
    const i = +k;
    let geo = drainedCache.get(i);
    if (!geo) {
      const p = ctx.world.plants[i], hit = p ? ctx.world.nearestRiver(p.lon, p.lat, 8) : null;
      if (!hit) continue;
      const path = riverPath(ctx.world.rivers, hit.vertex, 60, 'up');
      geo = { pts: path.map((x) => x.p), w: path.map((x) => Math.round(Math.max(3, Math.min(25, 3 + Math.sqrt(x.q) / 6)) * 10) / 10) };
      drainedCache.set(i, geo);
    }
    out.push({ kind: 'drained', pts: geo.pts, w: geo.w, level: Math.max(0, Math.min(1, (ctx.state.time.hours - at) / 24)), rise: 0 });
  }
  return out;
}
export function waterBands(ctx: Ctx): WaterBand[] {
  const st = waterOf(ctx), day = Math.floor(ctx.state.time.hours / 24);
  return [
    ...drainedLakes(ctx, st),
    ...st.res.filter((r) => r.fill > 0.02).map((r) => ({ kind: 'reservoir' as const, pts: r.pts, w: r.w, level: r.fill, rise: Math.round((r.head ?? 40) * r.fill) })),
    ...st.floods.map((f) => {
      const level = Math.max(0.1, 1 - (day - f.day0) / f.days);
      // only as far as the wave has come
      const n = f.cum && f.front !== undefined ? Math.max(2, f.cum.findIndex((c) => c > f.front!) < 0 ? f.pts.length : f.cum.findIndex((c) => c > f.front!) + 1) : f.pts.length;
      return { kind: 'flood' as const, pts: f.pts.slice(0, n), w: f.w.slice(0, n), level, rise: Math.round(3 * level * 10) / 10 };
    }),
  ];
}
