import type { Ctx, GameMeta } from '../core/contracts';
import type { Game } from '../core/game';
import { UNITS } from '../sim/military/catalog';
import { damageSite, sitesNear, type Site } from '../sim/sites';
import { waterBands, type WaterBand } from '../sim/economy/water';
import { haversineKm } from '../core/geo';
import { scarsNear, type Scars } from '../sim/military';
import { appHost } from './host';
import { saveToSlot } from './save';

/** airdrop: the formation came down by parachute in the last day, so in the detailed battle it starts jumping. */
export interface NativeUnit { ref:string; name:string; kind:string; count:number; modelId:string; country:string; morale:number; ammo:number; intelligence:number; strength:number; airdrop?:boolean; }
const AIRDROP_HOURS=24;
/** Detailed battle controls chosen in Settings (read from the saved settings without loading the UI store). */
const controls=():'easy'|'hard'=>{try{return JSON.parse(localStorage.getItem('meridiano.settings.v1')??'{}').controls==='hard'?'hard':'easy';}catch{return 'easy';}};
/** How much the machine can run on the field at once (weighted load per side). The rest of a big force waits as a reserve and comes in as units are lost. */
const fieldBudget=():number=>{const cores=(typeof navigator!=='undefined'&&navigator.hardwareConcurrency)||4,mem=(typeof navigator!=='undefined'&&(navigator as any).deviceMemory)||8;return Math.round(Math.max(300,Math.min(900,cores*45,mem*110)));};
const flightAssist=():boolean=>{try{return JSON.parse(localStorage.getItem('meridiano.settings.v1')??'{}').flightAssist===true;}catch{return false;}};
export interface NativePacket {
  version:1; name:string; lon:number; lat:number;
  /** hour: local solar hour (sun); clock: campaign hours in the place's local time (the clock the battle shows) */
  time:{hour:number;dayOfYear:number;clock:number}; weather:Record<string,number>;
  /** Power plants, ports and built structures standing in the battle area: real, destructible buildings there. */
  sites?:Site[];
  /** Reservoirs and floods of the game crossing the area: the battle raises its water there. */
  water?:WaterBand[];
  /** Marks earlier battles left here (lon/lat): the battle starts with them. */
  scars?:Scars;
  battle:{strategicBattleId:string; player:number; attacker:number; seed:number; controls?:'easy'|'hard'; flightAssist?:boolean; budget?:number; sides:{country:string; countries:string[]; strategicSide:'attackers'|'defenders'; position:number[]; intel:number; squads:NativeUnit[]; support:Record<string,number>}[]};
}
export interface NativeResult {session:string;strategicBattleId:string;outcome:string;winner:number;reason:string;squads:{ref:string;strength:number;morale:number;fatigue:number}[];collateral:number;
  /** Damage the sites of the area took (0..1 of their health), by `Site.ref`. */
  sites?:{ref:string;damage:number}[];
  /** Marks left on the ground, in the battle's local metres (+X east, +Z south). */
  scars?:{craters?:number[][];ruins?:number[][];burned?:number[][]};}
export interface NativeSession {id:string;state:string;stage:string;progress:number;error:string|null;result:NativeResult|null;battleId:string;}
export interface NativeCampaign {session:string;battleId:string;resume:boolean;applied:boolean;input:NativePacket;}
declare module '../core/contracts' { interface GameMeta { nativeBattle?:NativeCampaign; } }
const API='http://127.0.0.1:8766';
let token='';
async function request<T>(route:string, body?:unknown):Promise<T> {
  const response=await fetch(API+route,{method:body===undefined?'GET':'POST',headers:body===undefined?{}:{'Content-Type':'application/json','X-Meridiano-Token':token},body:body===undefined?undefined:JSON.stringify(body),signal:AbortSignal.timeout(12000)});
  const result=await response.json();if(!response.ok)throw new Error(result.error||'Serviço local indisponível');return result;
}
export async function nativeAvailable():Promise<boolean> {
  if(!['localhost','127.0.0.1'].includes(location.hostname))return false;
  try {const s=await request<{version:number;token:string}>('/status');token=s.token;return s.version===1;}catch{return false;}
}
const TYPES:Record<string,string>={infantry:'inf',special_forces:'special',engineer:'engineer',mech_infantry:'mech',armor:'mbt',recon:'recon',artillery:'artillery',mlrs:'mlrs',air_defense:'sam',logistics:'logistics',radar:'radar',drone:'drone_recon',kamikaze_drone:'drone_kamikaze',attack_heli:'heli',transport_heli:'transport_heli',fighter:'jet',bomber:'bomber',air_transport:'air_transport'};
function distance(a:number[],b:number[]):number {const lat=(a[1]+b[1])*Math.PI/360;return Math.hypot((a[0]-b[0])*Math.cos(lat),a[1]-b[1])*111.2;}
/** Side the player commands: their own; in a battle of their war fought by others (an ally against their enemy), the
 * side against their enemy; null when the battle is not part of the player's war. */
export function nativeSideOf(ctx:Ctx,id:string):'attackers'|'defenders'|null {
  const b=ctx.api.military.battle(id); if(!b)return null;
  const me=ctx.state.meta.playerCountryId;
  if(b.attackerCountries.includes(me))return 'attackers';
  if(b.defenderCountries.includes(me))return 'defenders';
  const enemies=new Set(ctx.api.diplomacy?.enemies(me)??[]);
  if(b.attackerCountries.some(c=>enemies.has(c)))return 'defenders';
  if(b.defenderCountries.some(c=>enemies.has(c)))return 'attackers';
  return null;
}
export function nativePacket(ctx:Ctx,id:string):NativePacket {
  const b=ctx.api.military.battle(id); if(!b)throw new Error('A batalha já terminou');
  const side=nativeSideOf(ctx,id); if(!side)throw new Error('Esta batalha não faz parte da sua guerra');
  const defender=side==='defenders';
  const order=defender?['defenders','attackers'] as const:['attackers','defenders'] as const;
  const sides=order.map(key=>{
    const countries=key==='attackers'?b.attackerCountries:b.defenderCountries;
    const ids=(key==='attackers'?b.attackers:b.defenders).slice();
    for(const country of countries)for(const f of ctx.api.military.formations({country,domain:'air'})) {
      if(f.battleId&&f.battleId!==id)continue;
      if(f.units.some(u=>TYPES[u.template]&&distance(f.pos,b.pos)<=(UNITS[u.template]?.radius||0))&&!ids.includes(f.id)) ids.push(f.id);
    }
    const squads:NativeUnit[]=[], positions:number[][]=[];
    for(const fid of ids) {
      const f=ctx.api.military.formation(fid);if(!f)continue;
      if(f.domain==='land')positions.push(f.pos);
      const pd=ctx.state.military.forms[fid]?.pd, jumped=pd!==undefined&&ctx.state.time.hours-pd<=AIRDROP_HOURS;
      f.units.forEach((unit,slot)=>{
        const kind=TYPES[unit.template], spec=UNITS[unit.template];if(!kind||!spec||unit.strength<0.02)return;
        squads.push({ref:fid+':'+slot,name:f.name,kind,count:Math.max(1,Math.round(spec.ents*(ctx.state.military.forms[fid]?.u[slot]?.k||1)*unit.strength)),modelId:unit.modelId,country:f.country,morale:f.morale,ammo:f.supply,strength:unit.strength,intelligence:Math.min(1,0.25+f.experience*0.35+(kind==='recon'||kind==='special'?0.35:0)),...(jumped&&['inf','special','recon'].includes(kind)?{airdrop:true}:{})});
      });
    }
    if(!squads.length)throw new Error('Um dos lados está sem tropas disponíveis');
    const position=positions.length?[positions.reduce((n,p)=>n+p[0],0)/positions.length,positions.reduce((n,p)=>n+p[1],0)/positions.length]:b.pos.slice();
    return {country:countries[0],countries,strategicSide:key,position,intel:Math.max(...squads.map(s=>s.intelligence)),squads,support:{artillery:0,airstrike:0,drone:0}};
  });
  const w=ctx.api.military.weather(b.pos[0],b.pos[1]);
  return {version:1,name:'Batalha '+id,lon:b.pos[0],lat:b.pos[1],time:{hour:((ctx.state.time.hours+b.pos[0]/15)%24+24)%24,dayOfYear:Math.floor(ctx.state.time.hours/24)%365+1,clock:ctx.state.time.hours+Math.round(b.pos[0]/15)},weather:{cloud:w.precip,fog:w.fog,rain:w.precip},sites:sitesNear(ctx,b.pos[0],b.pos[1],5.6,{plants:true,ports:true,airports:false}),water:waterBands(ctx).filter(w=>w.pts.some(p=>haversineKm(b.pos[0],b.pos[1],p[0],p[1])<12)),scars:scarsNear(ctx,b.pos[0],b.pos[1],6),battle:{strategicBattleId:id,player:0,attacker:defender?1:0,seed:ctx.state.meta.seed,controls:controls(),flightAssist:flightAssist(),budget:fieldBudget(),sides}};
}
export async function beginNativeBattle(game:Game,id:string):Promise<NativeSession> {
  if(!await nativeAvailable())throw new Error('Abra o Meridiano pelo aplicativo instalado para usar a batalha detalhada.');
  if(game.state.meta.nativeBattle&&!game.state.meta.nativeBattle.applied)throw new Error('Conclua ou recupere a batalha detalhada atual');
  const packet=nativePacket(game.ctx,id), resume=!game.state.time.paused, country=game.state.meta.playerCountryId;
  game.dispatch({type:'game.pause',country});
  const lock=game.dispatch({type:'mil.setTactical',country,battle:id,active:true});if(!lock.ok)throw new Error(lock.reason);
  try {
    await saveToSlot('antes-da-batalha',game);
    const session=await request<NativeSession>('/prepare',packet);
    game.state.meta.nativeBattle={session:session.id,battleId:id,resume,applied:false,input:packet};
    await saveToSlot('autosave',game);appHost.getState().touchGame();return session;
  }catch(e){game.dispatch({type:'mil.setTactical',country,battle:id,active:false});if(resume)game.dispatch({type:'game.resume',country});throw e;}
}
export const readNativeSession=(id:string)=>request<NativeSession>('/battle/'+id);
export const launchNativeSession=(id:string)=>request<NativeSession>('/battle/'+id+'/launch',{});
export const cancelNativeSession=(id:string)=>request<NativeSession>('/battle/'+id+'/cancel',{});
/** The battle's marks (local metres around lon0/lat0, the pack's projection) as lon/lat. */
export function scarsToWorld(lon0:number,lat0:number,s:NativeResult['scars']):Scars {
  const mLat=111132.954-559.822*Math.cos(2*lat0*Math.PI/180), mLon=111412.84*Math.cos(lat0*Math.PI/180);
  const conv=(list:number[][]|undefined)=>(Array.isArray(list)?list:[]).filter(m=>Array.isArray(m)&&m.every(Number.isFinite)).map(([x,z,...rest])=>[lon0+x/mLon,lat0-z/mLat,...rest]);
  return {craters:conv(s?.craters),ruins:conv(s?.ruins),burned:conv(s?.burned)};
}
export async function finishNativeSession(game:Game,session:NativeSession):Promise<void> {
  const n=game.state.meta.nativeBattle;if(!n||n.session!==session.id)return;
  const country=game.state.meta.playerCountryId;
  if(!n.applied) {
    const r=session.result;
    if(session.state==='finished'&&r&&r.session===n.session&&r.strategicBattleId===n.battleId) {
      const valid=new Set(n.input.battle.sides.flatMap(s=>s.squads.map(u=>u.ref)));
      if(!Array.isArray(r.squads)||r.squads.length!==valid.size||new Set(r.squads.map(s=>s.ref)).size!==valid.size||r.squads.some(s=>!valid.has(s.ref)||![s.strength,s.morale,s.fatigue].every(v=>Number.isFinite(v)&&v>=0&&v<=1)))throw new Error('Resultado com tropas ou valores inconsistentes');
      const known=new Set<string>((n.input.sites??[]).map(s=>s.ref));
      const winner=r.winner===-1?'draw':n.input.battle.sides[r.winner]?.strategicSide;
      if(!winner)throw new Error('Vencedor inválido');
      const result=game.dispatch({type:'mil.applyTacticalResult',country,result:{battle:n.battleId,winner,squads:r.squads,collateral:Math.max(0,Math.min(1,r.collateral||0)),sites:(Array.isArray(r.sites)?r.sites:[]).filter(s=>known.has(s.ref)),scars:scarsToWorld(n.input.lon,n.input.lat,r.scars)}});
      if(!result.ok)throw new Error(result.reason);
    } else game.dispatch({type:'mil.setTactical',country,battle:n.battleId,active:false});
    n.applied=true;await saveToSlot('autosave',game);
  }
  // The world stays paused for inspection after returning; the player resumes explicitly.
  await request('/battle/'+n.session+'/ack',{});
  delete game.state.meta.nativeBattle;await saveToSlot('autosave',game);appHost.getState().touchGame();
}

