/** Disasters a war can set off: a nuclear plant wrecked past repair blows its reactor open — an exclusion zone for
 * years (sized by the plant), the towns inside evacuated, the region around in turmoil, what stands inside lost. */
import type { Ctx, LonLat } from '../../core/contracts';
import { haversineKm } from '../../core/geo';

const BREAK = 0.8;
/** Years the exclusion zone stays closed. */
const ZONE_YEARS = 5;

interface DisasterState { melted: string[] }
function stateOf(ctx: Ctx): DisasterState {
  const s = ctx.state.economy as typeof ctx.state.economy & { disasters?: DisasterState };
  return (s.disasters ??= { melted: [] });
}

/** Radius (km) of the exclusion zone of a reactor of `mw`: ~30 km for a 1 GW unit, as at Chernobyl. */
export const zoneKm = (mw: number) => Math.max(15, Math.min(40, 10 + Math.sqrt(Math.max(1, mw)) * 0.6));

export function meltdown(ctx: Ctx, pos: LonLat, mw: number, name: string): void {
  const r = zoneKm(mw), wd = ctx.api.worldDyn, eco = ctx.api.economy, w = ctx.world;
  const evacuated: string[] = [];
  let people = 0;
  for (const c of w.cities) {
    if (Math.abs(c.lat - pos[1]) > (2 * r) / 100) continue;
    const d = haversineKm(pos[0], pos[1], c.lon, c.lat);
    if (d > 2 * r) continue;
    if (d <= r) {
      // inside the zone: the town is emptied and left behind
      wd.damage('city', c.index, 0.6, 'eco.meltdown');
      people += c.pop;
      if (evacuated.length < 4) evacuated.push(c.name);
      if (c.provinceId) eco.addUnrest({ province: c.provinceId }, 20, 'eco.cause.meltdown', 365);
    } else if (c.provinceId) eco.addUnrest({ province: c.provinceId }, 8, 'eco.cause.meltdown', 180);
  }
  // farms, factories and plants inside the zone cannot be worked
  for (const s of Object.values(ctx.state.economy.structures)) {
    if (!(s.kind === 'powerPlant' && s.fuel === 'nuclear') && haversineKm(pos[0], pos[1], s.lon, s.lat) <= r) eco.damageStructure(s.id, 1, 'eco.meltdown');
  }
  // (other reactors of the site are shut down, not blown: no chain of meltdowns)
  w.plants.forEach((p, i) => { if (p.fuel !== 'nuclear' && Math.abs(p.lat - pos[1]) < 1 && haversineKm(pos[0], pos[1], p.lon, p.lat) <= r) wd.damage('plant', i, 1, 'eco.meltdown'); });
  ctx.bus.emit({ type: 'eco.meltdown', pos, r: Math.round(r), years: ZONE_YEARS });
  const where = w.locateProvince(pos[0], pos[1]);
  const owner = where ? wd.controllerOf(where) : null;
  ctx.news('disaster', 'eco.news.meltdown', { plant: name, km: Math.round(r), towns: evacuated.join(', ') || '—', people: Math.round(people) }, { lon: pos[0], lat: pos[1] }, { countries: owner ? [owner] : [], importance: 2 });
}

/** Daily: a nuclear plant (real or built) wrecked to 80 % or more melts down, once. */
export function disastersDay(ctx: Ctx): void {
  const st = stateOf(ctx);
  for (const k in ctx.state.world.plantDamage) {
    const i = +k, p = ctx.world.plants[i];
    const key = `plant:${i}`;
    if (p.fuel !== 'nuclear' || ctx.state.world.plantDamage[i] < BREAK || st.melted.includes(key)) continue;
    st.melted.push(key);
    meltdown(ctx, [p.lon, p.lat], p.mw, p.name);
  }
  for (const s of Object.values(ctx.state.economy.structures)) {
    const key = `struct:${s.id}`;
    if (s.kind !== 'powerPlant' || s.fuel !== 'nuclear' || s.progress < 1 || s.damage < BREAK || st.melted.includes(key)) continue;
    st.melted.push(key);
    const city = ctx.world.mainCityOf(s.province);
    meltdown(ctx, [s.lon, s.lat], s.mw ?? 1000, city !== null ? ctx.world.cities[city].name : s.province);
  }
}
