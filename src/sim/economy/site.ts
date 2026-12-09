/**
 * Site quality of a construction point: the place changes the result. Pure function of the point and the static
 * world (rivers, sea, relief, climate), so the UI, the AI and the simulation agree and saves stay identical.
 *   factor  multiplies what the structure delivers (power plants: MW produced; others: their economic effect)
 *   blocked i18n key when the place cannot host it at all (a dam needs a river, a port the sea…)
 */
import type { Fuel, StructureKind, WorldStatic } from '../../core/contracts';
import { base64ToBytes } from '../../data/decode';
import { aridityAt } from '../military/weather';
import { RIVERS } from './rivers.data';

export interface SiteQuality {
  /** Multiplier on the structure's output (≈ 0.5 … 1.5; 1 = average place). */
  factor: number;
  blocked?: string;
  /** Short explanation (i18n key) of the main reason for the factor. */
  why?: string;
}

const RES = 360 / RIVERS.w;
let riverCells: Map<number, number> | null = null;
function rivers(): Map<number, number> {
  if (riverCells) return riverCells;
  const m = new Map<number, number>();
  const b = base64ToBytes(RIVERS.data);
  let prev = -1, v = 0, shift = 0;
  for (let i = 0; i < b.length; i++) {
    v += (b[i] & 0x7f) * 2 ** shift;
    if (b[i] & 0x80) { shift += 7; continue; }
    const idx = prev + 1 + Math.floor(v / 4);
    m.set(idx, v % 4);
    prev = idx;
    v = 0; shift = 0;
  }
  return (riverCells = m);
}

/** Largest river (0 none, 1 small, 2 medium, 3 large) within `km` of the point, and its distance in km. */
export function riverNear(lon: number, lat: number, km: number): { size: number; km: number } {
  const m = rivers();
  const ry = Math.ceil(km / (111 * RES));
  const cos = Math.max(0.15, Math.cos((lat * Math.PI) / 180));
  const rx = Math.ceil(km / (111 * RES * cos));
  const cx = Math.floor((lon + 180) / RES), cy = Math.floor((90 - lat) / RES);
  let size = 0, best = Infinity;
  for (let dy = -ry; dy <= ry; dy++) {
    const y = cy + dy;
    if (y < 0 || y >= RIVERS.h) continue;
    for (let dx = -rx; dx <= rx; dx++) {
      const x = (((cx + dx) % RIVERS.w) + RIVERS.w) % RIVERS.w;
      const s = m.get(y * RIVERS.w + x);
      if (!s) continue;
      const d = Math.hypot(dx * cos, dy) * 111 * RES;
      if (d > km) continue;
      if (s > size || (s === size && d < best)) { size = s; best = d; }
    }
  }
  return { size, km: size ? best : Infinity };
}

/** True when navigable sea lies within about `km` of the point (0.25° navigation grid). */
export function seaNear(w: WorldStatic, lon: number, lat: number, km: number): boolean {
  const g = w.navGrid;
  const [cx, cy] = g.cellOf(lon, lat);
  const cos = Math.max(0.15, Math.cos((lat * Math.PI) / 180));
  const ry = Math.ceil(km / (111 * g.cellDeg)), rx = Math.ceil(km / (111 * g.cellDeg * cos));
  for (let dy = -ry; dy <= ry; dy++) {
    const y = cy + dy;
    if (y < 0 || y >= g.h) continue;
    for (let dx = -rx; dx <= rx; dx++) {
      const x = (((cx + dx) % g.w) + g.w) % g.w;
      if (g.isSeaCell(x, y)) return true;
    }
  }
  return false;
}

/** Elevation spread (m) around the point, ~15 km: 0 on plains, thousands in mountains. */
export function reliefAt(w: WorldStatic, lon: number, lat: number): number {
  let lo = Infinity, hi = -Infinity;
  for (let j = -1; j <= 1; j++) for (let i = -1; i <= 1; i++) {
    const h = Math.max(0, w.elevationAt(lon + i * 0.14, lat + j * 0.14));
    if (h < lo) lo = h;
    if (h > hi) hi = h;
  }
  return hi - lo;
}

const clamp = (v: number, a: number, b: number) => (v < a ? a : v > b ? b : v);
const r2 = (v: number) => Math.round(v * 100) / 100;

export function siteQuality(w: WorldStatic, kind: StructureKind, variant: string, lon: number, lat: number): SiteQuality {
  const arid = aridityAt(lon, lat);
  const elev = Math.max(0, w.elevationAt(lon, lat));
  const relief = reliefAt(w, lon, lat);
  const coast = seaNear(w, lon, lat, 25);
  const river = riverNear(lon, lat, 20);
  const water = coast || river.size > 0;
  const sun = Math.pow(Math.cos((Math.abs(lat) * Math.PI) / 180), 1.5);
  const out = (factor: number, why?: string, blocked?: string): SiteQuality => ({ factor: r2(factor), ...(why ? { why } : {}), ...(blocked ? { blocked } : {}) });

  if (kind === 'powerPlant') {
    switch (variant as Fuel) {
      case 'hydro': {
        const near = riverNear(lon, lat, 15);
        if (!near.size) return out(0, 'eco.site.noRiver', 'eco.err.needsRiver');
        const size = [0, 0.75, 1, 1.2][near.size];
        const drop = 0.8 + Math.min(0.5, relief / 1500);
        const rain = 1.1 - 0.5 * arid;
        return out(clamp(size * drop * rain, 0.45, 1.6), near.size === 3 ? 'eco.site.bigRiver' : relief > 600 ? 'eco.site.drop' : 'eco.site.river');
      }
      case 'solar':
        return out(clamp((0.55 + 0.6 * sun) * (0.85 + 0.35 * arid), 0.4, 1.5), arid > 0.5 ? 'eco.site.desertSun' : sun > 0.8 ? 'eco.site.sun' : 'eco.site.lowSun');
      case 'wind': {
        const belt = Math.abs(lat) >= 35 && Math.abs(lat) <= 65 ? 0.15 : 0;
        const f = 0.8 + (coast ? 0.25 : 0) + (elev > 1000 ? 0.15 : 0) + Math.min(0.15, relief / 4000) + belt;
        return out(clamp(f, 0.6, 1.5), coast ? 'eco.site.coastWind' : elev > 1000 ? 'eco.site.highWind' : 'eco.site.wind');
      }
      case 'nuclear':
        if (!water) return out(0, 'eco.site.noWater', 'eco.err.needsWater');
        return out(1, 'eco.site.cooling');
      case 'geothermal':
        return out(clamp(0.7 + Math.min(0.7, relief / 2000), 0.6, 1.4), relief > 800 ? 'eco.site.volcanic' : 'eco.site.flatGeo');
      default: // coal, gas, oil, biomass: cooling water helps
        return out(water ? 1.05 : 0.85, water ? 'eco.site.cooling' : 'eco.site.noWater');
    }
  }
  switch (kind) {
    case 'port':
      if (!seaNear(w, lon, lat, 15)) return out(0, 'eco.site.noSea', 'eco.err.needsSea');
      return out(river.size >= 2 ? 1.15 : 1, river.size >= 2 ? 'eco.site.riverMouth' : 'eco.site.sea');
    case 'airport':
    case 'militaryBase':
      if (kind === 'airport' && relief > 2200) return out(0, 'eco.site.steep', 'eco.err.tooSteep');
      return out(clamp(1.15 - relief / 2000, 0.6, 1.15), relief > 700 ? 'eco.site.steep' : 'eco.site.flat');
    case 'farm':
      return out(clamp((1.15 - 0.6 * arid) * (1.1 - relief / 3000) + (river.size ? 0.15 : 0), 0.4, 1.4), arid > 0.5 ? 'eco.site.dry' : river.size ? 'eco.site.irrigated' : 'eco.site.fertile');
    case 'civilFactory':
    case 'militaryFactory':
    case 'refinery':
      return out(water ? 1.1 : 0.95, water ? 'eco.site.logistics' : 'eco.site.inland');
    default:
      return out(1);
  }
}
