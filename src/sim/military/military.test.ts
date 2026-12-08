import { existsSync } from 'node:fs';
import path from 'node:path';
import { beforeAll, describe, expect, it } from 'vitest';
import { createGame, type Game } from '../../core/game';
import { DATA_FILES, loadWorldStatic } from '../../data/loadWorld';
import { DEFAULT_DATA_DIR, nodeFetchJson } from '../../data/fetchNode';
import type { WorldStatic } from '../../core/world-types';
import { researchSystem } from '../research/system';
import { economySystem } from '../economy/system';
import { diplomacySystem } from '../diplomacy/system';
import { militarySystem } from './system';
import { spawnRebels } from './logistics';
import { milCmd } from './index';

const missing = DATA_FILES.filter((f) => !existsSync(path.join(DEFAULT_DATA_DIR, f)));

describe.skipIf(missing.length > 0)('military (dados reais + sistemas reais)', () => {
  let world: WorldStatic;
  let game: Game;
  beforeAll(async () => {
    world = await loadWorldStatic(nodeFetchJson());
    game = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA', paused: false });
  }, 120_000);

  it('cria forças iniciais compactas e JSON puro', () => {
    const st = game.state.military;
    const n = Object.keys(st.forms).length;
    const kb = JSON.stringify(st).length / 1024;
    console.log(`formações=${n} estado=${Math.round(kb)} KB`);
    expect(n).toBeGreaterThan(300);
    expect(n).toBeLessThan(2600);
    expect(JSON.parse(JSON.stringify(st))).toEqual(st);
    expect(game.ctx.api.military.formations({ country: 'BRA', domain: 'land' }).length).toBeGreaterThan(5);
  });

  it('São Paulo -> Brasília por estrada em tempo plausível', () => {
    const m = game.ctx.api.military;
    const id = m.spawn('BRA', 'mech_infantry', { lon: -46.63, lat: -23.55 })!;
    const p = m.pathPreview(id, [-47.88, -15.79])!;
    expect(p).not.toBeNull();
    expect(p.mode).toBe('road');
    expect(p.km).toBeGreaterThan(850);
    expect(p.km).toBeLessThan(1500);
    // a mechanized column marches part of the day (MARCH_DUTY): ~1,000 km takes days, not one day
    expect(p.etaHours).toBeGreaterThan(72);
    expect(p.etaHours).toBeLessThan(240);
  });

  it('ponte aérea: tanque só em avião e desembarca em aeroporto; infantaria salta de paraquedas', () => {
    const m = game.ctx.api.military;
    let ai = -1, bd = 1e9;
    world.airports.forEach((a) => { const d = Math.hypot(a.lon + 47.92, a.lat + 15.87); if (d < bd) (bd = d), (ai = a.index); });
    const field = world.airports[ai];
    const st = game.state.military.forms;
    // spawn reinforces an idle group at the same spot, so each one is set apart right after it is created
    const apart = (id: string, i: number) => { st[id].p = [field.lon + 0.06 * i, field.lat]; return id; };
    const plane = apart(m.spawn('BRA', 'air_transport', { kind: 'airport', index: ai })!, 1);
    st[plane].u = [{ t: 'air_transport', k: 1, s: 1 }];
    const heli = apart(m.spawn('BRA', 'transport_heli', { kind: 'airport', index: ai })!, 2);
    st[heli].u = [{ t: 'transport_heli', k: 1, s: 1 }];
    const tank = apart(m.spawn('BRA', 'armor', { lon: field.lon, lat: field.lat })!, -1);
    st[tank].u = [{ t: 'armor', k: 1, s: 1 }];
    const inf = apart(m.spawn('BRA', 'infantry', { lon: field.lon, lat: field.lat })!, -2);
    st[inf].u = [{ t: 'infantry', k: 1, s: 1 }];
    expect(game.dispatch(milCmd.embark('BRA', tank, heli))).toMatchObject({ ok: false, reason: 'err.mil.tooHeavy' });
    // a tank battalion takes the room of 4 light ones: one small plane group cannot lift it, a bigger one can
    expect(game.dispatch(milCmd.embark('BRA', tank, plane)).ok).toBe(false);
    st[plane].u[0].k = 20;
    expect(game.dispatch(milCmd.embark('BRA', tank, plane)).ok).toBe(true);
    expect(game.dispatch(milCmd.embark('BRA', inf, plane)).ok).toBe(true);
    // a drop zone on land in the cerrado, away from any airport
    const clear = (q: number[]) => !world.airports.some((a) => Math.hypot(a.lon - q[0], a.lat - q[1]) < 0.3);
    const to = ([[-46.2, -13.9], [-46.8, -14.6], [-45.6, -13.2], [-47.4, -13.6], [-46.0, -15.2]] as [number, number][]).find(clear)!;
    expect(to).toBeDefined();
    // with a tank aboard the planes can only go to an airfield, and the tank only leaves a plane on the ground
    expect(game.dispatch(milCmd.move('BRA', [plane], to, false)).ok).toBe(true);
    expect(world.airports.some((a) => st[plane].od.k === 'move' && Math.hypot(a.lon - st[plane].od.to[0], a.lat - st[plane].od.to[1]) < 1e-3)).toBe(true);
    expect(game.dispatch(milCmd.disembark('BRA', tank))).toMatchObject({ ok: false, reason: 'err.mil.heavyNeedsAirfield' });
    st[plane].od = { k: 'idle' };
    st[plane].pend = false;
    expect(game.dispatch(milCmd.disembark('BRA', tank)).ok).toBe(true);
    expect(st[tank].pd).toBeUndefined();
    // with only light troops they fly straight to the jump zone
    expect(game.dispatch(milCmd.move('BRA', [plane], to, false)).ok).toBe(true);
    for (let h = 0; h < 24 && Math.hypot(st[plane].p[0] - to[0], st[plane].p[1] - to[1]) >= 0.05; h++) game.advanceHours(1);
    expect(Math.hypot(st[plane].p[0] - to[0], st[plane].p[1] - to[1])).toBeLessThan(0.05);
    expect(game.dispatch(milCmd.disembark('BRA', inf)).ok).toBe(true);
    expect(st[inf].cr).toBeUndefined();
    expect(st[inf].pd).toBe(game.state.time.hours);
    expect(Math.hypot(st[inf].p[0] - to[0], st[inf].p[1] - to[1])).toBeLessThan(0.05);
    // empty, the planes fly back to an airfield
    expect(st[plane].od.k).toBe('move');
  });

  it('atacar uma tropa inimiga: persegue a posição atual, não o último lugar visto', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'POL', target: 'BLR', force: true }).ok).toBe(true);
    const m = g.ctx.api.military, st = g.state.military.forms;
    const hunter = m.spawn('POL', 'mech_infantry', { lon: 21.0, lat: 52.23 })!;
    const prey = m.spawn('BLR', 'infantry', { lon: 23.7, lat: 52.1 })!;
    expect(g.dispatch(milCmd.move('POL', [hunter], st[prey].p, true, prey)).ok).toBe(true);
    const first = st[hunter].od.k === 'move' ? st[hunter].od.to : null;
    // the enemy walks away to the north-east
    expect(g.dispatch(milCmd.move('BLR', [prey], [24.6, 53.1], false)).ok).toBe(true);
    g.advanceHours(12);
    const od = st[hunter].od;
    expect(od.k).toBe('move');
    if (od.k !== 'move') return;
    expect(od.chase).toBe(prey);
    // it heads for an interception point: ahead of the prey on its way, no farther from it than the hunter is
    const gap = Math.hypot(st[hunter].p[0] - st[prey].p[0], st[hunter].p[1] - st[prey].p[1]);
    expect(Math.hypot(od.to[0] - st[prey].p[0], od.to[1] - st[prey].p[1])).toBeLessThan(gap + 0.05);
    expect(Math.hypot(od.to[0] - 24.6, od.to[1] - 53.1)).toBeLessThan(Math.hypot(st[prey].p[0] - 24.6, st[prey].p[1] - 53.1) + 0.05);
    expect(Math.hypot(od.to[0] - first![0], od.to[1] - first![1])).toBeGreaterThan(0.03);
    expect(m.formation(hunter)!.target).toBe(prey);
  });

  it.each([[26.0, 52.6], [24.6, 51.4], [25.6, 53.4]])('perseguir uma tropa que foge (para %f, %f): ao alcançá-la, entra em batalha', (lon, lat) => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'POL', target: 'BLR', force: true }).ok).toBe(true);
    const m = g.ctx.api.military, st = g.state.military.forms;
    const hunter = m.spawn('POL', 'mech_infantry', { lon: 23.2, lat: 52.1 })!;
    const prey = m.spawn('BLR', 'infantry', { lon: 23.7, lat: 52.1 })!;
    // the enemy runs away (retreat order) and is chased
    expect(g.dispatch(milCmd.move('BLR', [prey], [lon, lat], false)).ok).toBe(true);
    const od = st[prey].od;
    if (od.k === 'move') od.retreat = true;
    expect(g.dispatch(milCmd.move('POL', [hunter], st[prey].p, true, prey)).ok).toBe(true);
    let fought = false;
    for (let h = 0; h < 96 && !fought; h++) {
      g.advanceHours(1);
      fought = Object.values(g.state.military.battles).some((b) => b.a.includes(hunter) && b.d.includes(prey));
    }
    expect(fought).toBe(true);
  });

  it('fim de guerra: as tropas que ficaram no território do outro voltam para casa', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'POL', target: 'BLR', force: true }).ok).toBe(true);
    const m = g.ctx.api.military, st = g.state.military.forms, ctl = g.state.world.controller;
    const mine = m.spawn('POL', 'infantry', { lon: 25.0, lat: 53.0 })!; // deep in Belarus
    const theirs = m.spawn('BLR', 'infantry', { lon: 21.5, lat: 52.6 })!; // in Poland
    const w = (g.state as unknown as { diplomacy: { wars: { id: string; attackers: string[]; defenders: string[] }[] } }).diplomacy.wars.find((x) => x.attackers.includes('POL') && x.defenders.includes('BLR'))!;
    expect(g.dispatch({ type: 'dip.peaceTerms', country: 'POL', conference: -5, terms: {} } as never).ok).toBe(false);
    (g.state as unknown as { diplomacy: { conferences: unknown[] } }).diplomacy.conferences.push({ id: 900, war: w.id, loser: 'BLR', winners: ['POL'], receiver: 'POL', warEnds: true, occupied: 0, until: g.state.time.hours + 999 });
    expect(g.dispatch({ type: 'dip.peaceTerms', country: 'POL', conference: 900, terms: { land: 'return', troops: 'withdraw', gov: 'keep', prisoners: 'return', extra: [] } } as never).ok).toBe(true);
    expect(g.ctx.api.diplomacy.atWar('POL', 'BLR')).toBe(false);
    // both are sent home through the other's land (safe-conduct), and get there
    expect(st[mine].ps).toBe('BLR');
    expect(st[theirs].ps).toBe('POL');
    g.advanceHours(24 * 20);
    expect(ctl[st[mine].pr!]).toBe('POL');
    expect(ctl[st[theirs].pr!]).toBe('BLR');
  }, 60_000);

  it('tratado imposto: ocupação, julgamento dos líderes, execução em massa, reparações e desarmamento', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'POL', target: 'BLR', force: true }).ok).toBe(true);
    const m = g.ctx.api.military, st = g.state.military.forms, dip = g.ctx.api.diplomacy;
    const occupier = m.spawn('POL', 'infantry', { lon: 25.0, lat: 53.0 })!;
    const blrArmy = () => Object.values(st).filter((f) => f.c === 'BLR' && f.d === 'land').reduce((a, f) => a + f.u.reduce((b, s) => b + s.k * s.s, 0), 0);
    const before = { army: blrArmy(), rep: dip.reputation('POL'), cash: g.ctx.api.economy.treasury('BLR'), alive: m.officers('BLR').filter((o) => o.status !== 'dead').length };
    const w = (g.state as unknown as { diplomacy: { wars: { id: string; attackers: string[]; defenders: string[] }[] } }).diplomacy.wars.find((x) => x.attackers.includes('POL') && x.defenders.includes('BLR'))!;
    const D = g.state as unknown as { diplomacy: { conferences: unknown[]; vote: { target: string } | null } };
    D.diplomacy.conferences.push({ id: 901, war: w.id, loser: 'BLR', winners: ['POL'], receiver: 'POL', warEnds: true, occupied: 0, until: g.state.time.hours + 999 });
    const r = g.dispatch({ type: 'dip.peaceTerms', country: 'POL', conference: 901, terms: { land: 'return', troops: 'stay', gov: 'purge', prisoners: 'mass', extra: ['heavyReparations', 'disarm'] } } as never);
    expect(r.ok).toBe(true);
    expect(dip.atWar('POL', 'BLR')).toBe(false);
    // the occupation keeps Polish troops in Belarus: not sent home
    expect(st[occupier].ps).toBeUndefined();
    expect(dip.access('POL', 'BLR')).toBe(true);
    expect(blrArmy()).toBeLessThan(before.army * 0.5);
    expect(m.officers('BLR').filter((o) => o.status !== 'dead').length).toBeLessThan(before.alive);
    expect(dip.reputation('POL')).toBeLessThan(before.rep - 30);
    if (before.cash && before.cash > 0) expect(g.ctx.api.economy.treasury('BLR')!).toBeLessThan(before.cash * 0.6);
    expect(D.diplomacy.vote?.target).toBe('POL');
  }, 60_000);

  it('em paz: tropa estrangeira parada no seu território volta sozinha; a sua volta com o botão', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    const m = g.ctx.api.military, st = g.state.military.forms, ctl = g.state.world.controller;
    const stray = m.spawn('BLR', 'infantry', { lon: 21.5, lat: 52.6 })!; // left in Poland after a truce
    const mine = m.spawn('POL', 'infantry', { lon: 25.0, lat: 53.0 })!; // left in Belarus
    g.advanceHours(24 * 2);
    expect(st[stray].ps).toBe('POL');
    expect(st[mine].ps).toBeUndefined(); // the player's troops wait for the player's order
    expect(g.dispatch({ type: 'dip.withdrawTroops', country: 'POL', target: 'BLR' } as never).ok).toBe(true);
    g.advanceHours(24 * 20);
    expect(ctl[st[stray].pr!]).toBe('BLR');
    expect(ctl[st[mine].pr!]).toBe('POL');
  }, 60_000);

  it('Lisboa -> Nova York: impossível por terra, possível por mar', () => {
    const m = game.ctx.api.military;
    const land = m.spawn('PRT', 'armor', { lon: -9.14, lat: 38.72 })!;
    expect(m.pathPreview(land, [-74, 40.7])).toBeNull();
    let best = -1, bd = 1e9;
    world.ports.forEach((p) => { const d = Math.hypot(p.lon + 9.14, p.lat - 38.72); if (d < bd) (bd = d), (best = p.index); });
    const ship = m.spawn('PRT', 'destroyer', { kind: 'port', index: best })!;
    const p = m.pathPreview(ship, [-74.0, 40.5])!;
    expect(p.mode).toBe('sea');
    expect(p.km).toBeGreaterThan(5000);
    expect(p.km).toBeLessThan(8500);
  });

  it('rebeldes contra tropas do governo geram batalha, baixas e fim', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA' });
    const m = g.ctx.api.military;
    const gov = g.ctx.world.cities[g.ctx.world.capitalCityOf('BRA')!];
    const id = m.spawn('BRA', 'infantry', { lon: gov.lon, lat: gov.lat })!;
    const events: string[] = [];
    g.bus.onPrefix('mil', (e) => events.push(e.type));
    spawnRebels(g.ctx, 'BRA', gov.provinceId!, gov.lon + 0.02, gov.lat, 0.3);
    g.advanceHours(24 * 8);
    expect(events).toContain('mil.battleStarted');
    expect(events).toContain('mil.battleEnded');
    void id;
  });

  it('comandos: mover formação, fila de produção e resultado tático', () => {
    const m = game.ctx.api.military;
    const id = m.spawn('BRA', 'infantry', { lon: -46.63, lat: -23.55 })!;
    expect(game.dispatch(milCmd.move('BRA', [id], [-46.3, -23.4]))).toMatchObject({ ok: true });
    game.advanceHours(48);
    expect(m.formation(id)!.pos[0]).toBeGreaterThan(-46.5);
    expect(game.dispatch(milCmd.produce('BRA', 'infantry', 2)).ok).toBe(true);
    expect(game.dispatch(milCmd.applyTacticalResult('BRA', { battle: 'nope', winner: 'draw', squads: [] })).ok).toBe(false);
  });

  it('guerra POL x BLR: batalhas, ocupação e interface tática', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    expect(g.dispatch({ type: 'dip.declareWar', country: 'POL', target: 'BLR', force: true }).ok).toBe(true);
    const m = g.ctx.api.military;
    const ev: string[] = [];
    g.bus.onPrefix('mil', (e) => ev.push(e.type));
    const targets = m.formations({ country: 'BLR', domain: 'land' });
    const mine = m.formations({ country: 'POL', domain: 'land' });
    targets.forEach((t, i) => g.dispatch(milCmd.move('POL', [mine[i % mine.length].id], t.pos, true)));
    let tacChecked = false;
    for (let d = 0; d < 60; d++) {
      g.advanceHours(24);
      const b = m.battles()[0];
      if (b && !tacChecked) {
        const bf = m.battleForces(b.id)!;
        expect(bf.attackers.units.length + bf.defenders.units.length).toBeGreaterThan(0);
        expect(g.dispatch(milCmd.setTactical('POL', b.id, true)).ok).toBe(true);
        expect(m.battle(b.id)!.tactical).toBe(true);
        expect(g.dispatch(milCmd.setTactical('POL', b.id, false)).ok).toBe(true);
        tacChecked = true;
      }
    }
    expect(ev).toContain('mil.battleStarted');
    expect(ev).toContain('mil.battleEnded');
    expect(ev).toContain('mil.provinceOccupied');
    expect(tacChecked).toBe(true);
  }, 120_000);

  it('soak: 60 dias do mundo com sistemas reais, tempo por dia e estado', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA' });
    const t0 = performance.now();
    g.advanceHours(24 * 60);
    const mil = g.state.military;
    // Tempo isolado do militar.
    const per = (performance.now() - t0) / 60;
    const kb = JSON.stringify(mil).length / 1024;
    console.log(`mundo completo ${per.toFixed(1)} ms/dia; militar: batalhas=${Object.keys(mil.battles).length} estado=${Math.round(kb)} KB`);
    expect(JSON.stringify(g.state)).not.toMatch(/NaN|Infinity/);
  }, 240_000);
});
