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

  it('hidrelétrica pela vazão real do rio: o Paraná sustenta muito, um rio menor rende menos, sem rio é bloqueada', () => {
    const ctx = g.ctx;
    const itaipu = siteQuality(ctx, 'powerPlant', 'hydro', 3000, -54.59, -25.41);
    expect(itaipu.blocked).toBeUndefined();
    expect(itaipu.q).toBe(1);
    expect(itaipu.capMw!).toBeGreaterThan(3000); // ~10 000 m³/s
    expect(itaipu.notes).toContain('eco.site.riverStrong');
    expect(siteQuality(ctx, 'powerPlant', 'hydro', 500, -44.0, -9.5).blocked).toBe('eco.err.needsRiver'); // sertão, no river
    // the Tietê (~600 m³/s) at Barra Bonita: a 100 MW plant fits, a 5 000 MW one is capped by the river
    const small = siteQuality(ctx, 'powerPlant', 'hydro', 100, -48.5352, -22.5203), big = siteQuality(ctx, 'powerPlant', 'hydro', 5000, -48.5352, -22.5203);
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
    const ctx = g.ctx, lon = -48.5352, lat = -22.5203, prov = ctx.world.locateProvince(lon, lat)!;
    expect(g.dispatch(build('BRA', 'powerPlant', prov, { variant: 'hydro', mw: 100, lon, lat })).ok).toBe(true);
    const rec = Object.values(g.state.economy.structures).find((s) => s.fuel === 'hydro' && s.province === prov)!;
    rec.progress = 1;
    g.ctx.bus.emit({ type: 'eco.structureCompleted', id: rec.id, kind: rec.kind, country: 'BRA', province: prov, lon, lat });
    const res = waterOf(ctx).res.find((r) => r.struct === rec.id)!;
    expect(res).toBeTruthy();
    expect(res.pts.length).toBeGreaterThan(3);
    g.advanceHours(24 * 130);
    expect(res.fill).toBe(1);
    expect(waterBands(ctx).some((b) => b.kind === 'reservoir' && b.level === 1)).toBe(true);
  });

  it('barragem rompida: a enchente desce o rio e atinge as estradas; a represa some', () => {
    const ctx = g.ctx;
    const res = waterOf(ctx).res[0];
    const rec = g.state.economy.structures[res.struct];
    const roadDmg0 = Object.keys(g.state.world.roadDamage).length;
    rec.damage = 0.9;
    g.advanceHours(24);
    expect(waterOf(ctx).res.find((r) => r.struct === rec.id)).toBeUndefined();
    expect(waterOf(ctx).floods.length).toBe(1);
    expect(Object.keys(g.state.world.roadDamage).length).toBeGreaterThan(roadDmg0);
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
    g.state.world.plantDamage[i] = 0.95;
    const n0 = waterOf(ctx).floods.length;
    g.advanceHours(24);
    expect(waterOf(ctx).floods.length).toBe(n0 + 1);
    expect(waterOf(ctx).burst).toContain(i);
    expect(g.state.world.cityDamage[foz] ?? 0).toBeGreaterThan(before + 0.1);
  });
});
