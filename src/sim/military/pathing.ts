/** Route planning: land (A* on the road graph + off-road), sea (A* on the navgrid, cached) and air (great circle). */
import { aStar } from '../../core/astar';
import type { Ctx, LonLat, PathPreview } from '../../core/contracts';
import { EARTH_RADIUS_KM, greatCirclePoints, interpolateGreatCircle } from '../../core/geo';
import { UNITS } from './catalog';
import { type Apis3, canEnter, clamp, dist, envOf, mod, nearestRoadNode200, nodeProvArr, nodeProvince, roadComponents } from './env';
import type { Formation, Route } from './types';

const RAD = Math.PI / 180;
export const CLS_FAC = [1, 0.85, 0.6, 0.95, 0.25];

export interface Budget {
  left: number;
}
export type PlanResult = { ok: true; route: Route } | { ok: false; reason: string };

/** Share of the day a land column actually covers ground at its march speed: halts, rest, refuelling, traffic and
 * regrouping take the rest. Without it an armoured column ran 40 km/h for 24 h (~960 km a day, half a country);
 * now ~190 km a day on good roads. Men on foot (slow units) march about half the day: ~25-30 km a day once roads,
 * relief and weather are counted. Faster movement is by air (airlift, then a parachute drop). */
export const MARCH_DUTY = 0.2;
export const FOOT_DUTY = 0.5;

/** Slowest relevant unit speed (km/h, averaged over the day for land) of a formation for a movement kind. */
export function speedOf(A: Apis3, f: Formation, kind: 'road' | 'off' | 'sea' | 'fly'): number {
  let v = Infinity, road = Infinity;
  for (const s of f.u) if (s.s > 0.04) {
    const t = UNITS[s.t];
    if (t[kind] > 0 && t[kind] < v) v = t[kind];
    if (t.road > 0 && t.road < road) road = t.road;
  }
  if (v === Infinity) v = 0;
  // a column that has men on foot (road speed up to 12 km/h) moves at their pace and rhythm
  const duty = road <= 12 ? FOOT_DUTY : MARCH_DUTY;
  const m = kind === 'sea' ? mod(A, f.c, 'mil.naval.speed') : kind === 'fly' ? 1 : mod(A, f.c, 'mil.speed') * duty;
  return v * m;
}

/** Province ruggedness factor for off-road movement. */
export function reliefFactor(ctx: Ctx, provinceId: string | null): number {
  const p = provinceId ? ctx.world.provinceById.get(provinceId) : null;
  return 1 / (1 + 1.6 * (p ? p.rugged : 0.3));
}

const roadDmgFac = (ctx: Ctx, e: number) => 1 - 0.95 * (ctx.state.world.roadDamage[e] ?? 0);
export const edgeSpeedFactor = (ctx: Ctx, e: number) => CLS_FAC[ctx.world.roads.edgeCls[e]] * roadDmgFac(ctx, e);

// ------------------------------------------------------------------ roads and railways built in the game
// A highway or railway the player (or the computer) builds links two nodes of the road graph; routes take it like any
// road. In a route it is a "virtual" edge: code -(2·j + dir) - 1 for link j (real edges are 2·e + dir, never negative).
export interface Link { a: number; b: number; km: number; rail: boolean; pts: LonLat[] }
/** Speed factor of a new highway (like a primary road) and of a railway (trains carry troops and supplies faster). */
const LINK_FAC = { road: 0.95, rail: 1.4 };
const linkCache = new WeakMap<object, { key: string; list: Link[]; adj: Map<number, number[]> }>();
export function gameLinks(ctx: Ctx): { list: Link[]; adj: Map<number, number[]> } {
  const recs = Object.values((ctx.state as { economy?: { structures?: Record<string, { kind: string; progress: number; damage: number; nodes?: [number, number] }> } }).economy?.structures ?? {})
    .filter((s) => (s.kind === 'road' || s.kind === 'railway') && s.progress >= 1 && s.nodes && s.damage < 0.9);
  const key = recs.map((s) => `${s.kind}${s.nodes![0]}-${s.nodes![1]}`).join(',');
  const hit = linkCache.get(ctx.state);
  if (hit && hit.key === key) return hit;
  const g = ctx.world.roads, list: Link[] = [], adj = new Map<number, number[]>();
  for (const s of recs) {
    const [a, b] = s.nodes!;
    const pa: LonLat = [g.nodeLon[a], g.nodeLat[a]], pb: LonLat = [g.nodeLon[b], g.nodeLat[b]];
    const j = list.push({ a, b, km: dist(pa, pb) * 1.15, rail: s.kind === 'railway', pts: [pa, pb] }) - 1;
    for (const n of [a, b]) { const l = adj.get(n); if (l) l.push(j); else adj.set(n, [j]); }
  }
  const v = { key, list, adj };
  linkCache.set(ctx.state, v);
  return v;
}
export const linkCode = (j: number, dir: 0 | 1) => -(2 * j + dir) - 1;
const linkOf = (code: number) => { const x = -code - 1; return { j: x >> 1, dir: x & 1 }; };
/** Speed factor of any route edge code (real road edge or built link). */
export function codeSpeedFactor(ctx: Ctx, code: number): number {
  if (code >= 0) return edgeSpeedFactor(ctx, code >> 1);
  const L = gameLinks(ctx).list[linkOf(code).j];
  return L ? (L.rail ? LINK_FAC.rail : LINK_FAC.road) : 0.6;
}

function makeRoute(m: Route['m'], w: number[], ed: number[], tot: number, eta: number): Route {
  return { m, w, ed, i: 0, km: 0, tot: Math.round(tot), dn: 0, eta: Math.round(eta * 10) / 10 };
}

// ------------------------------------------------------------------ land

/** Samples a straight line: false when it crosses sea or forbidden territory; also returns mean relief. */
function straightLand(ctx: Ctx, A: Apis3, f: Formation, a: LonLat, b: LonLat): { ok: boolean; relief: number } {
  const km = dist(a, b);
  const n = Math.max(1, Math.ceil(km / 12));
  let relief = 0;
  for (let i = 0; i <= n; i++) {
    const p = interpolateGreatCircle(a, b, i / n);
    if (ctx.world.isSea(p[0], p[1])) return { ok: false, relief: 0 };
    const pid = ctx.world.nearestProvince(p[0], p[1], 20);
    if (pid && !f.reb) {
      if (!canEnter(A, f, ctx.state.world.controller[pid] ?? f.c)) return { ok: false, relief: 0 };
    }
    relief += reliefFactor(ctx, pid);
  }
  return { ok: true, relief: relief / (n + 1) };
}

/** Same-hour cache of road searches (hour-exact so reloaded saves replay identically) shared by formations of one country with the same endpoints (groups ordered together). */
/** Search counters (read by the forced-war perf scenario). */
const MAX_NODES = 60_000;
/** Weighted A*: 1.5 expands ~5x fewer road nodes; measured routes are on average 1.6% (worst 17%) slower than optimal. */
const HEUR_W = 1.5;
const NEG_TTL_H = 96;
export const pathStats = { searches: 0, failed: 0, expanded: 0, hits: 0, negHits: 0 };
// The cache is a pure accelerator: it is valid for ONE state object at ONE hour, and a hit charges the budget and applies the same side effects
// as a fresh search (so results never depend on call history or on which game copy filled it).
let pathDay = -1;
let pathOwner: object | null = null;
interface PathEntry { res: ReturnType<typeof aStar>; cap: number }
const pathCache = new Map<string, PathEntry>();

export function planLand(ctx: Ctx, A: Apis3, f: Formation, to: LonLat, budget: Budget): PlanResult {
  const w = ctx.world, g = w.roads;
  const vRoad = speedOf(A, f, 'road'), vOff = speedOf(A, f, 'off');
  if (vOff <= 0) return { ok: false, reason: 'err.mil.cannotMove' };
  const total = dist(f.p, to);
  const dest = w.nearestProvince(to[0], to[1], 30);
  if (dest && !f.reb && !canEnter(A, f, ctx.state.world.controller[dest] ?? f.c)) return { ok: false, reason: 'err.mil.noAccess' };
  if (w.isSea(to[0], to[1])) return { ok: false, reason: 'err.mil.destSea' };

  let offHours = Infinity;
  if (total <= 700) {
    const s = straightLand(ctx, A, f, f.p, to);
    if (s.ok) offHours = total / (vOff * s.relief);
  }
  let roadRoute: Route | null = null;
  let roadHours = Infinity;
  const na = nearestRoadNode200(w, f.p[0], f.p[1]), nz = nearestRoadNode200(w, to[0], to[1]);
  if (na !== null && nz !== null && vRoad > 0 && offHours > 8) {
    const comp = roadComponents(w);
    if (comp[na] === comp[nz]) {
      const zLon = g.nodeLon[nz], zLat = g.nodeLat[nz];
      const env = envOf(w);
      const prov = nodeProvArr(w), accSt = env.accStamp, accVal = env.accVal, stamp = ++env.accN;
      const ctlMap = ctx.state.world.controller, provs = w.provinces, dmg = ctx.state.world.roadDamage;
      const okNode = (n: number) => {
        if (f.reb) return true;
        let pi = prov[n];
        if (pi === -2) { nodeProvince(w, n); pi = prov[n]; }
        if (pi < 0) return true;
        if (accSt[pi] !== stamp) {
          accSt[pi] = stamp;
          accVal[pi] = canEnter(A, f, ctlMap[provs[pi].id] ?? f.c) ? 1 : 0;
        }
        return accVal[pi] === 1;
      };
      const vr = vRoad, edgeKm = g.edgeKm, edgeCls = g.edgeCls;
      const edgeHours = (e: number) => edgeKm[e] / (vr * Math.max(0.04, CLS_FAC[edgeCls[e]] * (1 - 0.95 * (dmg[e] ?? 0))));
      const cosLat = env.cosLat ?? (env.cosLat = Float64Array.from(g.nodeLat, (v) => Math.cos(v * RAD)));
      const adjStart = g.adjStart, adjEdge = g.adjEdge, eA = g.edgeA, eB = g.edgeB;
      const cz = cosLat[nz], twoR = 2 * EARTH_RADIUS_KM, nLon = g.nodeLon, nLat = g.nodeLat;
      const day = ctx.state.time.hours;
      if (day !== pathDay || pathOwner !== ctx.state || pathCache.size > 600) (pathDay = day), (pathOwner = ctx.state), pathCache.clear();
      const links = gameLinks(ctx);
      const linkHours = (L: Link) => L.km / (vr * (L.rail ? LINK_FAC.rail : LINK_FAC.road));
      const ck = `${f.c}|${na}|${nz}|${Math.round(vRoad)}|${f.reb ? 1 : 0}|${links.list.length}`;
      const hit = pathCache.get(ck);
      // Impossible/too-costly routes are remembered in the (serialized) state for NEG_TTL_H hours so the AI re-issuing the same order does not
      // repeat a 100k-node failed search every day; a per-search node cap and the per-tick budget bound the rest.
      const mil = ctx.state.military, neg = (mil.np ??= {});
      const until = neg[ck];
      let res: ReturnType<typeof aStar>;
      const fail = () => {
        pathStats.failed++;
        neg[ck] = day + NEG_TTL_H;
        const keys = Object.keys(neg);
        if (keys.length > 500) for (const k of keys) if (neg[k] <= day) delete neg[k];
      };
      if (until !== undefined && until > day) { res = null; pathStats.negHits++; }
      else {
        // Real routes need â‰¤ ~4 expansions per straight-line km; a generous 15/km bound keeps short impossible trips (blocked border) from flooding 60k nodes.
        const cap = Math.max(2000, Math.floor(Math.min(MAX_NODES, budget.left, 2000 + 15 * total)));
        if (hit !== undefined && (hit.res ? hit.res.expanded <= cap : hit.cap >= cap)) {
          // Same outcome a fresh search with this cap would give (A* is deterministic), same budget charge.
          res = hit.res && hit.res.expanded <= cap ? hit.res : null;
          pathStats.hits++;
          budget.left -= res ? res.expanded : cap;
          if (!res) { pathStats.negHits++; fail(); }
        } else {
          res = aStar(
            {
              neighbors(n, visit) {
                for (let k = adjStart[n], kEnd = adjStart[n + 1]; k < kEnd; k++) {
                  const e = adjEdge[k], o = eA[e] === n ? eB[e] : eA[e];
                  if (okNode(o)) visit(o, edgeHours(e));
                }
                // highways and railways built in the game
                for (const j of links.adj.get(n) ?? []) {
                  const L = links.list[j], o = L.a === n ? L.b : L.a;
                  if (okNode(o)) visit(o, linkHours(L));
                }
              },
              heuristic: (n) => {
                const dLat = (zLat - nLat[n]) * RAD, dLon = (zLon - nLon[n]) * RAD;
                const a = Math.sin(dLat / 2) ** 2 + cosLat[n] * cz * Math.sin(dLon / 2) ** 2;
                return (HEUR_W * twoR * Math.asin(Math.min(1, Math.sqrt(a)))) / vRoad;
              },
              isGoal: (n) => n === nz,
            },
            na,
            { nodeCount: g.nodeCount, maxExpanded: cap },
          );
          pathStats.searches++;
          pathStats.expanded += res ? res.expanded : cap;
          budget.left -= res ? res.expanded : cap;
          if (!res) fail();
          pathCache.set(ck, { res, cap });
        }
      }
      if (res) {
        const ed: number[] = [];
        let km = 0;
        for (let i = 1; i < res.path.length; i++) {
          const a = res.path[i - 1], b = res.path[i];
          let best = -1, bc = Infinity;
          for (let k = g.adjStart[a]; k < g.adjStart[a + 1]; k++) {
            const e = g.adjEdge[k];
            if (g.otherEnd(e, a) === b && edgeHours(e) < bc) (bc = edgeHours(e)), (best = e);
          }
          let link = -1;
          for (const j of links.adj.get(a) ?? []) {
            const L = links.list[j];
            if ((L.a === a ? L.b : L.a) === b && linkHours(L) < bc) (bc = linkHours(L)), (link = j);
          }
          if (link >= 0) {
            ed.push(linkCode(link, links.list[link].a === a ? 0 : 1));
            km += links.list[link].km;
            continue;
          }
          ed.push(best * 2 + (g.edgeB[best] === a && g.edgeA[best] !== a ? 1 : 0));
          km += g.edgeKm[best];
        }
        const ap = dist(f.p, [g.nodeLon[na], g.nodeLat[na]]), fp = dist([zLon, zLat], to);
        roadHours = res.cost + ap / vOff + fp / vOff;
        roadRoute = makeRoute('road', [f.p[0], f.p[1], g.nodeLon[na], g.nodeLat[na], zLon, zLat, to[0], to[1]], ed, km + ap + fp, roadHours);
      }
    }
  }
  if (offHours === Infinity && !roadRoute) return { ok: false, reason: total > 700 || na === null ? 'err.mil.noLandPath' : 'err.mil.noLandPath' };
  if (offHours <= roadHours) return { ok: true, route: makeRoute('offroad', [f.p[0], f.p[1], to[0], to[1]], [], total, offHours) };
  return { ok: true, route: roadRoute! };
}

// ------------------------------------------------------------------ sea

function nearestSeaCell(ctx: Ctx, p: LonLat, maxR = 6): [number, number] | null {
  const ng = ctx.world.navGrid;
  const [cx, cy] = ng.cellOf(p[0], p[1]);
  if (ng.isSeaCell(cx, cy)) return [cx, cy];
  for (let r = 1; r <= maxR; r++)
    for (let dy = -r; dy <= r; dy++)
      for (let dx = -r; dx <= r; dx++) {
        if (Math.max(Math.abs(dx), Math.abs(dy)) !== r) continue;
        const x = (cx + dx + ng.w) % ng.w, y = clamp(cy + dy, 0, ng.h - 1);
        if (ng.isSeaCell(x, y)) return [x, y];
      }
  return null;
}

function seaLos(ctx: Ctx, a: LonLat, b: LonLat): boolean {
  const ng = ctx.world.navGrid;
  const km = dist(a, b);
  if (km > 350) return false;
  const n = Math.ceil(km / 12);
  for (let i = 1; i < n; i++) {
    const p = interpolateGreatCircle(a, b, i / n);
    const [x, y] = ng.cellOf(p[0], p[1]);
    if (!ng.isSeaCell(x, y)) return false;
  }
  return true;
}

export function planSea(ctx: Ctx, A: Apis3, f: Formation, to: LonLat, budget: Budget): PlanResult {
  const ng = ctx.world.navGrid;
  const env = envOf(ctx.world);
  const v = speedOf(A, f, 'sea');
  if (v <= 0) return { ok: false, reason: 'err.mil.cannotMove' };
  const s = nearestSeaCell(ctx, f.p), g = nearestSeaCell(ctx, to);
  if (!s || !g) return { ok: false, reason: 'err.mil.noSeaPath' };
  const key = `${s[0]},${s[1]}>${g[0]},${g[1]}`;
  const seaHit = env.seaCache.get(key);
  let cells: number[] | undefined;
  const seaCap = Math.max(5000, Math.min(400_000, budget.left));
  // A hit charges the same budget a fresh search would (cache never changes outcomes or budget flow).
  if (seaHit && seaHit.cost <= seaCap) { cells = seaHit.cells; budget.left -= seaHit.cost; }
  else if (seaHit) { budget.left -= 400_000; return { ok: false, reason: 'err.mil.noSeaPath' }; }
  else {
    const W = ng.w;
    const goalC = ng.cellCenter(g[0], g[1]);
    const res = aStar(
      {
        neighbors(n, visit) {
          const x = n % W, y = (n - x) / W;
          const c = ng.cellCenter(x, y);
          for (let dy = -1; dy <= 1; dy++) {
            const ny = y + dy;
            if (ny < 0 || ny >= ng.h) continue;
            for (let dx = -1; dx <= 1; dx++) {
              if (!dx && !dy) continue;
              const nx = (x + dx + W) % W;
              if (!ng.isSeaCell(nx, ny)) continue;
              if (dx && dy && (!ng.isSeaCell(nx, y) || !ng.isSeaCell(x, ny))) continue;
              visit(ny * W + nx, dist(c, ng.cellCenter(nx, ny)));
            }
          }
        },
        heuristic: (n) => dist(ng.cellCenter(n % W, (n / W) | 0), goalC),
        isGoal: (n) => n === g[1] * W + g[0],
      },
      s[1] * W + s[0],
      { maxExpanded: seaCap },
    );
    budget.left -= res ? res.expanded : 400_000;
    if (!res) return { ok: false, reason: 'err.mil.noSeaPath' };
    // Visibility smoothing keeps few waypoints (flat lon,lat pairs).
    const pts = res.path.map((n) => ng.cellCenter(n % W, (n / W) | 0));
    const out: number[] = [];
    let i = 0;
    while (i < pts.length - 1) {
      let j = Math.min(pts.length - 1, i + 1);
      for (let k = pts.length - 1; k > i + 1; k--) if (seaLos(ctx, pts[i], pts[k])) { j = k; break; }
      out.push(pts[j][0], pts[j][1]);
      i = j;
    }
    cells = out.map((n) => Math.round(n * 1000) / 1000);
    if (env.seaCache.size > 300) env.seaCache.delete(env.seaCache.keys().next().value as string);
    env.seaCache.set(key, { cells, cost: res.expanded });
  }
  const w = [f.p[0], f.p[1], ...cells, to[0], to[1]];
  let km = 0;
  for (let i = 2; i < w.length; i += 2) km += dist([w[i - 2], w[i - 1]], [w[i], w[i + 1]]);
  return { ok: true, route: makeRoute('sea', w, [], km, km / v) };
}

// ------------------------------------------------------------------ air

export function planAir(A: Apis3, f: Formation, to: LonLat): PlanResult {
  const v = speedOf(A, f, 'fly');
  if (v <= 0) return { ok: false, reason: 'err.mil.cannotMove' };
  const km = dist(f.p, to);
  return { ok: true, route: makeRoute('air', [f.p[0], f.p[1], to[0], to[1]], [], km, km / v) };
}

/** Max one-way ferry/combat radius (km) of an air formation (shortest-range unit decides). */
export function airRadius(A: Apis3, f: Formation): number {
  let r = Infinity;
  for (const s of f.u) if (s.s > 0.04 && UNITS[s.t].radius > 0) r = Math.min(r, UNITS[s.t].radius);
  return (r === Infinity ? 0 : r) * mod(A, f.c, 'mil.air.range');
}

// ------------------------------------------------------------------ geometry & preview

/** Polyline of one route leg. Road routes: leg 0 approach, 1..n edges, n+1 final. */
export function legPoints(ctx: Ctx, rt: Route, i: number): LonLat[] {
  const g = ctx.world.roads, w = rt.w;
  if (rt.m === 'road') {
    if (i === 0) return [[w[0], w[1]], [w[2], w[3]]];
    if (i > rt.ed.length) return [[w[4], w[5]], [w[6], w[7]]];
    const code = rt.ed[i - 1];
    if (code < 0) {
      const { j, dir } = linkOf(code);
      const L = gameLinks(ctx).list[j];
      if (!L) return [[w[2], w[3]], [w[4], w[5]]];
      return dir ? L.pts.slice().reverse() : L.pts.slice();
    }
    const pts = g.edgeGeometry(code >> 1);
    return code & 1 ? pts.slice().reverse() : pts;
  }
  const out: LonLat[] = [];
  for (let k = 0; k < w.length; k += 2) out.push([w[k], w[k + 1]]);
  return out;
}
export const legCount = (rt: Route) => (rt.m === 'road' ? rt.ed.length + 2 : 1);

export function routePolyline(ctx: Ctx, rt: Route, maxPoints = 300): LonLat[] {
  if (rt.m === 'air') return greatCirclePoints([rt.w[0], rt.w[1]], [rt.w[rt.w.length - 2], rt.w[rt.w.length - 1]], 24);
  const all: LonLat[] = [];
  for (let i = rt.i; i < legCount(rt); i++) for (const p of legPoints(ctx, rt, i)) all.push(p);
  const step = Math.max(1, Math.ceil(all.length / maxPoints));
  const out = all.filter((_, k) => k % step === 0);
  const last = all[all.length - 1];
  if (last && out[out.length - 1] !== last) out.push(last);
  return out;
}

export function previewOf(ctx: Ctx, A: Apis3, f: Formation, to: LonLat): PathPreview | null {
  const budget = { left: 120_000 };
  const r = f.d === 'land' ? planLand(ctx, A, f, to, budget) : f.d === 'naval' ? planSea(ctx, A, f, to, budget) : planAir(A, f, to);
  if (!r.ok) return null;
  const rt = r.route;
  const mode: PathPreview['mode'] = rt.m === 'road' ? 'road' : rt.m === 'offroad' ? 'offroad' : rt.m === 'sea' ? 'sea' : 'air';
  return { points: routePolyline(ctx, rt, 200), km: rt.tot, etaHours: rt.eta, mode };
}
