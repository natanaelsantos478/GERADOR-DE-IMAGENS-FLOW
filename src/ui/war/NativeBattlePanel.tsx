import {useEffect,useState} from 'react';
import {appHost,useAppHost} from '../../app/host';
import {cancelNativeSession,finishNativeSession,launchNativeSession,nativeAvailable,readNativeSession,type NativeSession} from '../../app/nativeBattle';
import {addTexts,t} from '../i18n';
addTexts({'ui.native.title':'Batalha detalhada','ui.native.open':'Entrar no campo de batalha','ui.native.cancel':'Cancelar preparação','ui.native.return':'Voltar à campanha','ui.native.wait':'A batalha está aberta em outra janela.','ui.native.recover':'Conexão interrompida. Sua campanha está pausada e preservada.','ui.native.interrupted':'A batalha foi interrompida. Nenhum resultado foi aplicado.','ui.native.ready':'O cenário está pronto. Você posicionará suas tropas antes de iniciar o combate.'});
export function NativeBattlePanel(){
 const game=useAppHost(s=>s.game),version=useAppHost(s=>s.gameVersion),id=game?.state.meta.nativeBattle?.session;
 const [session,setSession]=useState<NativeSession|null>(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 useEffect(()=>{if(!id){setSession(null);return;}let alive=true;const poll=async()=>{try{if(!await nativeAvailable())throw new Error(t('ui.native.recover'));const s=await readNativeSession(id);if(alive){setSession(s);setError('');}}catch(e){if(alive)setError(String(e instanceof Error?e.message:e));}};void poll();const timer=setInterval(()=>void poll(),1500);return()=>{alive=false;clearInterval(timer);};},[id,version]);
 if(!id||!game)return null;
 const action=async(fn:()=>Promise<unknown>)=>{setBusy(true);try{await fn();}catch(e){setError(e instanceof Error?e.message:String(e));}finally{setBusy(false);}};
 const terminal=session&&['finished','interrupted','cancelled','error','acknowledged'].includes(session.state);
 return <div className="native-battle-shade" data-testid="native-battle-panel"><section className="native-battle-dialog" role="dialog" aria-modal="true" aria-label={t('ui.native.title')}>
  <h2>{t('ui.native.title')}</h2><p>{session?.stage||'Conectando ao campo de batalha…'}</p>
  {session?.state==='building'&&<><progress value={session.progress} max={1}/><p className="dim">Relevo, vias, construções e vegetação reais são preparados para este local.</p></>}
  {session?.state==='ready'&&<p>{t('ui.native.ready')}</p>}
  {session?.state==='running'&&<p>{t('ui.native.wait')}</p>}
  {session?.state==='finished'&&<p>{session.result?.winner===0?'Sua força venceu.':session.result?.winner===1?'Sua força perdeu.':'A batalha terminou em empate.'} {session.result?.reason}</p>}
  {session?.state==='interrupted'&&<p>{t('ui.native.interrupted')}</p>}
  {(error||session?.error)&&<p role="alert">{error||session?.error}</p>}
  <div className="row gap8">
   {session?.state==='ready'&&<button className="btn primary" disabled={busy} onClick={()=>void action(async()=>setSession(await launchNativeSession(id)))}>{t('ui.native.open')}</button>}
   {session&&['building','ready'].includes(session.state)&&<button className="btn" disabled={busy} onClick={()=>void action(async()=>setSession(await cancelNativeSession(id)))}>{t('ui.native.cancel')}</button>}
   {terminal&&<button className="btn primary" disabled={busy} onClick={()=>void action(()=>finishNativeSession(appHost.getState().game!,session))}>{t('ui.native.return')}</button>}
  </div>
 </section></div>;
}

