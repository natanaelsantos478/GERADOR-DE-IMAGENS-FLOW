/** Orders and hourly movement along planned routes; embarking / disembarking. */
import type { CommandResult, CountryId, Ctx, LonLat } from '../../core/contracts';
import { bearingDeg, destination, interpolateGreatCircle } from '../../core/geo';
import { UNITS } from './catalog';
import { type Apis3, canEnter, clamp, dist, envOf, type LegGeo, locateMoving, mayEnter, r3, r4 } from './env';
import { allForms, formationsOf, mergeFormations, removeFormation, S } from './forces';
import {
  airRadius, codeSpeedFactor, legCount, legPoints, planAir, planLand, planSea, reliefFactor, routePolyline, speedOf, type Budget,
} from './pathing';
import { onStrikeArrival } from './strikes';
import { type MoveFx, marchWear, moveFx } from './effects';
import type { Formation, Route } from './types';

const fail = (reason: string): CommandResult => ({ ok: false, reason });

/** A chain of airfields the formation may use, each within one flight of the last, ending within one flight of
 * `dest` (null when there is none). Greedy: each hop goes to the usable airfield in reach nearest the destination. */
export function airHops(ctx: Ctx, A: Apis3, f: Formation, dest: LonLat): LonLat[] | null {
  const leg = 2 * airRadius(A, f) * 0.95, ctl = ctx.state.world.controller;
  const usable = ctx.world.airports.filter((a) => (!a.provinceId || mayEnter(A, f.c, ctl[a.provinceId] ?? f.c)) && (ctx.state.world.airportDamage[a.index] ?? 0) <= 0.9);
  const out: LonLat[] = [];
  let at: LonLat = f.p;
  for (let k = 0; k < 12; k++) {
    if (dist(at, dest) <= leg) return out;
    let best: LonLat | null = null, bd = dist(at, dest) - 1;
    for (const a of usable) {
      const p: LonLat = [a.lon, a.lat];
      if (dist(at, p) > leg) continue;
      const d = dist(p, dest);
      if (d < bd) (bd = d), (best = p);
    }
    if (!best) return null;
    out.push([r4(best[0]), r4(best[1])]);
    at = best;
  }
  return null;
}

export function nearestAirfield(ctx: Ctx, A: Apis3, f: Formation, p: LonLat, maxKm: number): number | null {
  let best: number | null = null, bd = maxKm;
  for (const a of ctx.world.airports) {
    if (Math.abs(a.lat - p[1]) > maxKm / 100) continue;
    const d = dist(p, [a.lon, a.lat]);
    if (d >= bd) continue;
    if (a.provinceId && !mayEnter(A, f.c, ctx.state.world.controller[a.provinceId] ?? f.c)) continue;
    if ((ctx.state.world.airportDamage[a.index] ?? 0) > 0.9) continue;
    bd = d;
    best = a.index;
  }
  return best;
}

/** Validates an order and queues path planning (done by `planPending` under the A* budget). */
export function orderMove(ctx: Ctx, A: Apis3, f: Formation, to: LonLat, opts: { attack?: boolean; retreat?: boolean; chase?: string; pass?: CountryId; join?: string } = {}): CommandResult {
  if (f.cr) return fail('err.mil.embarked');
  // a safe-conduct covers only the way home it was given for
  if (opts.pass) f.ps = opts.pass;
  else delete f.ps;
  // troops caught inside a country they may no longer enter (a truce, access withdrawn) can always leave it: an
  // order to a place they may enter carries a safe-conduct through the country they stand in
  if (!opts.pass && f.d === 'land' && f.pr && !f.reb) {
    const ctl = ctx.state.world.controller, here = ctl[f.pr] ?? f.c;
    if (here !== f.c && !mayEnter(A, f.c, here)) {
      const dpr = ctx.world.locateProvince(to[0], to[1]), there = dpr ? ctl[dpr] ?? f.c : null;
      if (there && there !== here && mayEnter(A, f.c, there)) f.ps = here;
    }
  }
  if (f.bt && !opts.retreat) return fail('err.mil.inBattle');
  if (!(Number.isFinite(to[0]) && Number.isFinite(to[1]))) return fail('err.command.badArgs');
  let dest = to;
  if (f.d === 'air') {
    const cargo = cargoOf(ctx, f);
    if (cargo.length && !cargo.some(isHeavy) && !ctx.world.isSea(to[0], to[1])) {
      // a drop flight: planes with light troops fly straight to the jump zone and must still make it back
      if (dist(f.p, to) > airRadius(A, f)) return fail('err.mil.outOfRange');
    } else {
      const ai = nearestAirfield(ctx, A, f, to, 120);
      if (ai === null) return fail('err.mil.noAirbase');
      const a = ctx.world.airports[ai];
      dest = [a.lon, a.lat];
      if (dist(f.p, dest) > 2 * airRadius(A, f)) {
        // too far in one flight: hop from airfield to airfield (the way squadrons really redeploy)
        const hops = airHops(ctx, A, f, dest);
        if (!hops) return fail('err.mil.outOfRange');
        f.od = { k: 'move', to: hops[0], via: [...hops.slice(1), [r4(dest[0]), r4(dest[1])]] };
        f.rt = null; f.pend = true; f.e = 0;
        return { ok: true };
      }
    }
  }
  f.od = { k: 'move', to: [r4(dest[0]), r4(dest[1])] };
  if (opts.attack) f.od.attack = true;
  if (opts.retreat) f.od.retreat = true;
  if (opts.chase) f.od.chase = opts.chase;
  if (opts.join) f.od.join = opts.join;
  f.rt = null;
  f.pend = true;
  f.e = 0;
  return { ok: true };
}

export function orderStop(f: Formation): void {
  if (f.od.k === 'strike') return;
  f.od = { k: 'idle' };
  f.rt = null;
  f.pend = false;
}

const blockadePos = (ctx: Ctx, port: number): LonLat | null => (ctx.world.ports[port] ? [ctx.world.ports[port].lon, ctx.world.ports[port].lat] : null);

export function planPending(ctx: Ctx, A: Apis3, budget: Budget): void {
  const st = S(ctx);
  for (const f of allForms(ctx)) {
    if (!f.pend) continue;
    if (budget.left <= 0) return;
    const to = f.od.k === 'move' ? f.od.to : f.od.k === 'blockade' ? blockadePos(ctx, f.od.port) : f.od.k === 'strike' ? ([f.rt?.w[f.rt.w.length - 2] ?? f.p[0], f.rt?.w[f.rt.w.length - 1] ?? f.p[1]] as LonLat) : null;
    f.pend = false;
    if (!to) continue;
    const r = f.d === 'land' ? planLand(ctx, A, f, to, budget) : f.d === 'naval' ? planSea(ctx, A, f, to, budget) : planAir(A, f, to);
    if (r.ok) f.rt = r.route;
    else {
      const attack = f.od.k === 'move' && !!f.od.attack;
      f.rt = null;
      f.od = { k: 'idle' };
      const pr = r.reason === 'err.mil.noAccess' ? ctx.world.locateProvince(to[0], to[1]) : null;
      const target = pr ? ctx.state.world.controller[pr] : undefined;
      // with a closed border, the order (destination, attack) goes with the news so it can be given again after war
      // only the player hears about it: the computer's failed orders flooded the news and pushed real events out
      if (f.c === ctx.state.meta.playerCountryId) ctx.news('military', 'mil.news.noPath', { name: f.n, reason: r.reason, ...(target ? { target, lon: to[0], lat: to[1], attack } : {}) }, { formation: f.id }, { countries: [f.c], importance: 1 });
    }
  }
}

function legGeo(ctx: Ctx, f: Formation, rt: Route): LegGeo {
  const env = envOf(ctx.world);
  let g = env.legs.get(f.id);
  if (!g || g.rt !== rt || g.i !== rt.i) {
    const road = rt.m === 'road' && rt.i >= 1 && rt.i <= rt.ed.length;
    let shared = road ? env.edgeLegs.get(rt.ed[rt.i - 1]) : undefined;
    if (!shared) {
      const pts = legPoints(ctx, rt, rt.i);
      const cum = [0];
      for (let k = 1; k < pts.length; k++) cum.push(cum[k - 1] + dist(pts[k - 1], pts[k]));
      shared = { pts, cum };
      if (road) env.edgeLegs.set(rt.ed[rt.i - 1], shared);
    }
    g = { rt, i: rt.i, pts: shared.pts, cum: shared.cum };
    env.legs.set(f.id, g);
  }
  return g;
}

function posAt(g: LegGeo, km: number): { pos: LonLat; hd: number } {
  const { pts, cum } = g;
  const n = pts.length;
  if (n === 1) return { pos: pts[0], hd: 0 };
  let lo = 1, hi = n - 1; // first k in [1, n-1] with cum[k] >= km (else n-1)
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (cum[mid] < km) lo = mid + 1;
    else hi = mid;
  }
  const k = lo;
  const seg = cum[k] - cum[k - 1];
  const t = seg > 0 ? clamp((km - cum[k - 1]) / seg, 0, 1) : 1;
  return { pos: interpolateGreatCircle(pts[k - 1], pts[k], t), hd: bearingDeg(pts[k - 1], pts[k]) };
}

/** Base speeds of the formation being stepped, computed lazily once per tick (a fast column crosses many road legs per hour). */
const spd = { road: -1, off: -1, fly: -1, sea: -1 };
const baseSpeed = (A: Apis3, f: Formation, k: 'road' | 'off' | 'fly' | 'sea'): number => (spd[k] < 0 ? (spd[k] = speedOf(A, f, k)) : spd[k]);
function legSpeed(ctx: Ctx, A: Apis3, f: Formation, rt: Route, mf: MoveFx): number {
  const w = mf.wx.mods;
  if (rt.m === 'air') return baseSpeed(A, f, 'fly') * (0.8 + 0.2 * w.air);
  if (rt.m === 'sea') return baseSpeed(A, f, 'sea') * w.sea;
  if (rt.m === 'offroad') return baseSpeed(A, f, 'off') * reliefFactor(ctx, f.pr) * w.off;
  const i = rt.i;
  if (i === 0 || i > rt.ed.length) return baseSpeed(A, f, 'off') * reliefFactor(ctx, f.pr) * w.off;
  return baseSpeed(A, f, 'road') * Math.max(0.04, codeSpeedFactor(ctx, rt.ed[i - 1])) * w.road;
}

/** Advances every moving formation by `dt` hours. */
export function stepMovers(ctx: Ctx, A: Apis3, dt: number): void {
  const st = S(ctx);
  // inside a radioactive zone troops move slowly (protective gear, decontamination); elsewhere they do not
  const inRad = (p: LonLat) => st.rad.some((z) => dist(z.p, p) <= (z.r ?? 30));
  for (const f of allForms(ctx)) {
    if (f.cr) {
      const c = st.forms[f.cr];
      if (c) f.p = c.p;
      continue;
    }
    const rt = f.rt;
    if (!rt || f.bt) continue;
    const fuel = st.sh[f.c]?.[0] ?? 1;
    const mf = moveFx(ctx, f);
    const mul = (0.55 + 0.45 * f.o) * (0.5 + 0.5 * fuel) * (f.s < 0.15 ? 0.5 : 1) * mf.spd;
    let left = dt;
    let moved = false;
    spd.road = spd.off = spd.fly = spd.sea = -1;
    while (left > 1e-6 && f.rt === rt) {
      const g = legGeo(ctx, f, rt);
      const total = g.cum[g.cum.length - 1];
      let v = legSpeed(ctx, A, f, rt, mf) * mul;
      if (st.rad.length && inRad(f.p)) v *= 0.7;
      if (v <= 0) break;
      const room = total - rt.km;
      if (v * left < room) {
        rt.km += v * left;
        rt.dn += v * left;
        left = 0;
      } else {
        left -= room / v;
        rt.dn += room;
        rt.i++;
        rt.km = 0;
        if (rt.i >= legCount(rt)) {
          moved = true;
          arrive(ctx, A, f, g.pts[g.pts.length - 1]);
          break;
        }
        continue;
      }
      const at = posAt(g, rt.km);
      f.p = [r4(at.pos[0]), r4(at.pos[1])];
      f.h = Math.round(at.hd);
      moved = true;
    }
    if (moved) marchWear(f, dt - Math.max(0, left), mf);
    if (moved && f.d !== 'air') {
      const pr = locateMoving(ctx.world, f.pr, f.p[0], f.p[1]);
      if (pr !== f.pr) {
        f.pr = pr;
        if (pr && f.d === 'land' && !f.reb && !canEnter(A, f, ctx.state.world.controller[pr] ?? f.c) && f.rt) {
          const od = f.od;
          const order: Record<string, number | boolean> = od.k === 'move' ? { lon: od.to[0], lat: od.to[1], attack: !!od.attack } : {};
          f.rt = null;
          f.od = { k: 'idle' };
          ctx.news('military', 'mil.news.halted', { name: f.n, target: ctx.state.world.controller[pr] ?? '', ...order }, { formation: f.id }, { countries: [f.c], importance: 1 });
        }
      }
    }
  }
}

function arrive(ctx: Ctx, A: Apis3, f: Formation, end: LonLat): void {
  f.p = [r4(end[0]), r4(end[1])];
  f.rt = null;
  delete f.ps;
  envOf(ctx.world).legs.delete(f.id);
  if (f.d !== 'air') f.pr = ctx.world.locateProvince(f.p[0], f.p[1]);
  if (f.od.k === 'strike') {
    onStrikeArrival(ctx, A, f);
    return;
  }
  if (f.d === 'air') {
    const ai = nearestAirfield(ctx, A, f, f.p, 8);
    if (ai !== null) f.home = { kind: 'airport', index: ai };
    f.pr = null;
    // a redeployment in hops: on to the next airfield
    if (f.od.k === 'move' && f.od.via?.length) {
      const [next, ...rest] = f.od.via;
      f.od = { k: 'move', to: next, ...(rest.length ? { via: rest } : {}) };
      f.pend = true;
      return;
    }
  }
  // reinforcements: merge into the formation they were sent to, or keep after it if it moved on
  if (f.od.k === 'move' && f.od.join) {
    const host = S(ctx).forms[f.od.join];
    if (host && host.c === f.c && host.d === f.d && !host.cr) {
      if (dist(host.p, f.p) <= 8 && !host.bt) { f.od = { k: 'idle' }; mergeFormations(ctx, host, f); return; }
      if (orderMove(ctx, A, f, host.p, { join: host.id }).ok) return;
    }
  }
  // reached the spot but the enemy being chased has moved on: keep after it
  const prey = f.od.k === 'move' && f.od.chase ? chaseTarget(ctx, A, f) : null;
  if (prey && f.od.k === 'move' && dist(prey.p, f.p) > 3 && orderMove(ctx, A, f, leadPoint(ctx, A, f, prey), { attack: true, chase: f.od.chase }).ok) return;
  if (f.od.k !== 'blockade') f.od = { k: 'idle' };
}

/** Where to head to catch `prey`: a point ahead of it on its own route (the roads it really takes), as far ahead as it
 * will have marched by the time the hunter gets there given both speeds; where it stands when it is not moving. */
function leadPoint(ctx: Ctx, A: Apis3, f: Formation, prey: Formation): LonLat {
  const here: LonLat = [r4(prey.p[0]), r4(prey.p[1])];
  if (prey.od.k !== 'move' || !prey.rt) return here;
  const pts = routePolyline(ctx, prey.rt, 400);
  if (pts.length < 2) return here;
  const r = clamp(speedOf(A, prey, 'road') / Math.max(0.1, speedOf(A, f, 'road')), 0.2, 0.8);
  let ahead = (dist(f.p, prey.p) * r) / (1 - r);
  // continue from the route point nearest to the prey
  let k = 0, bd = Infinity;
  for (let i = 0; i < pts.length; i++) { const d = dist(pts[i], prey.p); if (d < bd) (bd = d), (k = i); }
  let at: LonLat = prey.p;
  for (let i = k + 1; i < pts.length; i++) {
    const step = dist(at, pts[i]);
    if (step >= ahead) {
      const t = step > 0 ? ahead / step : 0;
      return [r4(at[0] + (pts[i][0] - at[0]) * t), r4(at[1] + (pts[i][1] - at[1]) * t)];
    }
    ahead -= step;
    at = pts[i];
  }
  return [r4(at[0]), r4(at[1])];
}

/** The enemy formation `f` is chasing, while the chase still makes sense (it exists, is on the map and is an enemy). */
function chaseTarget(ctx: Ctx, A: Apis3, f: Formation): Formation | null {
  const id = f.od.k === 'move' ? f.od.chase : f.od.k === 'strike' && f.od.phase === 'out' && f.od.target.kind === 'formation' ? f.od.target.id : undefined;
  const t = id ? S(ctx).forms[id] : undefined;
  if (!t || t.cr || !A.dip?.atWar(f.c, t.c)) return null;
  return t;
}

/** Hourly: units sent after an enemy formation (and aircraft striking one) re-aim at where it is now, not where it was
 * when the order was given. A chase that no longer makes sense becomes a plain move to the last known spot. */
export function followTargets(ctx: Ctx, A: Apis3): void {
  for (const f of allForms(ctx)) {
    const od = f.od;
    if (od.k === 'move' && od.chase) {
      const t = chaseTarget(ctx, A, f);
      if (!t) { delete od.chase; continue; }
      // re-plan only when the prey has strayed far from the route's end compared with the way left: a fresh road route
      // starts by going back to the nearest road node, so re-planning every hour would keep the hunter from ever advancing
      const aim = leadPoint(ctx, A, f, t);
      if (f.bt || f.pend || dist(aim, od.to) < Math.max(5, 0.4 * dist(f.p, aim))) continue;
      od.to = aim;
      f.rt = null;
      f.pend = true;
    } else if (od.k === 'move' && od.join) {
      const host = S(ctx).forms[od.join];
      if (!host || host.c !== f.c) { delete od.join; continue; }
      if (f.bt || f.pend || dist(host.p, od.to) < Math.max(5, 0.3 * dist(f.p, host.p))) continue;
      od.to = [r4(host.p[0]), r4(host.p[1])];
      f.rt = null;
      f.pend = true;
    } else if (od.k === 'strike' && od.phase === 'out' && f.rt) {
      const t = chaseTarget(ctx, A, f);
      const end: LonLat = [f.rt.w[f.rt.w.length - 2], f.rt.w[f.rt.w.length - 1]];
      if (!t || dist(t.p, end) < 5) continue;
      const r = planAir(A, f, t.p);
      if (r.ok) f.rt = r.route;
    }
  }
}

// ------------------------------------------------------------------ embark / disembark

const HEAVY = new Set(['armor', 'artillery', 'mlrs', 'air_defense', 'mech_infantry', 'logistics']);
/** By air a heavy battalion (tanks, guns, vehicles) takes the room of this many light ones: a tank battalion needs
 * two transport-plane groups. Helicopters carry no heavy load; heavy loads only unload with the plane on an airfield. */
const HEAVY_AIR_LOAD = 4;

const isHeavy = (f: Formation) => f.u.some((s) => HEAVY.has(s.t));
const hasPlanes = (carrier: Formation) => carrier.u.some((s) => s.t === 'air_transport' && s.s > 0.04);
const cargoOf = (ctx: Ctx, carrier: Formation) => Object.values(S(ctx).forms).filter((o) => o.cr === carrier.id);
const loadOf = (f: Formation, carrier: Formation) => f.u.reduce((a, s) => a + s.k * (carrier.d === 'air' && HEAVY.has(s.t) ? HEAVY_AIR_LOAD : 1), 0);

export function carryCapacity(f: Formation): number {
  let c = 0;
  for (const s of f.u) c += UNITS[s.t].cap * s.k * s.s;
  return c;
}
export function carriedLoad(ctx: Ctx, carrier: Formation): number {
  let l = 0;
  for (const id in S(ctx).forms) {
    const o = S(ctx).forms[id];
    if (o.cr === carrier.id) l += loadOf(o, carrier);
  }
  return l;
}

export function embark(ctx: Ctx, f: Formation, carrier: Formation): CommandResult {
  if (f.d !== 'land' || f.c !== carrier.c || f.bt || f.cr || carrier.d === 'land') return fail('err.mil.cannotEmbark');
  if (dist(f.p, carrier.p) > 30) return fail('err.mil.tooFar');
  if (carrier.d === 'air' && isHeavy(f) && !hasPlanes(carrier)) return fail('err.mil.tooHeavy');
  const need = loadOf(f, carrier);
  if (carriedLoad(ctx, carrier) + need > carryCapacity(carrier)) return fail('err.mil.noCapacity');
  f.cr = carrier.id;
  f.rt = null;
  f.od = { k: 'idle' };
  f.p = carrier.p;
  return { ok: true };
}

export function disembark(ctx: Ctx, A: Apis3, f: Formation): CommandResult {
  const carrier = f.cr ? S(ctx).forms[f.cr] : null;
  if (!carrier) return fail('err.mil.notEmbarked');
  if (carrier.d === 'air') {
    const p = carrier.p;
    const landed = !carrier.rt && carrier.od.k === 'idle' && nearestAirfield(ctx, A, carrier, p, 8) !== null;
    // tanks and guns come off a plane standing on an airfield; light troops may jump anywhere, even in flight
    if (isHeavy(f) && !landed) return fail('err.mil.heavyNeedsAirfield');
    if (ctx.world.isSea(p[0], p[1])) return fail('err.mil.noLanding');
    const pr = ctx.world.locateProvince(p[0], p[1]);
    if (pr && !f.reb && !mayEnter(A, f.c, ctx.state.world.controller[pr] ?? f.c)) return fail('err.mil.noAccess');
    delete f.cr;
    f.p = [r4(p[0]), r4(p[1])];
    f.pr = pr;
    if (!landed) {
      // the jump scatters the men: organisation drops, and the detailed battle opens with them under parachutes
      f.pd = ctx.state.time.hours;
      f.o = r3(f.o * 0.85);
      // once empty, the planes head back to the nearest airfield
      if (!cargoOf(ctx, carrier).length && !carrier.bt) orderMove(ctx, A, carrier, carrier.p);
    }
    return { ok: true };
  }
  for (let r = 5; r <= 60; r += 5)
    for (let a = 0; a < 360; a += 22.5) {
      const p = destination(carrier.p, a, r);
      if (ctx.world.isSea(p[0], p[1])) continue;
      const pr = ctx.world.locateProvince(p[0], p[1]);
      if (pr && !f.reb && !mayEnter(A, f.c, ctx.state.world.controller[pr] ?? f.c)) continue;
      delete f.cr;
      f.p = [r4(p[0]), r4(p[1])];
      f.pr = pr;
      f.o = r3(f.o * 0.7);
      return { ok: true };
    }
  return fail('err.mil.noLanding');
}

// ------------------------------------------------------------------ after a peace: going home, disarmament

/** The nearest city of `c` that `c` controls (where a withdrawing formation heads), or null without any. */
function homePoint(ctx: Ctx, c: CountryId, from: LonLat): LonLat | null {
  const w = ctx.world, ctl = ctx.state.world.controller;
  let best: LonLat | null = null, bd = Infinity;
  for (const i of w.citiesByCountry.get(c) ?? []) {
    const city = w.cities[i];
    if (city.provinceId && (ctl[city.provinceId] ?? c) !== c) continue;
    const d = dist(from, [city.lon, city.lat]);
    if (d < bd) (bd = d), (best = [city.lon, city.lat]);
  }
  return best;
}

/** Sends `c`'s land formations standing in territory controlled by `host`, where they have no access, back home with a
 * safe-conduct through it. Returns how many were sent. */
export function withdrawFrom(ctx: Ctx, A: Apis3, c: CountryId, host: CountryId): number {
  const ctl = ctx.state.world.controller;
  let n = 0;
  for (const f of formationsOf(ctx, c)) {
    if (f.d !== 'land' || f.cr || f.bt || f.reb || !f.pr || (ctl[f.pr] ?? c) !== host || mayEnter(A, c, host)) continue;
    const home = homePoint(ctx, c, f.p);
    if (home && orderMove(ctx, A, f, home, { pass: host }).ok) n++;
  }
  return n;
}

/** Peace term: `c` demobilises about `frac` of its land army (weakest formations first). Returns the share removed. */
export function disarm(ctx: Ctx, c: CountryId, frac: number): number {
  const land = formationsOf(ctx, c).filter((f) => f.d === 'land' && !f.reb && !f.bt);
  const size = (f: Formation) => f.u.reduce((a, s) => a + s.k * s.s, 0);
  const total = land.reduce((a, f) => a + size(f), 0);
  if (total <= 0) return 0;
  let cut = 0;
  for (const f of land.sort((a, b) => size(a) - size(b))) {
    if (cut >= frac * total) break;
    cut += size(f);
    removeFormation(ctx, f, false);
  }
  return cut / total;
}

/** Daily: computer-run armies do not linger where they have no right to be (after a peace, a lost access...): they go home.
 * The player's are left to the player, who sends them home from the diplomacy panel. */
export function strayDay(ctx: Ctx, A: Apis3): void {
  const player = ctx.state.meta.playerCountryId, ctl = ctx.state.world.controller;
  const hosts = new Map<CountryId, Set<CountryId>>();
  for (const f of allForms(ctx)) {
    if (f.c === player || f.d !== 'land' || f.cr || f.bt || f.reb || f.ps || !f.pr) continue;
    const host = ctl[f.pr] ?? f.c;
    if (host === f.c || mayEnter(A, f.c, host)) continue;
    let set = hosts.get(f.c);
    if (!set) hosts.set(f.c, (set = new Set()));
    set.add(host);
  }
  for (const [c, set] of hosts) for (const host of set) withdrawFrom(ctx, A, c, host);
}
