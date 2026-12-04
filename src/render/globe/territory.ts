/**
 * The war front on the map: the outline of everything the player holds (whole provinces plus the ground the troops
 * took, zone.ts) in gold, and the enemies' in red, with a light tint inside. Drawn per tile as a mask: the region is
 * filled, eroded by the line width, and the difference is the line, so it runs along the real province borders and the
 * shape of the taken ground (no straight segments) and moves as the troops advance.
 */
import type GeoJSONVT from 'geojson-vt';
import type { DrawTile } from './canvasProvider';
import { EXTENT, tracePath } from './vector';

export interface Side {
  rgb: [number, number, number];
  provinces: Set<string>;
  /** cells (lon/lat of the centre) held by this side outside its provinces */
  cells: [number, number][];
  /** cells held by the other side inside this side's provinces (holes) */
  holes: [number, number][];
}

const PAD = 8;
export class TerritoryPainter {
  sides: Side[] = [];
  cellDeg = 0.05;
  private a = document.createElement('canvas');
  private b = document.createElement('canvas');

  constructor(private provinces: GeoJSONVT) {}

  draw: DrawTile = (g, z, x, y, size) => {
    if (!this.sides.length) return false;
    const t = this.provinces.getTile(z, x, y);
    const n = 2 ** z, k = size / EXTENT, W = size + 2 * PAD;
    const px = (lon: number) => ((lon + 180) / 360 * n - x) * size + PAD;
    const py = (lat: number) => {
      const r = (Math.max(-85, Math.min(85, lat)) * Math.PI) / 180;
      return ((1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2 * n - y) * size + PAD;
    };
    const rad = Math.max(0.6, (this.cellDeg / 360) * n * size * 0.78);
    const w = z <= 4 ? 2 : z <= 7 ? 3 : 4;
    const inTile = (c: [number, number]) => { const X = px(c[0]), Y = py(c[1]); return X > -rad && X < W + rad && Y > -rad && Y < W + rad; };
    let drew = false;
    for (const s of this.sides) {
      const feats = t ? t.features.filter((f) => s.provinces.has((f.tags?.id as string) ?? '')) : [];
      const cells = s.cells.filter(inTile);
      if (!feats.length && !cells.length) continue;
      const A = this.a, B = this.b;
      A.width = A.height = B.width = B.height = W;
      const ga = A.getContext('2d')!, gb = B.getContext('2d')!;
      // A = the region's mask
      ga.fillStyle = '#000';
      ga.beginPath();
      ga.save(); ga.translate(PAD, PAD);
      for (const f of feats) tracePath(ga, f, k, true);
      ga.restore();
      ga.fill('evenodd');
      // the simplified borders of neighbouring provinces leave hairline gaps: close them, or the line would run
      // along every internal border
      ga.strokeStyle = '#000';
      ga.lineWidth = 3;
      ga.lineJoin = 'round';
      ga.stroke();
      ga.beginPath();
      for (const c of cells) { ga.moveTo(px(c[0]) + rad, py(c[1])); ga.arc(px(c[0]), py(c[1]), rad, 0, Math.PI * 2); }
      ga.fill();
      const holes = s.holes.filter(inTile);
      if (holes.length) {
        ga.globalCompositeOperation = 'destination-out';
        ga.beginPath();
        for (const c of holes) { ga.moveTo(px(c[0]) + rad, py(c[1])); ga.arc(px(c[0]), py(c[1]), rad, 0, Math.PI * 2); }
        ga.fill();
        ga.globalCompositeOperation = 'source-over';
      }
      // B = A eroded by w (intersection of A shifted in 8 directions)
      gb.drawImage(A, 0, 0);
      gb.globalCompositeOperation = 'destination-in';
      for (const [dx, dy] of [[w, 0], [-w, 0], [0, w], [0, -w], [w * 0.7, w * 0.7], [-w * 0.7, w * 0.7], [w * 0.7, -w * 0.7], [-w * 0.7, -w * 0.7]]) gb.drawImage(A, dx, dy);
      // A becomes the line: A minus its (still opaque) erosion
      ga.globalCompositeOperation = 'destination-out';
      ga.drawImage(B, 0, 0);
      const [r, gg, bb] = s.rgb;
      gb.globalCompositeOperation = 'source-in';
      gb.fillStyle = `rgba(${r},${gg},${bb},0.16)`;
      gb.fillRect(0, 0, W, W);
      gb.globalCompositeOperation = 'source-over';
      ga.globalCompositeOperation = 'source-in';
      ga.fillStyle = `rgb(${r},${gg},${bb})`;
      ga.fillRect(0, 0, W, W);
      ga.globalCompositeOperation = 'source-over';
      g.drawImage(B, -PAD, -PAD);
      g.shadowColor = 'rgba(0,0,0,0.7)'; g.shadowBlur = 2;
      g.drawImage(A, -PAD, -PAD);
      g.shadowBlur = 0;
      drew = true;
    }
    return drew;
  };
}
