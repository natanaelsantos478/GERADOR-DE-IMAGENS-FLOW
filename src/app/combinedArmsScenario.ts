import type {WorldStatic} from '../core/world-types';
import {createGame} from '../core/game';
import {SYSTEMS} from './systems';
import {createFormation} from '../sim/military/forces';
import {detectContacts} from '../sim/military/combat';
import {apisOf} from '../sim/military/env';
import {UNITS} from '../sim/military/catalog';
export const SCENARIO_TYPES=['infantry','special_forces','recon','armor','mech_infantry','engineer','logistics','artillery','mlrs','air_defense','radar','drone','kamikaze_drone','attack_heli','transport_heli','fighter','bomber','air_transport'];
const NAMES:Record<string,string>={infantry:'Infantaria',special_forces:'Forças especiais',recon:'Reconhecimento',armor:'Blindados',mech_infantry:'Mecanizada',engineer:'Engenharia',logistics:'Logística',artillery:'Artilharia',mlrs:'Foguetes',air_defense:'Antiaérea',radar:'Radar móvel',drone:'Drone de reconhecimento',kamikaze_drone:'Drone de ataque',attack_heli:'Helicópteros de ataque',transport_heli:'Helicópteros de transporte',fighter:'Caças',bomber:'Bombardeiros',air_transport:'Transporte aéreo'};
/** An explicitly selected exercise on real geography, using real military formation and contact APIs. */
export function createCombinedArmsScenario(world:WorldStatic){
 const game=createGame(world,{systems:SYSTEMS,playerCountryId:'BRA',difficulty:'sandbox',seed:20261203,paused:true,automation:{}});
 game.state.time.hours=17;
 const war=game.dispatch({type:'dip.declareWar',country:'BRA',target:'ARG',force:true});if(!war.ok)throw new Error(war.reason);
 const ids:string[][]=[[],[]];
 for(let side=0;side<2;side++)for(const [i,template]of SCENARIO_TYPES.entries()){
  const spec=UNITS[template],country=side===0?'BRA':'ARG';
  const pos:[number,number]=[-49.155+(side===0?-.009:.009),-16.672+(i%3-1)*.001];
  const formation=createFormation(game.ctx,country,spec.domain as 'land'|'air',pos,[{t:template,k:1,s:1}],null,{exp:template==='special_forces'?.8:.45,name:NAMES[template]+' — '+country});
  formation.m=.9;formation.s=1;formation.o=1;
  ids[side].push(formation.id);
 }
 detectContacts(game.ctx,apisOf(game.ctx));
 const battle=game.ctx.api.military.battles().find(b=>b.attackers.includes(ids[0][0])||b.defenders.includes(ids[0][0]));
 if(!battle)throw new Error('O exercício não produziu uma batalha terrestre');
 game.state.time.paused=true;
 return {game,battleId:battle.id,formationIds:ids};
}

