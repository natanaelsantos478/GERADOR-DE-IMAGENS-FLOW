/** Rivers (`rivers.json`, HydroRIVERS v1.0 / HydroSHEDS © WWF, see tools/data-osm/12_rivers.py): courses from one
 * confluence to the next with their mean discharge, the downstream course, and the vertices in 0.25° cells for
 * nearest-river queries. */
import { haversineKm } from '../core/geo';
import type { LonLat } from '../core/contracts';
import type { RiverHit, Rivers } from '../core/world-types';
export type { RiverHit, Rivers };

const EMPTY: Rivers = { n: 0, q0: new Float32Array(), q1: new Float32Array(), next: new Int32Array(), ups: [], start: new Int32Array(), len: new Int32Array(), lon: new Float32Array(), lat: new Float32Array(), vChain: new Int32Array() };

export function buildRivers(raw: unknown): Rivers {
  const d = raw as { n: number; scale: number; q0: number[]; q1: number[]; next: number[]; start: number[]; len: number[]; pts: number[] } | null;
  if (!d || !Array.isArray(d.pts)) return EMPTY;
  const nv = d.pts.length / 2, lon = new Float32Array(nv), lat = new Float32Array(nv), vChain = new Int32Array(nv);
  let x = 0, y = 0;
  for (let i = 0; i < nv; i++) {
    x += d.pts[2 * i]; y += d.pts[2 * i + 1];
    lon[i] = x / d.scale; lat[i] = y / d.scale;
  }
  for (let c = 0; c < d.n; c++) for (let k = 0; k < d.len[c]; k++) vChain[d.start[c] + k] = c;
  const ups: number[][] = Array.from({ length: d.n }, () => []);
  d.next.forEach((nx, c) => { if (nx >= 0) ups[nx].push(c); });
  return {
    n: d.n, q0: Float32Array.from(d.q0), q1: Float32Array.from(d.q1), next: Int32Array.from(d.next), ups: ups.map((u) => Int32Array.from(u)),
    start: Int32Array.from(d.start), len: Int32Array.from(d.len), lon, lat, vChain,
  };
}

const CELL = 0.25;
const cellKey = (x: number, y: number) => y * 1440 + x;

/** Nearest-river query over vertex cells. */
export function createRiverIndex(rv: Rivers): (lon: number, lat: number, maxKm: number) => RiverHit | null {
  const cells = new Map<number, number[]>();
  for (let i = 0; i < rv.lon.length; i++) {
    const k = cellKey(Math.floor((rv.lon[i] + 180) / CELL), Math.floor((rv.lat[i] + 90) / CELL));
    const l = cells.get(k);
    if (l) l.push(i); else cells.set(k, [i]);
  }
  return (lon, lat, maxKm) => {
    const cx = Math.floor((lon + 180) / CELL), cy = Math.floor((lat + 90) / CELL);
    const ry = Math.ceil(maxKm / (111 * CELL)) + 1, rx = Math.ceil(maxKm / (111 * CELL * Math.max(0.2, Math.cos((lat * Math.PI) / 180)))) + 1;
    let best = -1, bd = maxKm;
    for (let dy = -ry; dy <= ry; dy++) for (let dx = -rx; dx <= rx; dx++) {
      for (const i of cells.get(cellKey(((cx + dx) % 1440 + 1440) % 1440, cy + dy)) ?? []) {
        const km = haversineKm(lon, lat, rv.lon[i], rv.lat[i]);
        if (km <= bd) (bd = km), (best = i);
      }
    }
    if (best < 0) return null;
    const c = rv.vChain[best], t = rv.len[c] > 1 ? (best - rv.start[c]) / (rv.len[c] - 1) : 1;
    return { chain: c, vertex: best, km: bd, q: rv.q0[c] + (rv.q1[c] - rv.q0[c]) * t };
  };
}

/** Where a dam goes on the river near a point: the river's own point and the direction the water flows there
 * (bearing, degrees clockwise from north), or null when no river is within `km`. */
export function damSpot(rv: Rivers, nearest: (lon: number, lat: number, km: number) => RiverHit | null, lon: number, lat: number, km: number): { lon: number; lat: number; heading: number; q: number } | null {
  const hit = nearest(lon, lat, km);
  if (!hit) return null;
  const c = hit.chain, i = hit.vertex, last = rv.start[c] + rv.len[c] - 1;
  const a = i < last ? i : Math.max(rv.start[c], i - 1), b = i < last ? i + 1 : i;
  const dx = (rv.lon[b] - rv.lon[a]) * Math.cos((rv.lat[i] * Math.PI) / 180), dy = rv.lat[b] - rv.lat[a];
  const heading = ((Math.atan2(dx, dy) * 180) / Math.PI + 360) % 360;
  return { lon: rv.lon[i], lat: rv.lat[i], heading: Math.round(heading), q: hit.q };
}

/** The river's path from a vertex for `km`, downstream (following the flow) or upstream (always up the course
 * with the most water), with the discharge at each point. */
export function riverPath(rv: Rivers, vertex: number, km: number, dir: 'down' | 'up'): { p: LonLat; q: number }[] {
  const out: { p: LonLat; q: number }[] = [];
  let c = rv.vChain[vertex], i = vertex, left = km;
  const qAt = (cc: number, ii: number) => rv.q0[cc] + (rv.q1[cc] - rv.q0[cc]) * (rv.len[cc] > 1 ? (ii - rv.start[cc]) / (rv.len[cc] - 1) : 1);
  out.push({ p: [rv.lon[i], rv.lat[i]], q: qAt(c, i) });
  for (let guard = 0; guard < 100000 && left > 0; guard++) {
    const end = dir === 'down' ? rv.start[c] + rv.len[c] - 1 : rv.start[c];
    if (i === end) {
      if (dir === 'down') { c = rv.next[c]; if (c < 0) break; i = rv.start[c]; }
      else {
        const u = rv.ups[c];
        if (!u.length) break;
        let best = u[0];
        for (const x of u) if (rv.q1[x] > rv.q1[best]) best = x;
        c = best; i = rv.start[c] + rv.len[c] - 1;
      }
      continue;
    }
    const j = dir === 'down' ? i + 1 : i - 1;
    left -= haversineKm(rv.lon[i], rv.lat[i], rv.lon[j], rv.lat[j]);
    i = j;
    out.push({ p: [rv.lon[i], rv.lat[i]], q: qAt(c, i) });
  }
  return out;
}
