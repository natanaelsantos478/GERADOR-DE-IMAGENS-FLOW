/** The game's water on the close-up map: the map's own water (lakes, reservoirs, rivers of the vector data) is what
 * changes — a lake whose dam broke dries to a mud bed, a new reservoir or a flood is painted with the same water.
 * The units layer publishes the bands; the city tiles paint them into their ground raster (roads.ts) and repaint
 * when they change. */
import type { TileRef } from './geo';

export interface GameWaterBand {
  /** reservoir / flood: water added; drained: the map's water there dries (level = how dry, 0..1). */
  kind: 'reservoir' | 'flood' | 'drained';
  pts: [number, number][];
  /** width (km) at each point */
  w: number[];
  level: number;
}

let bands: GameWaterBand[] = [];
let key = '';
let version = 0;

export function setGameWater(next: GameWaterBand[]): void {
  // repaints are costly: only when a band appears/disappears or its level moves by 5 %
  const k = next.map((b) => `${b.kind}${b.pts.length}:${b.pts[0]?.[0].toFixed(3)}:${Math.round(b.level * 20)}`).join('|');
  if (k === key) return;
  key = k;
  bands = next;
  version++;
}
export const gameWater = () => ({ bands, version });

/** Band outline in lon/lat: the centre line offset to both sides by half the width (scaled by `scale`). */
export function bandRing(pts: [number, number][], w: number[], scale: number): [number, number][] {
  const left: [number, number][] = [], right: [number, number][] = [];
  for (let i = 0; i < pts.length; i++) {
    const a = pts[Math.max(0, i - 1)], b = pts[Math.min(pts.length - 1, i + 1)];
    const k = Math.cos((pts[i][1] * Math.PI) / 180);
    let dx = (b[0] - a[0]) * k, dy = b[1] - a[1];
    const n = Math.hypot(dx, dy) || 1;
    dx /= n; dy /= n;
    const half = (w[i] * scale) / 2 / 111;
    left.push([pts[i][0] - (dy * half) / k, pts[i][1] + dx * half]);
    right.push([pts[i][0] + (dy * half) / k, pts[i][1] - dx * half]);
  }
  return [...left, ...right.reverse()];
}

/** Does a band come near a tile (cheap box test, with its widest half width as margin)? */
export function bandTouches(b: GameWaterBand, t: TileRef): boolean {
  const m = Math.max(...b.w, 1) / 111;
  return b.pts.some(([lo, la]) => lo > t.west - m && lo < t.east + m && la > t.south - m && la < t.north + m);
}

/** lon/lat to the tile's local metres (x east, y north from its centre), the inverse of geo.projector(). */
export function toTile(t: TileRef, lon: number, lat: number, zoom: number): [number, number] {
  const n = 2 ** zoom;
  const gx = ((lon + 180) / 360) * n;
  const r = (lat * Math.PI) / 180;
  const gy = ((1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2) * n;
  return [(gx - (t.x + 0.5)) * t.sizeM, (t.y + 0.5 - gy) * t.sizeM];
}
