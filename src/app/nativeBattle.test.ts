import {beforeAll,describe,expect,it} from 'vitest';
import {loadWorldStatic} from '../data/loadWorld';
import {nodeFetchJson} from '../data/fetchNode';
import type {WorldStatic} from '../core/world-types';
import {createCombinedArmsScenario,SCENARIO_TYPES} from './combinedArmsScenario';
import {nativePacket,nativeSideOf} from './nativeBattle';
import {sitesNear} from '../sim/sites';
import {haversineKm} from '../core/geo';
describe('campanha para batalha nativa com dados reais',()=>{
 let world:WorldStatic;
 beforeAll(async()=>{world=await loadWorldStatic(nodeFetchJson());},120000);
 it('transfere todos os tipos, coalizões e referências únicas sem aeroporto',()=>{
  const {game,battleId}=createCombinedArmsScenario(world),packet=nativePacket(game.ctx,battleId);
  expect(packet.battle.sides).toHaveLength(2);
  for(const side of packet.battle.sides){
   expect(side.squads.length).toBeGreaterThanOrEqual(SCENARIO_TYPES.length);
   const refs=side.squads.map(u=>u.ref);expect(new Set(refs).size).toBe(refs.length);
   for(const kind of ['inf','special','recon','mbt','mech','artillery','mlrs','sam','radar','drone_recon','drone_kamikaze','heli','jet'])expect(side.squads.some(u=>u.kind===kind),kind).toBe(true);
  }
  expect(packet.battle.sides[0].country).toBe('BRA');
  expect(packet.battle.sides[0].squads.find(u=>u.kind==='recon')!.intelligence).toBeGreaterThan(packet.battle.sides[0].squads.find(u=>u.kind==='inf')!.intelligence);
  expect(JSON.parse(JSON.stringify(packet))).toEqual(packet);
 },30000);
 it('estruturas reais: usina no lugar e tamanho certos; o pacote leva as da área e o dano da batalha volta à campanha',()=>{
  const {game,battleId}=createCombinedArmsScenario(world),ctx=game.ctx;
  // the largest plant of the data, found where it stands, with its model and a size that grows with capacity
  const i=world.plants.reduce((b,p,k)=>p.mw>world.plants[b].mw?k:b,0),plant=world.plants[i];
  const found=sitesNear(ctx,plant.lon,plant.lat,1)[0];
  expect(found.ref).toBe(`plant:${i}`);
  expect(found.model).toMatch(/^plant_|^wind_|^solar_/);
  expect(found.sizeM).toBeGreaterThan(100);
  expect(found.health).toBe(1);
  // the packet carries only what stands in the battle area (no airports: the battle draws them from the map)
  const packet=nativePacket(ctx,battleId);
  expect(Array.isArray(packet.sites)).toBe(true);
  for(const st of packet.sites!){expect(haversineKm(packet.lon,packet.lat,st.lon,st.lat)).toBeLessThanOrEqual(5.6);expect(st.ref.startsWith('airport:')).toBe(false);}
  // what the battle wrecked stays wrecked
  const winner=packet.battle.sides[0].strategicSide;
  const squads=packet.battle.sides.flatMap(side=>side.squads.map(u=>({ref:u.ref,strength:1,morale:1,fatigue:0})));
  const r=game.dispatch({type:'mil.applyTacticalResult',country:game.state.meta.playerCountryId,result:{battle:battleId,winner,squads,collateral:0,sites:[{ref:`plant:${i}`,damage:0.4}]}} as never);
  expect(r.ok).toBe(true);
  expect(game.state.world.plantDamage[i]).toBeCloseTo(0.4,2);
  expect(sitesNear(ctx,plant.lon,plant.lat,1)[0].health).toBeCloseTo(0.6,2);
 },30000);
 it('mapeia o defensor humano ao lado controlável sem inverter o vencedor estratégico',()=>{
  const {game,battleId}=createCombinedArmsScenario(world);
  const battle=game.ctx.api.military.battle(battleId)!;
  game.state.meta.playerCountryId=battle.defenderCountries[0];
  const packet=nativePacket(game.ctx,battleId);
  expect(packet.battle.sides[0].country).toBe(game.state.meta.playerCountryId);
  expect(packet.battle.sides[0].strategicSide).toBe('defenders');
  expect(packet.battle.attacker).toBe(1);
 },30000);
 it('batalha da guerra do jogador travada por outros: comanda o lado contra o inimigo; fora da sua guerra, não',()=>{
  const {game,battleId}=createCombinedArmsScenario(world);
  const battle=game.ctx.api.military.battle(battleId)!;
  const outsider=['JPN','NZL','ISL'].find(c=>!battle.attackerCountries.includes(c)&&!battle.defenderCountries.includes(c))!;
  game.state.meta.playerCountryId=outsider;
  expect(nativeSideOf(game.ctx,battleId)).toBe(null);
  expect(()=>nativePacket(game.ctx,battleId)).toThrow();
  expect(game.dispatch({type:'dip.declareWar',country:outsider,target:battle.attackerCountries[0],force:true}).ok).toBe(true);
  expect(nativeSideOf(game.ctx,battleId)).toBe('defenders');
  const p=nativePacket(game.ctx,battleId);
  expect(p.battle.sides[0].strategicSide).toBe('defenders');
  expect(p.battle.sides[0].country).toBe(battle.defenderCountries[0]);
  expect(p.battle.attacker).toBe(1);
 },30000);
 it('mantém quantidades de unidades agrupadas e o contrato de perdas relativas',()=>{
  const {game,battleId}=createCombinedArmsScenario(world);
  const b=game.ctx.api.military.battle(battleId)!;
  const f=game.state.military.forms[b.attackers[0]];f.u[0].k=2;
  const packet=nativePacket(game.ctx,battleId);
  const unit=packet.battle.sides.flatMap(s=>s.squads).find(u=>u.ref===f.id+':0')!;
  expect(unit.count).toBe(24);
  const original=f.u[0].s;
  const r=game.dispatch({type:'mil.applyTacticalResult',country:'BRA',result:{battle:battleId,winner:'draw',squads:[{ref:unit.ref,strength:.75,morale:.8,fatigue:.2}]}});
  expect(r.ok).toBe(true);expect(f.u[0].s).toBeCloseTo(original*.75,3);
 },30000);
});

