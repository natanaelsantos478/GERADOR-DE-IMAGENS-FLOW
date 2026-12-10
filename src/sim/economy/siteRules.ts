/** Where a structure may stand and how well it works there: water for cooling, a river for a dam, sun, wind, relief.
 * Read from the real world data (coast, the 8,500 real dams, real hydro plants, elevation, latitude). */
import type { Ctx, Fuel, StructureKind } from '../../core/contracts';
import { haversineKm } from '../../core/geo';

export interface SiteQuality {
  /** Reason the structure cannot stand here (i18n key), if any. */
  blocked?: string;
  /** Output multiplier of the place (1 = typical). */
  q: number;
  /** For a hydro plant: the most the river can give (MW). */
  capMw?: number;
  /** What the place does to it (i18n keys, shown to the player). */
  notes: string[];
}

/** Per-point answers about the (static) world: the build menu asks the same point dozens of times. */
const memo = new Map<string, unknown>();
function remember<T>(key: string, f: () => T): T {
  if (memo.has(key)) return memo.get(key) as T;
  if (memo.size > 400) memo.clear();
  const v = f();
  memo.set(key, v);
  return v;
}
const pkey = (tag: string, lon: number, lat: number, km = 0) => `${tag}:${lon.toFixed(3)}:${lat.toFixed(3)}:${km}`;

/** Elevation spread (m) around a point: how rugged the ground is. */
function ruggedness(ctx: Ctx, lon: number, lat: number): number {
  return remember(pkey('rug', lon, lat), () => ruggednessNow(ctx, lon, lat));
}
function ruggednessNow(ctx: Ctx, lon: number, lat: number): number {
  const e = ctx.world.elevationAt.bind(ctx.world);
  const d = 0.12;
  const h = [e(lon, lat), e(lon + d, lat), e(lon - d, lat), e(lon, lat + d), e(lon, lat - d)];
  return Math.max(...h) - Math.min(...h);
}

/** Nearest real hydro plant within `km` (a river that already turns turbines). */
function nearHydro(ctx: Ctx, lon: number, lat: number, km: number): { mw: number; km: number } | null {
  return remember(pkey('hyd', lon, lat, km), () => nearHydroNow(ctx, lon, lat, km));
}
/** Real hydro plants in 1° buckets (static, built once per world). */
const hydroCells = new WeakMap<object, Map<number, number[]>>();
const cellKey = (x: number, y: number) => (y + 90) * 400 + (((x + 180) % 360 + 360) % 360);
function hydroGrid(ctx: Ctx): Map<number, number[]> {
  let g = hydroCells.get(ctx.world);
  if (!g) {
    g = new Map();
    ctx.world.plants.forEach((p, i) => {
      if (p.fuel !== 'hydro') return;
      const k = cellKey(Math.floor(p.lon), Math.floor(p.lat));
      const l = g!.get(k);
      if (l) l.push(i); else g!.set(k, [i]);
    });
    hydroCells.set(ctx.world, g);
  }
  return g;
}
function nearHydroNow(ctx: Ctx, lon: number, lat: number, km: number): { mw: number; km: number } | null {
  let best: { mw: number; km: number } | null = null;
  const g = hydroGrid(ctx), plants = ctx.world.plants;
  const cx = Math.floor(lon), cy = Math.floor(lat);
  const rx = Math.ceil(km / (111 * Math.max(0.2, Math.cos((lat * Math.PI) / 180)))), ry = Math.ceil(km / 111);
  for (let dy = -ry; dy <= ry; dy++) for (let dx = -rx; dx <= rx; dx++) {
    for (const i of g.get(cellKey(cx + dx, cy + dy)) ?? []) {
      const d = haversineKm(lon, lat, plants[i].lon, plants[i].lat);
      if (d <= km && (!best || d < best.km)) best = { mw: plants[i].mw, km: d };
    }
  }
  return best;
}

/** Head (m) a dam can build here: more in rugged valleys and on big rivers, little on plains. */
export function damHead(ctx: Ctx, lon: number, lat: number): number {
  // big rivers cut deep valleys: the Paraná at Itaipu stands a dam far higher than a stream on the same plateau
  const q = ctx.world.nearestRiver(lon, lat, 5)?.q ?? 0;
  const valley = q > 50 ? 8 * Math.log10(q / 50) : 0;
  return Math.max(20, Math.min(150, 25 + ruggedness(ctx, lon, lat) * 0.12 + valley));
}

/** The river at a point and the power it can give: P = 9.81 · Q · H · 0.9 (MW, Q in m³/s, H in m) with the real mean
 * discharge (HydroRIVERS) and the head of the place. Small streams below the map's rivers count when a real hydro
 * plant or dam already uses them nearby. */
export function riverAt(ctx: Ctx, lon: number, lat: number): { capMw: number; strong: boolean; q: number; head: number } | null {
  return remember(pkey('riv', lon, lat), () => {
    const head = damHead(ctx, lon, lat);
    const hit = ctx.world.nearestRiver(lon, lat, 5);
    let q = hit ? hit.q : 0;
    if (!q) {
      const hydro = nearHydro(ctx, lon, lat, 12), dam = ctx.world.nearestDam(lon, lat, 8);
      if (!hydro && !dam) return null;
      // a stream too small for the map, already dammed or turning turbines: its flow from what it gives
      q = hydro ? Math.max(15, (hydro.mw * 1000) / (9.81 * head * 0.9)) : 20;
    }
    const capMw = Math.round((9.81 * q * head * 0.9) / 1000);
    return { capMw, strong: capMw >= 1000, q: Math.round(q), head: Math.round(head) };
  });
}

/** Water to cool a thermal or nuclear plant: the sea, a river, or a river held by a dam / used by a hydro plant. */
function hasWater(ctx: Ctx, lon: number, lat: number, coastal: boolean): boolean {
  return coastal || !!ctx.world.nearestRiver(lon, lat, 15) || !!ctx.world.nearestDam(lon, lat, 25) || !!nearHydro(ctx, lon, lat, 25);
}

/** Sea within `km` of the point (a province flagged coastal can reach hundreds of km inland). */
export function nearSea(ctx: Ctx, lon: number, lat: number, km = 30): boolean {
  return remember(pkey('sea', lon, lat, km), () => {
    if (ctx.world.isSea(lon, lat)) return true;
    const kLat = 1 / 111, kLon = 1 / (111 * Math.max(0.2, Math.cos((lat * Math.PI) / 180)));
    for (let r = km / 3; r <= km + 1e-6; r += km / 3) {
      for (let a = 0; a < 12; a++) {
        const t = (a / 12) * 2 * Math.PI;
        if (ctx.world.isSea(lon + Math.cos(t) * r * kLon, lat + Math.sin(t) * r * kLat)) return true;
      }
    }
    return false;
  });
}

/** Distance rules (km): what may not stand too close to what. */
export const SPACING = { hydro: 15, nuclearCity: 15, airport: 25, port: 5 } as const;

/** Nearest real or built structure of a kind within `km` (real plants by fuel, real airports). */
function crowded(ctx: Ctx, lon: number, lat: number, km: number, test: { plantFuel?: Fuel; airport?: boolean; kind?: StructureKind; fuel?: Fuel }): boolean {
  const w = ctx.world, dLat = km / 111, dLon = km / (111 * Math.max(0.2, Math.cos((lat * Math.PI) / 180)));
  const near = (o: { lon: number; lat: number }) => Math.abs(o.lat - lat) <= dLat && Math.abs(o.lon - lon) <= dLon && haversineKm(lon, lat, o.lon, o.lat) <= km;
  if (test.plantFuel && w.plants.some((p) => p.fuel === test.plantFuel && near(p))) return true;
  if (test.airport && w.airports.some((a) => a.size >= 1 && near(a))) return true;
  if (test.kind) for (const s of Object.values(ctx.state.economy.structures)) if (s.kind === test.kind && (!test.fuel || s.fuel === test.fuel) && near(s)) return true;
  return false;
}

export function siteQuality(ctx: Ctx, kind: StructureKind, fuel: Fuel | undefined, mw: number | undefined, lon: number, lat: number): SiteQuality {
  const coastal = nearSea(ctx, lon, lat);
  const notes: string[] = [];
  const alat = Math.abs(lat);
  if (kind === 'powerPlant') {
    if (fuel === 'hydro') {
      const river = riverAt(ctx, lon, lat);
      if (!river) return { blocked: 'eco.err.needsRiver', q: 0, notes };
      // two dams need room between them on a river (the second would sit in the first one's lake)
      if (crowded(ctx, lon, lat, SPACING.hydro, { plantFuel: 'hydro', kind: 'powerPlant', fuel: 'hydro' })) return { blocked: 'eco.err.tooCloseHydro', q: 0, notes };
      notes.push(river.strong ? 'eco.site.riverStrong' : 'eco.site.riverWeak');
      const m = Math.max(1, mw ?? 200);
      if (m > river.capMw) notes.push('eco.site.riverCapped');
      return { q: Math.min(1, river.capMw / m), capMw: river.capMw, notes };
    }
    if (fuel === 'nuclear') {
      if (!hasWater(ctx, lon, lat, coastal)) return { blocked: 'eco.err.needsWater', q: 0, notes };
      // a reactor keeps its distance from big cities (evacuation zone)
      if (ctx.world.cities.some((c) => c.pop >= 500_000 && Math.abs(c.lat - lat) < 0.3 && haversineKm(lon, lat, c.lon, c.lat) < SPACING.nuclearCity)) return { blocked: 'eco.err.tooCloseCity', q: 0, notes };
      notes.push('eco.site.cooling');
      return { q: 1, notes };
    }
    if (fuel === 'solar') {
      // strongest sun in the tropics and dry belts, weak at high latitudes
      const q = Math.max(0.45, Math.min(1.35, 1.35 - (alat / 60) * 0.9));
      notes.push(q >= 1 ? 'eco.site.sunHigh' : 'eco.site.sunLow');
      return { q: Math.round(q * 100) / 100, notes };
    }
    if (fuel === 'wind') {
      const rug = ruggedness(ctx, lon, lat);
      let q = 0.8;
      if (coastal) (q += 0.35), notes.push('eco.site.windCoast');
      if (rug > 600) (q += 0.25), notes.push('eco.site.windRidge');
      if (q === 0.8) notes.push('eco.site.windCalm');
      return { q: Math.min(1.4, q), notes };
    }
    if (fuel === 'geothermal') {
      const hot = ruggedness(ctx, lon, lat) > 800 || ctx.world.elevationAt(lon, lat) > 1000;
      notes.push(hot ? 'eco.site.heat' : 'eco.site.noHeat');
      return { q: hot ? 1 : 0.6, notes };
    }
    // coal, gas, oil, biomass: thermal plants need cooling water too, or lose efficiency on dry towers
    const wet = hasWater(ctx, lon, lat, coastal);
    notes.push(wet ? 'eco.site.cooling' : 'eco.site.noCooling', 'eco.site.pollutes');
    return { q: wet ? 1 : 0.85, notes };
  }
  if (kind === 'airport' && ruggedness(ctx, lon, lat) > 900) return { blocked: 'eco.err.tooRugged', q: 0, notes };
  if (kind === 'airport' && crowded(ctx, lon, lat, SPACING.airport, { airport: true, kind: 'airport' })) return { blocked: 'eco.err.tooCloseAirport', q: 0, notes };
  if (kind === 'port' && !nearSea(ctx, lon, lat, SPACING.port)) return { blocked: 'eco.err.needsCoast', q: 0, notes };
  if (kind === 'farm') {
    if (alat > 62 || ctx.world.elevationAt(lon, lat) > 3500) return { blocked: 'eco.err.badSoil', q: 0, notes };
    const q = alat < 45 ? 1 : 1 - (alat - 45) / 30;
    if (q < 1) notes.push('eco.site.coldSoil');
    return { q, notes };
  }
  if (kind === 'refinery') {
    notes.push(coastal ? 'eco.site.coastRefinery' : 'eco.site.inlandRefinery', 'eco.site.pollutes');
    return { q: coastal ? 1 : 0.9, notes };
  }
  if (kind === 'civilFactory' || kind === 'militaryFactory' || kind === 'mine') notes.push('eco.site.jobs', 'eco.site.pollutes');
  if (kind === 'port' || kind === 'airport') notes.push('eco.site.jobs');
  if (kind === 'hospital') notes.push('eco.site.hospital');
  if (kind === 'militaryBase') notes.push('eco.site.base');
  return { q: 1, notes };
}

// ------------------------------------------------------------------ local effects on the cities around

const POLLUTION_KM = 40;
const FOSSIL: Partial<Record<Fuel, number>> = { coal: 1, oil: 0.8, gas: 0.4, biomass: 0.5 };
const BUILT_POLL: Partial<Record<StructureKind, number>> = { refinery: 1.5, civilFactory: 0.6, militaryFactory: 0.7, mine: 1 };
const BUILT_JOBS: Partial<Record<StructureKind, number>> = { civilFactory: 1.2, militaryFactory: 1, refinery: 1, mine: 0.8, port: 1, airport: 0.6, powerPlant: 0.3 };

/** Cities within reach of a point (its province and the neighbouring ones), with the share of the effect they get. */
function citiesAround(ctx: Ctx, lon: number, lat: number, province: string | null): [number, number][] {
  const w = ctx.world, out: [number, number][] = [];
  const pid = province ?? w.locateProvince(lon, lat);
  if (!pid) return out;
  for (const p of [pid, ...(w.provinceById.get(pid)?.neighbors ?? [])]) {
    for (const i of w.citiesByProvince.get(p) ?? []) {
      const d = haversineKm(lon, lat, w.cities[i].lon, w.cities[i].lat);
      if (d < POLLUTION_KM) out.push([i, 1 - d / POLLUTION_KM]);
    }
  }
  return out;
}

/** Real fossil plants and the cities they foul (static: computed once per world). */
const realPolluters = new WeakMap<object, { plant: number; w: number; cities: [number, number][] }[]>();
function realPollution(ctx: Ctx) {
  let list = realPolluters.get(ctx.world);
  if (!list) {
    list = [];
    ctx.world.plants.forEach((p, i) => {
      const f = FOSSIL[p.fuel];
      if (!f || p.mw < 50) return;
      const cities = citiesAround(ctx, p.lon, p.lat, p.provinceId);
      if (cities.length) list!.push({ plant: i, w: f * Math.min(3, p.mw / 800), cities });
    });
    realPolluters.set(ctx.world, list);
  }
  return list;
}

/** Per city: pollution (from fossil plants, refineries, factories, mines nearby) and jobs (from the structures built
 * nearby). Recomputed once a game day. */
const envCache = new WeakMap<object, { day: number; poll: Float32Array; jobs: Float32Array }>();
export function cityEnvironment(ctx: Ctx): { poll: Float32Array; jobs: Float32Array } {
  const day = Math.floor(ctx.state.time.hours / 24);
  const hit = envCache.get(ctx.state);
  if (hit && hit.day === day) return hit;
  const n = ctx.world.cities.length;
  const poll = new Float32Array(n), jobs = new Float32Array(n);
  const dmg = ctx.state.world.plantDamage;
  for (const r of realPollution(ctx)) {
    const k = r.w * (1 - (dmg[r.plant] ?? 0));
    for (const [i, share] of r.cities) poll[i] += k * share;
  }
  for (const s of Object.values(ctx.state.economy.structures)) {
    if (s.progress < 1) continue;
    const h = 1 - s.damage;
    const p = s.kind === 'powerPlant' ? (s.fuel ? (FOSSIL[s.fuel] ?? 0) * Math.min(3, (s.mw ?? 0) / 800) : 0) : BUILT_POLL[s.kind] ?? 0;
    const j = BUILT_JOBS[s.kind] ?? 0;
    if (!p && !j) continue;
    for (const [i, share] of citiesAround(ctx, s.lon, s.lat, s.province)) {
      poll[i] += p * h * share;
      jobs[i] += j * h * share;
    }
  }
  const v = { day, poll, jobs };
  envCache.set(ctx.state, v);
  return v;
}

// ------------------------------------------------------------------ where the computer builds

/** A good spot for a plant of this fuel in country `c` (computer-run builders), or null when it has none:
 * a hydro plant at its largest dam it controls; a nuclear plant at its largest city with cooling water. */
const spotCache = new WeakMap<object, { day: number; m: Map<string, { province: string; lon: number; lat: number } | null> }>();
export function aiPlantSpot(ctx: Ctx, c: string, fuel: Fuel): { province: string; lon: number; lat: number } | null {
  const day = Math.floor(ctx.state.time.hours / 24);
  let e = spotCache.get(ctx.state);
  if (!e || e.day !== day) spotCache.set(ctx.state, (e = { day, m: new Map() }));
  const key = `${c}:${fuel}`;
  if (!e.m.has(key)) e.m.set(key, aiPlantSpotNow(ctx, c, fuel));
  return e.m.get(key)!;
}
function aiPlantSpotNow(ctx: Ctx, c: string, fuel: Fuel): { province: string; lon: number; lat: number } | null {
  const w = ctx.world, ctl = ctx.state.world.controller;
  const mine = (pid: string | null): pid is string => !!pid && (ctl[pid] ?? w.provinceById.get(pid)?.countryId) === c;
  if (fuel === 'hydro') {
    // the strongest stretches of river inside the country, away from the dams already on them
    const bb = w.countryById.get(c)?.bbox;
    const rv = w.rivers;
    if (!bb) return null;
    const cand: number[] = [];
    for (let i = 0; i < rv.lon.length; i += 3) {
      if (rv.lon[i] < bb[0] || rv.lon[i] > bb[2] || rv.lat[i] < bb[1] || rv.lat[i] > bb[3]) continue;
      const ch = rv.vChain[i];
      if (rv.q1[ch] >= 150) cand.push(i);
    }
    const qAt = (i: number) => { const ch = rv.vChain[i]; return rv.q0[ch] + rv.q1[ch]; };
    cand.sort((x, y) => qAt(y) - qAt(x));
    for (const i of cand.slice(0, 120)) {
      const lon = rv.lon[i], lat = rv.lat[i];
      const pid = w.locateProvince(lon, lat);
      if (!mine(pid)) continue;
      if (!siteQuality(ctx, 'powerPlant', 'hydro', 200, lon, lat).blocked) return { province: pid, lon, lat };
    }
    return null;
  }
  if (fuel === 'nuclear') {
    const cities = (w.citiesByCountry.get(c) ?? []).filter((i) => mine(w.cities[i].provinceId)).sort((a, b) => w.cities[b].pop - w.cities[a].pop).slice(0, 12);
    for (const i of cities) {
      const x = w.cities[i];
      if (hasWater(ctx, x.lon, x.lat, nearSea(ctx, x.lon, x.lat))) return { province: x.provinceId!, lon: x.lon, lat: x.lat };
    }
    return null;
  }
  return null;
}
