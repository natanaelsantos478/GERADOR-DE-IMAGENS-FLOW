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
    expect(sizes[1]).toBeGreaterThan(sizes[0]);
    // with no enemy left in it, the province itself falls within a few days (the partial hold gives way to it)
    expect(g.ctx.state.world.controller[world.locateProvince(-56.2, -25.4)!]).toBe('BRA');
    sizes[3] = Math.min(...sizes);
    // moving on, the hold follows the troops
    g.dispatch(milCmd.move('BRA', [id], [-56.9, -25.6]));
    g.advanceHours(48);
    const after = Object.values(g.state.military.zone ?? {}).filter((c) => c === 'BRA').length;
    console.log('após avançar', after);
    expect(after).toBeGreaterThanOrEqual(sizes[3]);
    expect(JSON.parse(JSON.stringify(g.state.military.zone))).toEqual(g.state.military.zone);
  }, 600_000);

  it('uma tropa inimiga exausta (organização 0) ainda pode ser atacada', async () => {
    const world = await loadWorldStatic(nodeFetchJson());
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'BRA', target: 'PRY', force: true }).ok).toBe(true);
    const m = g.ctx.api.military;
    const enemy = m.spawn('PRY', 'infantry', { lon: -47.92, lat: -15.78 })!;
    g.state.military.forms[enemy].o = 0;
    const mine = m.spawn('BRA', 'infantry', { lon: -47.6, lat: -16.0 })!;
    const started: string[] = [], ended: string[] = [];
    g.bus.on('mil.battleStarted', (e) => { if (e.attackerCountries.includes('BRA')) started.push(e.battle); });
    g.bus.on('mil.battleEnded', (e) => { if (started.includes(e.battle)) ended.push(e.winner); });
    g.dispatch(milCmd.move('BRA', [mine], [-47.92, -15.78], true));
    for (let h = 0; h < 24 * 6 && !ended.length; h += 6) g.advanceHours(6);
    console.log('batalhas', started, 'resultado', ended, 'inimigo', g.state.military.forms[enemy] ? 'vivo' : 'destruído');
    expect(started.length).toBeGreaterThan(0);
    expect(ended.length).toBeGreaterThan(0);
  }, 600_000);
});
