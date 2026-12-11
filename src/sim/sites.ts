/** Physical sites: every structure that stands somewhere — the real ones of the world data (power plants, ports,
 * airports) and the ones built during the game — with a place, a size, a model and its state. One registry for the
 * globe (3D models when zoomed in), the detailed battle (destructible buildings) and the damage that comes back. */
import type { CountryId, Ctx, Fuel, StructureView } from '../core/contracts';
import { haversineKm } from '../core/geo';
import { damSpot } from '../data/rivers';

export type SiteRef = `plant:${number}` | `port:${number}` | `airport:${number}` | `struct:${string}`;

export interface Site {
  /** Stable reference: where its damage goes (`plant:12`, `struct:S4`...). */
  ref: SiteRef;
  /** Model name (public/models/<model>.glb). */
  model: string;
  name: string;
  country: CountryId | null;
  lon: number;
  lat: number;
  /** Largest dimension of the model as placed, in metres (same on the globe and in the battle). */
  sizeM: number;
  /** 0..1 (1 = intact). */
  health: number;
  /** Real (world data) or built during the game. */
  built: boolean;
  /** Bearing it faces (degrees): a dam lies across its river, facing the flow. */
  heading?: number;
}

const plantModel = (f: Fuel | undefined): string =>
  f === 'nuclear' ? 'plant_nuclear' : f === 'hydro' ? 'plant_hydro' : f === 'wind' ? 'wind_turbine' : f === 'solar' ? 'solar_farm' : 'plant_thermal';

/** Model length at true scale (public/models/manifest.json lengthM) and how much a big site may enlarge it: an
 * industrial plant grows with its capacity (chimneys and cooling towers do reach 150-300 m), while huts, trucks and
 * radars keep their real size. */
const MODEL: Record<string, [number, number]> = {
  plant_nuclear: [140, 4], plant_thermal: [110, 5], plant_hydro: [130, 3], wind_turbine: [90, 1.4], solar_farm: [120, 3],
  refinery: [110, 3], factory: [90, 1.6], port: [160, 4], airport: [200, 1], military_base: [120, 1.3], radar: [12, 1], sam: [12, 1],
};
const sized = (model: string, want: number): number => {
  const [len, max] = MODEL[model] ?? [100, 1];
  return Math.round(len * Math.min(max, Math.max(0.8, want / len)));
};
/** Size a power plant would have from its kind and capacity (a 1 GW coal plant spreads over ~500 m). */
function plantSize(f: Fuel | undefined, mw: number): number {
  const m = Math.max(1, mw);
  const want = f === 'wind' ? 90 : f === 'solar' ? 150 + Math.sqrt(m) * 25 : f === 'hydro' ? 160 + Math.sqrt(m) * 10 : 140 + Math.sqrt(m) * 12;
  return sized(plantModel(f), want);
}

const STRUCT_SIZE: Record<string, number> = {
  civilFactory: 140, militaryFactory: 150, refinery: 330, port: 500, airport: 200, militaryBase: 150, airDefense: 12, radar: 12,
};
const STRUCT_MODEL: Record<string, string> = {
  civilFactory: 'factory', militaryFactory: 'factory', refinery: 'refinery', port: 'port', airport: 'airport',
  militaryBase: 'military_base', airDefense: 'sam', radar: 'radar',
};

function builtSite(s: StructureView, name: string): Site | null {
  const model = s.kind === 'powerPlant' ? plantModel(s.fuel) : STRUCT_MODEL[s.kind];
  if (!model || s.progress < 1) return null;
  const sizeM = s.kind === 'powerPlant' ? plantSize(s.fuel, s.mw ?? 200) : sized(model, STRUCT_SIZE[s.kind] ?? 100);
  return { ref: `struct:${s.id}`, model, name, country: s.country, lon: s.lon, lat: s.lat, sizeM, health: s.health, built: true, ...(s.heading !== undefined ? { heading: s.heading } : {}) };
}

/** Real size (m) of a built structure's model, the same the battle uses (null: it has no model). */
export function builtSizeM(s: StructureView): number | null {
  return builtSite({ ...s, progress: 1 }, '')?.sizeM ?? null;
}

/** Sites within `km` of a point, nearest first. `kinds` limits the real-world sets (built structures always count). */
export function sitesNear(ctx: Ctx, lon: number, lat: number, km: number, kinds: { plants?: boolean; ports?: boolean; airports?: boolean } = { plants: true, ports: true, airports: true }): Site[] {
  const w = ctx.world, dyn = ctx.state.world;
  const out: (Site & { d: number })[] = [];
  // a cheap box first: these lists hold tens of thousands of points
  const dLat = km / 111, dLon = km / (111 * Math.max(0.05, Math.cos((lat * Math.PI) / 180)));
  const inBox = (o: { lon: number; lat: number }) => Math.abs(o.lat - lat) <= dLat && Math.abs(o.lon - lon) <= dLon;
  const push = (s: Site) => { const d = haversineKm(lon, lat, s.lon, s.lat); if (d <= km) out.push({ ...s, d }); };
  if (kinds.plants) w.plants.forEach((p, i) => {
    if (!inBox(p)) return;
    // a real dam: on its river (the database point can sit on the power house a little off the water), facing the flow
    const dam = p.fuel === 'hydro' ? damSpot(w.rivers, w.nearestRiver, p.lon, p.lat, 3) : null;
    push({ ref: `plant:${i}`, model: plantModel(p.fuel), name: p.name, country: p.countryId ?? null, lon: dam?.lon ?? p.lon, lat: dam?.lat ?? p.lat, sizeM: plantSize(p.fuel, p.mw), health: 1 - (dyn.plantDamage[i] ?? 0), built: false, ...(dam ? { heading: dam.heading } : {}) });
  });
  if (kinds.ports) w.ports.forEach((p, i) => {
    if (inBox(p)) push({ ref: `port:${i}`, model: 'port', name: p.name, country: p.countryId ?? null, lon: p.lon, lat: p.lat, sizeM: sized('port', [300, 500, 800][p.size]), health: 1 - (dyn.portDamage[i] ?? 0), built: false });
  });
  if (kinds.airports) w.airports.forEach((a, i) => {
    if (inBox(a)) push({ ref: `airport:${i}`, model: 'airport', name: a.name, country: a.countryId ?? null, lon: a.lon, lat: a.lat, sizeM: sized('airport', 200), health: 1 - (dyn.airportDamage[i] ?? 0), built: false });
  });
  let structs: StructureView[] = [];
  try { structs = ctx.api.economy.structures({ includeUnfinished: false }); } catch { /* no economy system */ }
  for (const s of structs) {
    if (!inBox(s)) continue;
    const city = w.mainCityOf(s.province);
    const site = builtSite(s, city !== null ? w.cities[city].name : s.province);
    if (site) push(site);
  }
  return out.sort((a, b) => a.d - b.d).map(({ d: _d, ...s }) => s);
}

/** Applies damage a site took (in a detailed battle) to the campaign: real infrastructure or the built structure. */
export function damageSite(ctx: Ctx, ref: string, amount: number, cause: string): number {
  if (!(amount > 0)) return 0;
  const [kind, id] = ref.split(':') as [string, string];
  if (kind === 'plant' || kind === 'port' || kind === 'airport') return ctx.api.worldDyn.damage(kind, Number(id), Math.min(1, amount), cause);
  if (kind === 'struct') {
    try { return ctx.api.economy.damageStructure(id, Math.min(1, amount), cause); } catch { return 0; }
  }
  return 0;
}
