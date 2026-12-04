import { existsSync } from 'node:fs';
import path from 'node:path';
import { describe, expect, it } from 'vitest';
import { createGame } from '../../core/game';
import { DATA_FILES, loadWorldStatic } from '../../data/loadWorld';
import { DEFAULT_DATA_DIR, nodeFetchJson } from '../../data/fetchNode';
import { researchSystem } from '../research/system';
import { economySystem } from '../economy/system';
import { diplomacySystem } from '../diplomacy/system';
import { militarySystem } from './system';
import { milCmd } from './index';

const missing = DATA_FILES.filter((f) => !existsSync(path.join(DEFAULT_DATA_DIR, f)));

describe.skipIf(missing.length > 0)('território tomado por área', () => {
  it('uma tropa em território inimigo toma terreno aos poucos e o leva junto ao avançar', async () => {
    const world = await loadWorldStatic(nodeFetchJson());
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'BRA', target: 'PRY', force: true }).ok).toBe(true);
    const m = g.ctx.api.military;
    // a tank brigade just inside Paraguay (east of Asunción, open ground), no enemy close
    const id = m.spawn('BRA', 'armor', { lon: -56.2, lat: -25.4 })!;
    expect(g.ctx.state.world.controller[world.locateProvince(-56.2, -25.4)!]).toBe('PRY');
    const sizes: number[] = [];
    for (let d = 0; d < 4; d++) {
      g.advanceHours(24);
      sizes.push(Object.values(g.state.military.zone ?? {}).filter((c) => c === 'BRA').length);
    }
    console.log('células tomadas por dia', sizes, 'formação', m.formation(id)?.pos);
    expect(sizes[0]).toBeGreaterThan(0);
    expect(sizes[3]).toBeGreaterThan(sizes[0]);
    // moving on, the hold follows the troops
    g.dispatch(milCmd.move('BRA', [id], [-56.9, -25.6]));
    g.advanceHours(48);
    const after = Object.values(g.state.military.zone ?? {}).filter((c) => c === 'BRA').length;
    console.log('após avançar', after);
    expect(after).toBeGreaterThanOrEqual(sizes[3]);
    expect(JSON.parse(JSON.stringify(g.state.military.zone))).toEqual(g.state.military.zone);
  }, 600_000);
});
