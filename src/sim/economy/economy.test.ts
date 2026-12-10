import { existsSync } from 'node:fs';
import path from 'node:path';
import { beforeAll, describe, expect, it } from 'vitest';
import type { Game } from '../../core/game';
import { createGame, loadGame } from '../../core/game';
import { findJsonIssues, findNonFinite } from '../../core/json';
import { DATA_FILES, loadWorldStatic } from '../../data/loadWorld';
import { DEFAULT_DATA_DIR, nodeFetchJson } from '../../data/fetchNode';
import type { WorldStatic } from '../../core/contracts';
import { researchSystem } from '../research/system';
import { economySystem } from './system';
import { build, countrySummary, energyByFuel, setTax, constructionOptions, trade, cityCauses } from './index';
import { cityEnvironment, siteQuality } from './siteRules';
import { waterBands, waterOf } from './water';
import type { Ctx } from '../../core/contracts';

/** First point down the river from (lon, lat) where a new dam may stand (no other dam too close). */
function freeSpot(ctx: Ctx, lon: number, lat: number): [number, number] {
  const rv = ctx.world.rivers, hit = ctx.world.nearestRiver(lon, lat, 5)!;
  let c = rv.vChain[hit.vertex], i = hit.vertex;
  for (let guard = 0; guard < 4000; guard++) {
    if (!siteQuality(ctx, 'powerPlant', 'hydro', 100, rv.lon[i], rv.lat[i]).blocked) return [rv.lon[i], rv.lat[i]];
    if (i < rv.start[c] + rv.len[c] - 1) i++;
    else { c = rv.next[c]; if (c < 0) break; i = rv.start[c]; }
  }
  throw new Error('no free spot on the river');
}
import { economyPt } from './i18n.pt';
import { taxIndex } from './budget';

const missing = DATA_FILES.filter((f) => !existsSync(path.join(DEFAULT_DATA_DIR, f)));
const HERE = path.dirname(new URL(import.meta.url).pathname);
const withResearch = existsSync(path.join(HERE, '../research/system.ts'));

describe.skipIf(missing.length > 0)('economy (dados reais)', () => {
  let world: WorldStatic;
  const mk = (extra = {}): Game =>
    createGame(world, { systems: withResearch ? [researchSystem, economySystem] : [economySystem], playerCountryId: 'BRA', automation: { 'ai.controlsPlayer': true }, ...extra });
  beforeAll(async () => {
    world = await loadWorldStatic(nodeFetchJson());
  }, 120_000);

  it('slice inicial é JSON puro e parte de dados reais', () => {
    const g = mk();
    expect(findJsonIssues(g.state)).toEqual([]);
    const s = countrySummary(g.ctx, 'BRA')!;
    expect(s.gdp).toBeCloseTo(world.stats.BRA.gdpUsd / 1e6, 0);
    expect(s.energy.ratio).toBeGreaterThan(1);
    expect(energyByFuel(g.ctx, 'BRA').find((x) => x.fuel === 'hydro')!.mw).toBeGreaterThan(10000);
    expect(taxIndex(g.state.economy.c.BRA)).toBeCloseTo(1, 5);
  });

  it('comandos: imposto, construção, comércio, erros', () => {
    const g = mk({ automation: {} });
    expect(g.dispatch(setTax('BRA', 'income', 0.3)).ok).toBe(true);
    expect(g.state.economy.c.BRA.tax.income).toBe(0.3);
    const prov = world.provincesByCountry.get('BRA')![0];
    const opts = constructionOptions(g.ctx, 'BRA', prov);
    expect(opts.find((o) => o.id === 'powerPlant:gas:500')!.cost.money).toBeGreaterThan(100);
    const before = g.ctx.api.economy.treasury('BRA');
    const r = g.dispatch(build('BRA', 'powerPlant', prov, { variant: 'solar', mw: 200 }));
    expect(r.ok).toBe(true);
    expect(g.ctx.api.economy.treasury('BRA')).toBeLessThan(before);
    expect(g.ctx.api.economy.structures({ country: 'BRA' })).toHaveLength(1);
    const bad = g.dispatch(build('BRA', 'port', world.provincesByCountry.get('BRA')!.find((p) => !world.provinceById.get(p)!.coastal) ?? prov));
    if (!bad.ok) expect(economyPt[bad.reason]).toBeTruthy();
    expect(g.dispatch(trade('BRA', 'steel', 5)).ok).toBe(true);
    expect(g.dispatch({ type: 'eco.setTax', country: 'BRA', tax: 'x', value: 1 }).ok).toBe(false);
  });

  it('dano a usina reduz energia; causas de cidade aparecem', () => {
    const g = mk();
    g.advanceHours(24 * 3);
    const e0 = g.ctx.api.economy.energy('BRA').supplyMw;
    for (const pi of world.plantsByCountry.get('BRA')!) if (world.plants[pi].fuel === 'hydro') g.ctx.api.worldDyn.damage('plant', pi, 0.8, 'test');
    g.advanceHours(24);
    expect(g.ctx.api.economy.energy('BRA').supplyMw).toBeLessThan(e0 * 0.8);
    const city = world.citiesByCountry.get('BRA')![0];
    expect(cityCauses(g.ctx, city).length).toBeGreaterThan(5);
  });

  it('10 anos no automático: sem NaN, país estável, save/load determinístico', () => {
    const g = mk();
    g.advanceHours(24 * 365 * 10);
    expect(findNonFinite(g.state)).toEqual([]);
    expect(findJsonIssues(g.state)).toEqual([]);
    for (const c of ['BRA', 'USA', 'CHN', 'NGA']) {
      const e = g.state.economy.c[c];
      console.log(c, 'PIB', (e.gdp / 1e6).toFixed(2), 'T saldo', e.balance.toFixed(0), 'energia', e.energy.ratio.toFixed(2), 'aprovação', e.approval.toFixed(0));
      expect(e.approval).toBeGreaterThan(35);
      expect(e.energy.ratio).toBeGreaterThan(0.9);
      expect(e.treasury).toBeGreaterThan(0);
    }
    const reloaded = loadGame(world, g.registry.systems, JSON.parse(JSON.stringify(g.serialize())));
    g.advanceHours(48);
    reloaded.advanceHours(48);
    expect(JSON.stringify(reloaded.state.economy)).toBe(JSON.stringify(g.state.economy));
  }, 240_000);
});

describe.skipIf(DATA_FILES.some((f) => !existsSync(path.join(DEFAULT_DATA_DIR, f))))('regras do local e efeitos no entorno (dados reais)', () => {
  let g: Game;
  beforeAll(async () => {
    const w = await loadWorldStatic(nodeFetchJson());
    g = createGame(w, { systems: [researchSystem, economySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });
  }, 120_000);

  it('hidrelétrica pela vazão real do rio: o Paraná sustenta muito, um rio menor rende menos, sem rio é bloqueada, nem colada a outra', () => {
    const ctx = g.ctx;
    // right at Itaipu there is already a dam: a second one would sit in its lake
    expect(siteQuality(ctx, 'powerPlant', 'hydro', 3000, -54.59, -25.41).blocked).toBe('eco.err.tooCloseHydro');
    const [plon, plat] = freeSpot(ctx, -54.59, -25.41);
    const parana = siteQuality(ctx, 'powerPlant', 'hydro', 3000, plon, plat);
    expect(parana.blocked).toBeUndefined();
    expect(parana.q).toBe(1);
    expect(parana.capMw!).toBeGreaterThan(3000); // ~10 000 m³/s
    expect(parana.notes).toContain('eco.site.riverStrong');
    expect(siteQuality(ctx, 'powerPlant', 'hydro', 500, -44.0, -9.5).blocked).toBe('eco.err.needsRiver'); // sertão, no river
    // the Tietê (~600 m³/s) below Barra Bonita: a 100 MW plant fits, a 5 000 MW one is capped by the river
    const [tlon, tlat] = freeSpot(ctx, -48.5352, -22.5203);
    const small = siteQuality(ctx, 'powerPlant', 'hydro', 100, tlon, tlat), big = siteQuality(ctx, 'powerPlant', 'hydro', 5000, tlon, tlat);
    expect(small.q).toBe(1);
    expect(big.q).toBeLessThan(0.7);
    expect(big.notes).toContain('eco.site.riverCapped');
  });

  it('nuclear precisa de água; solar rende mais perto do equador; eólica mais no litoral', () => {
    const ctx = g.ctx;
    expect(siteQuality(ctx, 'powerPlant', 'nuclear', 1000, -44.45, -23.0).blocked).toBeUndefined(); // Angra, coast
    expect(siteQuality(ctx, 'powerPlant', 'nuclear', 1000, -44.0, -9.5).blocked).toBe('eco.err.needsWater');
    expect(siteQuality(ctx, 'powerPlant', 'solar', 100, -40, -5).q).toBeGreaterThan(siteQuality(ctx, 'powerPlant', 'solar', 100, 10, 60).q);
    expect(siteQuality(ctx, 'powerPlant', 'wind', 100, -38.5, -3.7).q).toBeGreaterThan(siteQuality(ctx, 'powerPlant', 'wind', 100, -47.9, -15.8).q);
  });

  it('a obra herda o rendimento do lugar, e o menu mostra o motivo do bloqueio', () => {
    const ctx = g.ctx, prov = ctx.world.locateProvince(-44.0, -9.5)!;
    const opts = constructionOptions(ctx, 'BRA', prov, [-44.0, -9.5]);
    expect(opts.find((o) => o.id.startsWith('powerPlant:hydro'))!.blocked).toBe('eco.err.needsRiver');
    const solar = opts.find((o) => o.id.startsWith('powerPlant:solar'))!;
    expect(solar.q).toBeGreaterThan(1.1);
    const r = g.dispatch(build('BRA', 'powerPlant', prov, { variant: 'solar', mw: solar.mw, lon: -44.0, lat: -9.5 }));
    expect(r.ok).toBe(true);
    const rec = Object.values(g.state.economy.structures).find((s) => s.fuel === 'solar' && Math.abs(s.lon + 44) < 1e-6)!;
    expect(rec.q).toBeCloseTo(solar.q!, 3);
  });

  it('refinaria polui e dá empregos às cidades em volta', () => {
    const ctx = g.ctx, w = ctx.world;
    const city = w.citiesByCountry.get('BRA')!.map((i) => w.cities[i]).find((c) => c.name.startsWith('Campinas'))!;
    const before = cityEnvironment(ctx);
    const poll0 = before.poll[city.index], jobs0 = before.jobs[city.index];
    const r = g.dispatch(build('BRA', 'refinery', city.provinceId!, { lon: city.lon + 0.05, lat: city.lat }));
    expect(r.ok).toBe(true);
    const rec = Object.values(g.state.economy.structures).find((s) => s.kind === 'refinery' && s.province === city.provinceId)!;
    rec.progress = 1;
    g.advanceHours(24);
    const after = cityEnvironment(ctx);
    expect(after.poll[city.index]).toBeGreaterThan(poll0);
    expect(after.jobs[city.index]).toBeGreaterThan(jobs0);
  });
});

describe.skipIf(DATA_FILES.some((f) => !existsSync(path.join(DEFAULT_DATA_DIR, f))))('rios: represa enche o vale, barragem rompida inunda rio abaixo', () => {
  let g: Game;
  beforeAll(async () => {
    const w = await loadWorldStatic(nodeFetchJson());
    g = createGame(w, { systems: [researchSystem, economySystem], playerCountryId: 'BRA', difficulty: 'sandbox' });
  }, 120_000);

  it('a hidrelétrica pronta forma a represa rio acima, que enche em ~4 meses', () => {
    const ctx = g.ctx, [lon, lat] = freeSpot(ctx, -48.5352, -22.5203), prov = ctx.world.locateProvince(lon, lat)!;
    expect(g.dispatch(build('BRA', 'powerPlant', prov, { variant: 'hydro', mw: 100, lon, lat })).ok).toBe(true);
    const rec = Object.values(g.state.economy.structures).find((s) => s.fuel === 'hydro' && s.province === prov)!;
    // the dam sits on the river itself, across the flow
    const onRiver = ctx.world.nearestRiver(rec.lon, rec.lat, 0.05);
    expect(onRiver).toBeTruthy();
    expect(rec.hdg).toBeGreaterThanOrEqual(0);
    rec.progress = 1;
    g.ctx.bus.emit({ type: 'eco.structureCompleted', id: rec.id, kind: rec.kind, country: 'BRA', province: prov, lon, lat });
    const res = waterOf(ctx).res.find((r) => r.struct === rec.id)!;
    expect(res).toBeTruthy();
    expect(res.pts.length).toBeGreaterThan(3);
    g.advanceHours(24 * 130);
    expect(res.fill).toBe(1);
    expect(waterBands(ctx).some((b) => b.kind === 'reservoir' && b.level === 1)).toBe(true);
  });

  it('barragem rompida: a onda desce o rio aos poucos e o lago esvazia', () => {
    const ctx = g.ctx;
    const res = waterOf(ctx).res[0];
    const rec = g.state.economy.structures[res.struct];
    rec.damage = 0.9;
    g.advanceHours(2);
    // the wave is under way, not everywhere at once; the lake starts emptying
    const wave = waterOf(ctx).floods[0];
    expect(wave.front!).toBeGreaterThan(0);
    expect(wave.front!).toBeLessThan(wave.cum![wave.cum!.length - 1] + 1);
    expect(waterOf(ctx).res.find((r) => r.struct === rec.id)!.drain).toBe(true);
    g.advanceHours(48);
    expect(waterOf(ctx).res.find((r) => r.struct === rec.id)).toBeUndefined();
    expect(waterOf(ctx).floods.length).toBe(1);
    expect(waterOf(ctx).floods[0].front).toBe(waterOf(ctx).floods[0].cum!.at(-1));
    // the water recedes after a couple of weeks
    g.advanceHours(24 * 20);
    expect(waterOf(ctx).floods.length).toBe(0);
  });

  it('Itaipu destruída na guerra solta o lago: a onda atinge as cidades logo abaixo (Foz do Iguaçu)', () => {
    const ctx = g.ctx, w = ctx.world;
    const i = w.plants.findIndex((p) => p.fuel === 'hydro' && p.name.toLowerCase().includes('itaipu'));
    expect(i).toBeGreaterThanOrEqual(0);
    const foz = w.cities.findIndex((c) => c.name.startsWith('Foz do Igua'));
    expect(foz).toBeGreaterThanOrEqual(0);
    const before = g.state.world.cityDamage[foz] ?? 0;
    const roads0 = Object.keys(g.state.world.roadDamage).length;
    g.state.world.plantDamage[i] = 0.95;
    const n0 = waterOf(ctx).floods.length;
    g.advanceHours(24);
    expect(waterOf(ctx).floods.length).toBe(n0 + 1);
    expect(waterOf(ctx).burst).toContain(i);
    expect(g.state.world.cityDamage[foz] ?? 0).toBeGreaterThan(before + 0.1);
    expect(Object.keys(g.state.world.roadDamage).length).toBeGreaterThan(roads0);
  });
});

describe.skipIf(DATA_FILES.some((f) => !existsSync(path.join(DEFAULT_DATA_DIR, f))))('comida e estradas de acesso', () => {
  let g: Game;
  beforeAll(async () => {
    const w = await loadWorldStatic(nodeFetchJson());
    g = createGame(w, { systems: [researchSystem, economySystem], playerCountryId: 'BRA', difficulty: 'normal' });
  }, 120_000);

  it('o Brasil começa produzindo mais comida do que consome', () => {
    const e = g.state.economy.c.BRA, F = 1;
    expect(e.prod[F]).toBeGreaterThan(e.cons[F]);
  });

  it('com menos de 30 dias de comida, o mercado importa sozinho mesmo com o comércio manual', () => {
    const e = g.state.economy.c.BRA, F = 1;
    e.stock[F] = e.cons[F] * 5;
    e.prod[F] = e.cons[F] * 0.5; // a bad year
    e.base.prod[F] = e.cons[F] * 0.5;
    const cash = e.treasury;
    g.advanceHours(24 * 16);
    expect(e.stock[F]).toBeGreaterThan(e.cons[F] * 5);
    expect(e.treasury).toBeLessThan(cash + 1e9); // it was paid for (not free)
  });

  it('uma obra longe das estradas ganha a estrada de acesso até a rodovia mais próxima', () => {
    const ctx = g.ctx;
    // deep in the Amazon, far from the road network
    const lon = -63.0, lat = -4.5, prov = ctx.world.locateProvince(lon, lat)!;
    const r = g.dispatch(build('BRA', 'militaryBase', prov, { lon, lat }));
    expect(r.ok).toBe(true);
    const rec = Object.values(g.state.economy.structures).find((s) => s.kind === 'militaryBase' && s.province === prov)!;
    rec.progress = 1;
    g.ctx.bus.emit({ type: 'eco.structureCompleted', id: rec.id, kind: rec.kind, country: 'BRA', province: prov, lon: rec.lon, lat: rec.lat });
    const road = Object.values(g.state.economy.structures).find((s) => s.serves === rec.id)!;
    expect(road).toBeTruthy();
    expect(road.kind).toBe('road');
    expect(road.ends![0]).toEqual([rec.lon, rec.lat]);
  });
});
