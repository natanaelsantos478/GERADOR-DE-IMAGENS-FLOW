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
import { completeStructure } from '../economy/util';
import { occupationProgress, productionInfo, productionQueue, scarsNear } from './index';
import { keepScars } from './tactical';
import { removeFormation } from './forces';
import { gameLinks } from './pathing';
import { collapseRisk, dominates, seatOf } from '../diplomacy/wars';
import { scarsToWorld } from '../../app/nativeBattle';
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

  describe('produção de tropas', () => {
    const newGame = (c: string) => createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: c, difficulty: 'normal' });
    const born = (g: Game) => { const out: { t: string; f: string | null; day: number }[] = []; g.ctx.bus.on('mil.unitProduced', (e) => out.push({ t: e.template, f: e.formation, day: Math.floor(g.state.time.hours / 24) })); return out; };

    it('linhas em paralelo: a infantaria não espera o tanque; cada pedido vira a própria formação, na linha', () => {
      const g = newGame('POL'), st = g.state.military.forms;
      const info = productionInfo(g.ctx, 'POL');
      expect(info.sites.filter((s) => s.ok).length).toBeGreaterThanOrEqual(2);
      const log = born(g), d0 = Math.floor(g.state.time.hours / 24);
      expect(g.dispatch(milCmd.produce('POL', 'armor', 2)).ok).toBe(true);
      expect(g.dispatch(milCmd.produce('POL', 'infantry', 3)).ok).toBe(true);
      for (let d = 0; d < 60 && productionQueue(g.ctx, 'POL').length; d++) g.advanceHours(24);
      expect(productionQueue(g.ctx, 'POL').length).toBe(0);
      const firstInf = log.find((x) => x.t === 'infantry')!, firstArm = log.find((x) => x.t === 'armor')!;
      expect(firstInf.day - d0).toBeLessThanOrEqual(5); // sequential, it would wait both tanks (~8 days)
      // each order gathered into its own formation: 3 infantry together, 2 tanks together, nothing mixed
      const inf = st[firstInf.f!], arm = st[firstArm.f!];
      expect(inf.u).toEqual([{ t: 'infantry', k: 3, s: 1 }]);
      expect(arm.u).toEqual([{ t: 'armor', k: 2, s: 1 }]);
      // born at a production line (an arsenal city)
      const linePos = info.sites.map((s) => s.pos);
      expect(linePos.some((p) => Math.hypot(p[0] - arm.p[0], p[1] - arm.p[1]) < 0.05)).toBe(true);
    }, 60_000);

    it('fábrica construída vira linha: o tanque sai dela; destruída, a linha para', () => {
      const g = newGame('POL'), st = g.state.military.forms;
      const prov = g.ctx.world.locateProvince(19.94, 50.06)!; // Kraków
      const r = g.dispatch({ type: 'eco.build', country: 'POL', kind: 'militaryFactory', province: prov, lon: 19.9, lat: 50.1 } as never) as { ok: boolean; id?: string };
      expect(r.ok).toBe(true);
      const rec = Object.values(g.state.economy.structures).find((s) => s.kind === 'militaryFactory' && s.country === 'POL')!;
      rec.progress = 1;
      completeStructure(g.ctx, rec);
      const site = productionInfo(g.ctx, 'POL').sites.find((s) => s.kind === 'factory')!;
      expect(site.ok).toBe(true);
      const log = born(g);
      expect(g.dispatch(milCmd.produce('POL', 'armor', 1, undefined, { site: site.key })).ok).toBe(true);
      for (let d = 0; d < 30 && !log.length; d++) g.advanceHours(24);
      const tank = st[log[0].f!];
      expect(Math.hypot(tank.p[0] - 19.9, tank.p[1] - 50.1)).toBeLessThan(0.02);
      // wrecked factory: its line stops; the order goes to another line instead of waiting
      rec.damage = 0.8;
      expect(productionInfo(g.ctx, 'POL').sites.find((s) => s.key === site.key)!.ok).toBe(false);
      expect(g.dispatch(milCmd.produce('POL', 'armor', 1, undefined, { site: site.key })).ok).toBe(true);
      for (let d = 0; d < 30 && log.length < 2; d++) g.advanceHours(24);
      expect(log.length).toBe(2);
      const other = st[log[1].f!];
      expect(Math.hypot(other.p[0] - 19.9, other.p[1] - 50.1)).toBeGreaterThan(0.05);
    }, 60_000);

    it('reforço: a unidade nova marcha até a formação escolhida e se junta a ela', () => {
      const g = newGame('POL'), st = g.state.military.forms;
      const host = g.ctx.api.military.spawn('POL', 'infantry', { lon: 23.5, lat: 51.2 })!; // Lublin area, far from the arsenals
      const before = st[host].u.reduce((a, s) => a + s.k, 0);
      expect(g.dispatch(milCmd.produce('POL', 'mech_infantry', 1, undefined, { to: { kind: 'formation', id: host } })).ok).toBe(true);
      g.advanceHours(24 * 25);
      expect(st[host].u.reduce((a, s) => a + s.k, 0)).toBe(before + 1);
      expect(st[host].u.some((s) => s.t === 'mech_infantry')).toBe(true);
    }, 60_000);

    it('país pequeno produz (piso mínimo) e país sem porto não pode pedir navio', () => {
      const g = newGame('BOL');
      const log = born(g), d0 = Math.floor(g.state.time.hours / 24);
      expect(g.dispatch(milCmd.produce('BOL', 'infantry', 1)).ok).toBe(true);
      for (let d = 0; d < 30 && !log.length; d++) g.advanceHours(24);
      expect(log.length).toBe(1);
      expect(log[0].day - d0).toBeLessThanOrEqual(10);
      const r = g.dispatch(milCmd.produce('BOL', 'frigate', 1));
      expect(r.ok).toBe(false);
      expect(r.reason).toBe('err.mil.noPort');
    }, 60_000);
  });

  it('usina nuclear destruída explode: zona de exclusão por anos, cidade evacuada, tropas dentro adoecem e só elas ficam lentas', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });
    const w = g.ctx.world, st = g.state.military;
    const i = w.plants.findIndex((p) => p.fuel === 'nuclear' && p.name.toLowerCase().includes('angra'));
    expect(i).toBeGreaterThanOrEqual(0);
    const angra = w.cities.findIndex((c) => c.name.startsWith('Angra dos Reis'));
    const inside = g.ctx.api.military.spawn('BRA', 'infantry', { lon: w.plants[i].lon + 0.05, lat: w.plants[i].lat })!;
    g.state.world.plantDamage[i] = 0.9;
    g.advanceHours(24);
    const zone = st.rad.find((z) => Math.hypot(z.p[0] - w.plants[i].lon, z.p[1] - w.plants[i].lat) < 0.01)!;
    expect(zone).toBeTruthy();
    expect(zone.r!).toBeGreaterThanOrEqual(15);
    expect(zone.until - g.state.time.hours).toBeGreaterThan(24 * 365 * 4);
    if (angra >= 0) expect(g.state.world.cityDamage[angra] ?? 0).toBeGreaterThan(0.5);
    const s0 = st.forms[inside].u[0].s;
    g.advanceHours(24 * 5);
    expect(st.forms[inside].u[0].s).toBeLessThan(s0);
    // a column far away is not slowed by a zone on the other side of the country
    const far = g.ctx.api.military.spawn('BRA', 'mech_infantry', { lon: -46.63, lat: -23.55 })!;
    const p = g.ctx.api.military.pathPreview(far, [-47.88, -15.79])!;
    expect(g.dispatch(milCmd.move('BRA', [far], [-47.88, -15.79], false)).ok).toBe(true);
    const p0 = [...st.forms[far].p];
    g.advanceHours(10);
    const km = Math.hypot((st.forms[far].p[0] - p0[0]) * 102, (st.forms[far].p[1] - p0[1]) * 111);
    expect(km).toBeGreaterThan(p.km / p.etaHours * 10 * 0.75);
  }, 60_000);

  it('marcas da batalha: voltam em lon/lat, ficam no mundo e a próxima batalha ali começa com elas', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'POL', difficulty: 'sandbox' });
    const lon0 = 21.0, lat0 = 52.23;
    const sc = scarsToWorld(lon0, lat0, { craters: [[1000, 0, 3, 1.2]], ruins: [[0, -200, 6]], burned: [[0, 500, 17.5]] });
    expect(sc.craters[0][0]).toBeCloseTo(lon0 + 1000 / (111412.84 * Math.cos((lat0 * Math.PI) / 180)), 5);
    expect(sc.burned[0][1]).toBeLessThan(lat0);
    keepScars(g.ctx, sc);
    const near = scarsNear(g.ctx, lon0, lat0, 6);
    expect(near.craters.length).toBe(1);
    expect(near.ruins.length).toBe(1);
    expect(near.burned.length).toBe(1);
    expect(scarsNear(g.ctx, lon0 + 2, lat0, 6).craters.length).toBe(0);
    // they survive a save (plain JSON)
    expect(JSON.parse(JSON.stringify(g.state.military.scars))).toEqual(g.state.military.scars);
  });

  it('rodovia nova construída entra na malha: as rotas das tropas passam a usá-la', () => {
    const g = createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });
    const w = g.ctx.world, r = w.roads;
    // two road nodes ~60 km apart with no direct edge between them
    const a = w.nearestRoadNode(-47.06, -22.9, 30)!; // Campinas
    const b = w.nearestRoadNode(-46.64, -23.55, 30)!; // São Paulo
    const prov = w.locateProvince(-46.8, -23.2)!;
    const res = g.dispatch({ type: 'eco.build', country: 'BRA', kind: 'railway', province: prov, nodes: [a, b] } as never);
    expect(res.ok).toBe(true);
    const rec = Object.values(g.state.economy.structures).find((s) => s.kind === 'railway')!;
    rec.progress = 1;
    const links = gameLinks(g.ctx);
    expect(links.list.length).toBe(1);
    expect(links.adj.get(a)).toEqual([0]);
    // a column from Campinas to São Paulo takes the railway (a virtual edge in its route)
    const f = g.ctx.api.military.spawn('BRA', 'mech_infantry', { lon: r.nodeLon[a], lat: r.nodeLat[a] })!;
    expect(g.dispatch(milCmd.move('BRA', [f], [r.nodeLon[b], r.nodeLat[b]], false)).ok).toBe(true);
    g.advanceHours(1);
    const rt = g.state.military.forms[f].rt;
    expect(rt).toBeTruthy();
    expect(rt!.ed.some((c) => c < 0)).toBe(true);
  }, 60_000);

  describe('guerra: correções do histórico Brasil x Bolívia/Paraguai', () => {
    const fresh = () => createGame(world, { systems: [researchSystem, economySystem, diplomacySystem, militarySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });

    it('ala aérea mista (com helicópteros) atravessa o país em escalas de aeroporto', () => {
      const g = fresh(), st = g.state.military.forms;
      const id = g.ctx.api.military.spawn('BRA', 'attack_heli', { kind: 'airport', index: g.ctx.world.airports.findIndex((a) => a.iata === 'GRU') })!;
      const r = g.dispatch(milCmd.move('BRA', [id], [-47.92, -15.87], false));
      expect(r.ok).toBe(true);
      expect((st[id].od as { via?: unknown[] }).via?.length ?? 0).toBeGreaterThan(0);
      for (let h = 0; h < 72 && st[id].od.k === 'move'; h++) g.advanceHours(1);
      expect(Math.hypot(st[id].p[0] + 47.92, st[id].p[1] + 15.87)).toBeLessThan(0.6);
    }, 60_000);

    it('país anexado não deixa tropas para trás', () => {
      const g = fresh();
      expect(Object.values(g.state.military.forms).some((f) => f.c === 'BOL')).toBe(true);
      g.ctx.api.worldDyn.killCountry('BOL', 'BRA');
      expect(Object.values(g.state.military.forms).some((f) => f.c === 'BOL' && !f.reb)).toBe(false);
    });

    it('tropa dentro de país sem acesso consegue voltar para casa', () => {
      const g = fresh(), st = g.state.military.forms;
      const id = g.ctx.api.military.spawn('BRA', 'infantry', { lon: -54.6, lat: -24.3 })!; // Paraguay, no access
      st[id].pr = g.ctx.world.locateProvince(-54.6, -24.3);
      expect(g.ctx.api.diplomacy.atWar('BRA', 'PRY')).toBe(false);
      expect(g.dispatch(milCmd.move('BRA', [id], [-54.58, -25.52], false)).ok).toBe(true);
      expect(st[id].ps).toBe('PRY');
      for (let h = 0; h < 120 && st[id].od.k === 'move'; h++) g.advanceHours(1);
      expect(g.state.world.controller[g.ctx.world.locateProvince(st[id].p[0], st[id].p[1])!]).toBe('BRA');
    }, 60_000);

    it('capital tomada: o governo foge e a guerra segue; com metade do país, os termos são impostos', () => {
      const g = fresh(), wd = g.ctx.api.worldDyn, w = g.ctx.world;
      expect(g.dispatch({ type: 'dip.declareWar', country: 'BRA', target: 'PRY' } as never).ok).toBe(true);
      const cap = w.capitalCityOf('PRY')!, capProv = w.cities[cap].provinceId!;
      // Asunción falls: its defenders are gone and Brazil holds it
      for (const x of Object.values(g.state.military.forms)) if (x.c === 'PRY' && x.d === 'land') removeFormation(g.ctx, x, true);
      wd.setController(capProv, 'BRA');
      g.advanceHours(24);
      const seat = seatOf(g.ctx, 'PRY')!;
      expect(seat).not.toBe(cap);
      expect(wd.controllerOf(w.cities[seat].provinceId!)).toBe('PRY');
      const war = g.state.diplomacy.wars.find((x) => x.attackers.includes('BRA') && x.defenders.includes('PRY'))!;
      expect(war).toBeTruthy();
      expect(dominates(g.ctx, war, 'attackers')).toBe(false);
      // half of the country held: Brazil dictates, even the purge of the leaders, with no acceptance
      const provs = wd.provincesOwnedBy('PRY');
      for (const p of provs.slice(0, Math.ceil(provs.length / 2))) wd.setController(p, 'BRA');
      expect(dominates(g.ctx, war, 'attackers')).toBe(true);
      const r = g.dispatch({ type: 'dip.proposePeace', country: 'BRA', war: war.id, terms: { land: 'keep', troops: 'withdraw', gov: 'purge', prisoners: 'return', extra: [] } } as never) as { ok: boolean; imposed?: boolean };
      expect(r.ok).toBe(true);
      expect(r.imposed).toBe(true);
    }, 60_000);

    it('governo frágil sob pressão pode cair (até sem perder a capital); um sólido aguenta', () => {
      const g = fresh();
      expect(g.dispatch({ type: 'dip.declareWar', country: 'BRA', target: 'PRY' } as never).ok).toBe(true);
      const war = g.state.diplomacy.wars.find((x) => x.attackers.includes('BRA') && x.defenders.includes('PRY'))!;
      const e = g.state.economy.c.PRY as unknown as { stability: number; approval: number; warWeary: number };
      e.stability = 85; e.approval = 70; e.warWeary = 5;
      const solid = collapseRisk(g.ctx, war, 'PRY');
      e.stability = 12; e.approval = 8; e.warWeary = 70;
      war.occD = 0.1; war.tallyA = 30; war.tallyD = 5;
      const rotten = collapseRisk(g.ctx, war, 'PRY');
      expect(solid).toBeLessThan(0.001);
      expect(rotten).toBeGreaterThan(0.02);
      // given time, the rotten regime breaks and the country gives up
      e.stability = 5; e.approval = 3; e.warWeary = 95; war.occD = 0.4;
      let fell = false;
      for (let d = 0; d < 60 && !fell; d++) { g.advanceHours(24); fell = !g.state.diplomacy.wars.includes(war) || war.capitulated.includes('PRY'); e.stability = 5; e.approval = 3; }
      expect(fell).toBe(true);
    }, 60_000);

    it('ocupação conta em qualquer ponto da província e mostra o progresso', () => {
      const g = fresh();
      expect(g.dispatch({ type: 'dip.declareWar', country: 'BRA', target: 'PRY' } as never).ok).toBe(true);
      // the Chaco, far from any big city: a province taken in a few days by an army standing anywhere in it
      const pr = g.ctx.world.locateProvince(-60.5, -21.5)!;
      const f = g.ctx.api.military.spawn('BRA', 'mech_infantry', { lon: -60.5, lat: -21.5 })!;
      g.state.military.forms[f].pr = pr;
      // the enemy's own forces in this province are gone (routed): nothing left to dispute it
      for (const x of Object.values(g.state.military.forms)) if (x.c === 'PRY' && x.pr === pr) removeFormation(g.ctx, x, true);
      g.advanceHours(30);
      const prog = occupationProgress(g.ctx, pr);
      expect(prog?.by).toBe('BRA');
      g.advanceHours(24 * 15);
      expect(g.state.world.controller[pr]).toBe('BRA');
    }, 60_000);
  });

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
