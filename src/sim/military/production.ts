/** Military production: lines in real places (built military factories + the country's existing arsenals) share the
 * national industry points; units come out of the factory (planes at the nearest airfield, ships at the nearest port)
 * and march to where the order sends them. */
import type { CommandResult, CountryId, Ctx, LonLat, UnitTemplateId } from '../../core/contracts';
import { UNITS } from './catalog';
import { type Apis3, dist, mod } from './env';
import { createFormation, S, stockOf } from './forces';
import { orderMove } from './movement';
import type { BaseRef, Formation, ProdTarget, ProdWait, QueueItem } from './types';

const fail = (reason: string): CommandResult => ({ ok: false, reason });
const MAX_QUEUE = 30;
/** Industry points every country has at least (a workshop can always turn out a rifle battalion in ~9 days). */
export const MIN_INDUSTRY = 2;
/** A built factory whose health falls below this stops producing. */
const FACTORY_MIN_HEALTH = 0.5;

/** A production line: a built military factory (`F:<structure id>`) or a national arsenal in a city (`A:<city index>`). */
export interface ProdSite { key: string; kind: 'factory' | 'arsenal'; name: string; pos: LonLat; ok: boolean; city?: number }

/** The country's production lines: its built military factories (working unless wrecked or occupied) and arsenals
 * standing for the industry it already had, in its largest cities it still controls (1 to 5 of them, by GDP). */
export function productionSites(ctx: Ctx, A: Apis3, c: CountryId): ProdSite[] {
  const w = ctx.world, ctl = ctx.state.world.controller;
  const out: ProdSite[] = [];
  const built = A.eco?.structures({ country: c, kind: 'militaryFactory', includeUnfinished: false }) ?? [];
  for (const s of built) {
    const city = w.mainCityOf(s.province);
    out.push({ key: `F:${s.id}`, kind: 'factory', name: city !== null ? w.cities[city].name : s.province, pos: [s.lon, s.lat], ok: s.health >= FACTORY_MIN_HEALTH && (ctl[s.province] ?? c) === c });
  }
  const own = (w.citiesByCountry.get(c) ?? []).filter((i) => (ctl[w.cities[i].provinceId ?? ''] ?? c) === c).sort((a, b) => w.cities[b].pop - w.cities[a].pop);
  // how many: by the size of the economy (stable, unlike the daily defence budget): 1 below ~0.5 T USD of GDP, 5 for the largest
  const gdp = A.eco?.gdp(c) ?? 0;
  const n = Math.min(own.length, Math.max(1, Math.min(5, 1 + Math.floor(Math.log2(Math.max(1, gdp / 250_000))))));
  for (const i of own.slice(0, n)) out.push({ key: `A:${i}`, kind: 'arsenal', name: w.cities[i].name, pos: [w.cities[i].lon, w.cities[i].lat], ok: true, city: i });
  return out;
}

/** Industry points per day (never below the minimum). */
export function industryOf(A: Apis3, c: CountryId): number {
  return Math.max(MIN_INDUSTRY, (A.eco?.militaryIndustry(c) ?? 0) * mod(A, c, 'mil.production'));
}

/** Nearest base of a kind the country controls to `p` (any of them when `p` is null). */
function nearestBase(ctx: Ctx, c: CountryId, kind: 'airport' | 'port', p: LonLat | null): number | null {
  const w = ctx.world, ctl = ctx.state.world.controller;
  const list = kind === 'airport' ? w.airports : w.ports;
  let best: number | null = null, bd = Infinity;
  for (const i of (kind === 'airport' ? w.airportsByCountry : w.portsByCountry).get(c) ?? []) {
    const o = list[i];
    if (o.provinceId && (ctl[o.provinceId] ?? c) !== c) continue;
    if (!p) return i;
    const d = dist(p, [o.lon, o.lat]);
    if (d < bd) (bd = d), (best = i);
  }
  return best;
}

function validTarget(ctx: Ctx, c: CountryId, domain: string, to: ProdTarget): boolean {
  if (to.kind === 'formation') {
    const f = S(ctx).forms[to.id];
    return !!f && f.c === c && f.d === domain;
  }
  const arr = to.kind === 'city' ? ctx.world.cities : to.kind === 'airport' ? ctx.world.airports : ctx.world.ports;
  const o = arr[to.index];
  if (!o || o.countryId !== c) return false;
  return (domain === 'land' && to.kind === 'city') || (domain === 'air' && to.kind === 'airport') || (domain === 'naval' && to.kind === 'port');
}

export function enqueue(ctx: Ctx, A: Apis3, c: CountryId, template: UnitTemplateId, qty: number, at?: BaseRef, opts: { site?: string | null; to?: ProdTarget | null } = {}): CommandResult {
  const t = UNITS[template];
  if (!t) return fail('err.mil.unknownUnit');
  // ships need a port and planes an airfield to come out of (checked first: no research changes that)
  if (t.domain === 'naval' && nearestBase(ctx, c, 'port', null) === null) return fail('err.mil.noPort');
  if (t.domain === 'air' && nearestBase(ctx, c, 'airport', null) === null) return fail('err.mil.noAirport');
  if (A.res && !A.res.unlocked(c, `unit.${template}`)) return fail('err.mil.locked');
  if (!(qty >= 1) || qty > 100) return fail('err.command.badArgs');
  const to = opts.to ?? at ?? null;
  if (to && !validTarget(ctx, c, t.domain, to)) return fail('err.mil.badBase');
  if (opts.site && !productionSites(ctx, A, c).some((s) => s.key === opts.site)) return fail('err.mil.badSite');
  const q = (S(ctx).queue[c] ??= []);
  if (q.length >= MAX_QUEUE) return fail('err.mil.queueFull');
  const st = S(ctx);
  q.push({ id: st.nextQ++, t: template, qty: Math.floor(qty), left: 0, at: null, site: opts.site ?? null, to });
  return { ok: true, id: q[q.length - 1].id };
}

export function cancel(ctx: Ctx, c: CountryId, id: number): CommandResult {
  const q = S(ctx).queue[c];
  const i = q?.findIndex((x) => x.id === id) ?? -1;
  if (i < 0) return fail('err.mil.noSuchItem');
  q.splice(i, 1);
  return { ok: true };
}

/** Pays for the next unit of `it` (money, resources, men); false with the reason when it cannot start yet. */
function startUnit(A: Apis3, c: CountryId, it: QueueItem): boolean {
  const eco = A.eco!, t = UNITS[it.t];
  if (!eco.canAfford(c, t.cost)) {
    it.why = (eco.treasury(c) ?? 0) < (t.cost.money ?? 0) ? 'money' : 'resources';
    return false;
  }
  const men = Math.ceil(t.men);
  const got = men > 0 ? eco.drawManpower(c, men) : 0;
  if (got < men) {
    if (got > 0) eco.returnManpower(c, got);
    it.why = 'men';
    return false;
  }
  if (!eco.charge(c, t.cost, 'mil.cost.production')) {
    eco.returnManpower(c, got);
    it.why = 'money';
    return false;
  }
  it.left = t.pts;
  return true;
}

const addSlot = (f: Formation, t: UnitTemplateId) => {
  const slot = f.u.find((s) => s.t === t);
  if (slot) slot.k += 1;
  else f.u.push({ t, k: 1, s: 1 });
};

/** Puts the finished unit on the map at its line (planes/ships at the nearest airfield/port) and sends it on its way. */
function deliver(ctx: Ctx, A: Apis3, c: CountryId, it: QueueItem, site: ProdSite): string | null {
  const t = UNITS[it.t];
  if (t.domain === 'missile') {
    const sk = stockOf(ctx, c);
    if (it.t === 'cruise_missile') sk.cruise += 1;
    else if (it.t === 'ballistic_missile') sk.ballistic += 1;
    else sk.nuke += 1;
    return null;
  }
  const w = ctx.world, st = S(ctx);
  let pos: LonLat = site.pos, home: BaseRef | null = site.city !== undefined ? { kind: 'city', index: site.city } : null;
  if (t.domain === 'air' || t.domain === 'naval') {
    const kind = t.domain === 'air' ? 'airport' : 'port';
    const want = it.to && it.to.kind === kind ? it.to.index : nearestBase(ctx, c, kind, site.pos);
    if (want === null) return null;
    const o = kind === 'airport' ? w.airports[want] : w.ports[want];
    pos = [o.lon, o.lat];
    home = { kind, index: want };
  }
  // the units of one order gather into one formation (or into the formation the order reinforces)
  const usable = (f: Formation | undefined): f is Formation => !!f && f.c === c && f.d === t.domain && !f.bt && !f.cr;
  const reinforce = it.to?.kind === 'formation' ? st.forms[it.to.id] : undefined;
  const target = usable(reinforce) ? reinforce : usable(it.fid ? st.forms[it.fid] : undefined) ? st.forms[it.fid!] : undefined;
  if (target && dist(target.p, pos) < 2 && (target === reinforce || target.od.k === 'idle')) {
    addSlot(target, it.t);
    return target.id;
  }
  const f = createFormation(ctx, c, t.domain as Formation['d'], pos, [{ t: it.t, k: 1, s: 1 }], home, { exp: 0.1 });
  if (target) {
    orderMove(ctx, A, f, target.p, { join: target.id });
    return f.id;
  }
  it.fid = f.id;
  if (it.to && it.to.kind !== 'formation') {
    const arr = it.to.kind === 'city' ? w.cities : it.to.kind === 'airport' ? w.airports : w.ports;
    const o = arr[it.to.index];
    if (o && dist([o.lon, o.lat], pos) > 2) orderMove(ctx, A, f, [o.lon, o.lat]);
  }
  return f.id;
}

export function productionDay(ctx: Ctx, A: Apis3): void {
  const eco = A.eco;
  if (!eco) return;
  const st = S(ctx);
  for (const c in st.queue) {
    const q = st.queue[c];
    if (!q.length) continue;
    const sites = productionSites(ctx, A, c).filter((s) => s.ok);
    const byKey = new Map(sites.map((s) => [s.key, s]));
    // a line that stopped (wrecked, occupied) hands its unit over, progress kept
    for (const it of q) if (it.on && !byKey.has(it.on)) delete it.on;
    // each working line takes the first order it can: one already on it, else its own or one tied to no working line
    const busy = new Map<string, QueueItem>();
    for (const it of q) if (it.on && it.left > 0 && !busy.has(it.on)) busy.set(it.on, it);
    for (const s of sites) {
      if (busy.has(s.key)) continue;
      for (const it of q) {
        if (it.on) continue;
        if (it.site && it.site !== s.key && byKey.has(it.site)) continue;
        if (it.left <= 0 && !startUnit(A, c, it)) continue;
        it.on = s.key;
        busy.set(s.key, it);
        break;
      }
    }
    for (const it of q) if (it.site && !byKey.has(it.site) && !it.on) it.why = 'line';
    if (!busy.size) continue;
    const share = industryOf(A, c) / busy.size;
    for (const [key, it] of busy) {
      delete it.why;
      it.left -= share;
      if (it.left > 1e-6) continue;
      const fid = deliver(ctx, A, c, it, byKey.get(key)!);
      ctx.bus.emit({ type: 'mil.unitProduced', country: c, template: it.t, formation: fid });
      it.left = 0;
      delete it.on;
      it.qty--;
    }
    st.queue[c] = q.filter((it) => it.qty > 0);
  }
}

/** Estimated days until each order is done, with the current industry spread over the working lines. */
export function queueEta(ctx: Ctx, A: Apis3, c: CountryId): Map<number, number> {
  const q = S(ctx).queue[c] ?? [];
  const lines = Math.max(1, productionSites(ctx, A, c).filter((s) => s.ok).length);
  const working = Math.min(lines, Math.max(1, q.reduce((a, it) => a + it.qty, 0)));
  const perLine = industryOf(A, c) / working;
  const free: number[] = new Array(working).fill(0);
  const out = new Map<number, number>();
  for (const it of q) {
    const pts = UNITS[it.t].pts;
    let end = 0;
    for (let u = 0; u < it.qty; u++) {
      let k = 0;
      for (let i = 1; i < free.length; i++) if (free[i] < free[k]) k = i;
      free[k] += (u === 0 && it.left > 0 ? it.left : pts) / perLine;
      end = Math.max(end, free[k]);
    }
    out.set(it.id, Math.ceil(end));
  }
  return out;
}

/** Keeps a simple balanced queue for automated countries (player automation `mil.production`). */
export function autoProduce(ctx: Ctx, A: Apis3, c: CountryId): void {
  const q = (S(ctx).queue[c] ??= []);
  if (q.length >= 3) return;
  const menu: UnitTemplateId[] = ['infantry', 'mech_infantry', 'armor', 'artillery', 'air_defense', 'fighter', 'logistics'];
  const ok = menu.filter((t) => !A.res || A.res.unlocked(c, `unit.${t}`));
  if (ok.length) enqueue(ctx, A, c, ctx.rng.pick(ok), 2);
}

export type { LonLat, ProdWait };
