/** City-3D tuning per graphics profile (distances in metres, counts per tile). */
import type { QualityId } from '../globe/quality';

export interface CityConfig {
  /** Camera height above ground below which the layer loads. */
  enableH: number;
  /** Same, while a tactical battle is on screen (the field is framed from ~8 km). */
  enableHTac: number;
  /** Tile-centre distance under which small buildings are drawn (above it only big/tall ones). */
  lodMinor: number;
  /** Tile-centre distance under which trees are drawn; the second half of the instances needs `treeDist * 0.55`. */
  treeDist: number;
  /** Camera distance (m, to the nearest edge of a tree cell) under which the full-detail tree models are drawn. */
  treeNear: number;
  /** Same for the mid-detail models; beyond it the far models (tools/models/tree-lod.mjs). */
  treeMid: number;
  maxTiles: number;
  maxTreesPerTile: number;
  roadPx: number;
  concurrency: number;
}
export const CITY_CONFIG: Record<QualityId, CityConfig> = {
  // TREES ARE LIGHT: treeNear = treeMid = 0 means no 3D tree model is ever drawn, only the coloured pictures (impostors,
  // real size, tinted by the satellite green) inside treeDist. The full / mid models (150-400 m) were heavy and looked
  // oversized up close. Raise treeNear / treeMid again only to bring the 3D models back.
  // only what is near is drawn: small buildings within lodMinor, trees within treeDist (full models only inside treeNear,
  // mid-detail inside treeMid, 4-triangle impostors beyond). More trees per tile than before: the far ones are cheap and the
  // satellite-green placement needs them to fill a forest. Beyond treeDist the satellite photo itself shows the canopy; trees load only near the camera (less download: the photo mask of far tiles is never fetched).
  mobile: { enableH: 3500, enableHTac: 9000, lodMinor: 1500, treeDist: 500, treeNear: 0, treeMid: 0, maxTiles: 4, maxTreesPerTile: 2500, roadPx: 768, concurrency: 1 },
  low: { enableH: 5000, enableHTac: 11000, lodMinor: 1900, treeDist: 700, treeNear: 0, treeMid: 0, maxTiles: 5, maxTreesPerTile: 4000, roadPx: 1024, concurrency: 2 },
  mid: { enableH: 6500, enableHTac: 13000, lodMinor: 2500, treeDist: 900, treeNear: 0, treeMid: 0, maxTiles: 7, maxTreesPerTile: 6000, roadPx: 1536, concurrency: 2 },
  high: { enableH: 7000, enableHTac: 14000, lodMinor: 2900, treeDist: 1100, treeNear: 0, treeMid: 0, maxTiles: 9, maxTreesPerTile: 8000, roadPx: 2048, concurrency: 3 },
};
/** Big/tall buildings that stay visible from afar. */
export const MAJOR_AREA = 650;
export const MAJOR_HEIGHT = 24;
export const ATTRIBUTION = '© OpenStreetMap contributors, Overture Maps Foundation';
