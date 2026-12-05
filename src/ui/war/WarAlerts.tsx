/**
 * What the war does to the player, said plainly: a war that starts (declared by or on the player, or an ally's),
 * every battle of the player's troops (paused, with the choice of commanding it in the detailed battle or letting it
 * resolve), how each battle ended and which troops were lost, and the declaration of war needed to enter a country.
 */
import { useEffect, useRef, useState } from 'react';
import { appHost, useAppHost } from '../../app/host';
import { beginNativeBattle } from '../../app/nativeBattle';
import { playSound } from '../../audio';
import { dipCommands, selectWarDeclaration } from '../../sim/diplomacy';
import { battlePreviews } from '../../sim/military';
import { fmtInt } from '../fmt';
import { goToWhere } from '../goto';
import { Flag, Icon } from '../kit/Icon';
import { ui } from '../store';
import { countryName, dispatch, me, useGame } from '../useGame';

const ASK_KEY = 'meridiano.perguntarBatalha';
const readAsk = () => { try { return localStorage.getItem(ASK_KEY) !== '0'; } catch { return true; } };
const saveAsk = (v: boolean) => { try { localStorage.setItem(ASK_KEY, v ? '1' : '0'); } catch { /* sem armazenamento */ } };

interface Result { id: number; battle: string; where: [number, number]; won: boolean | null; mine: number; theirs: number; lost: string[] }
interface WarNote { id: number; text: string; enemy: string; at?: [number, number] }
let seq = 1;
/** Enemy formations already announced inside the player's land (formation → province), kept per game so that
 * reopening the map (after a detailed battle) does not announce them again. */
const insideByGame = new WeakMap<object, Map<string, string>>();

export function WarAlerts() {
  const game = useAppHost((s) => s.game);
  const [queue, setQueue] = useState<string[]>([]);
  const [results, setResults] = useState<Result[]>([]);
  const [wars, setWars] = useState<WarNote[]>([]);
  const [needWar, setNeedWar] = useState<string | null>(null);
  /** Orders stopped at the closed border, given again once war is declared. */
  const stopped = useRef<{ f: string; to: [number, number]; attack: boolean }[]>([]);
  const [ask, setAsk] = useState(readAsk);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const askRef = useRef(ask);
  askRef.current = ask;
  const lost = useRef(new Map<string, string[]>());

  useEffect(() => {
    if (!game) return;
    const mine = (a: string[], d: string[]) => a.includes(me()) || d.includes(me());
    const offs = [
      game.bus.on('mil.battleStarted', (e) => {
        if (!mine(e.attackerCountries, e.defenderCountries) || game.state.meta.nativeBattle) return;
        playSound('notify_alert');
        if (!askRef.current) return;
        setTimeout(() => { if (!game.state.time.paused) dispatch({ type: 'game.pause', country: me() }); }, 0);
        setQueue((q) => (q.includes(e.battle) ? q : [...q, e.battle]));
      }),
      game.bus.on('mil.formationDestroyed', (e) => {
        if (e.country !== me()) return;
        if (e.battle) lost.current.set(e.battle, [...(lost.current.get(e.battle) ?? []), e.name ?? e.formation]);
        else ui().toast(`Sua tropa ${e.name ?? ''} foi destruída.`, 'error');
      }),
      game.bus.on('mil.battleEnded', (e) => {
        setQueue((q) => q.filter((x) => x !== e.battle));
        if (!mine(e.attackerCountries, e.defenderCountries)) return;
        const att = e.attackerCountries.includes(me());
        const won = e.winner === 'draw' ? null : (e.winner === 'attackers') === att;
        const c = e.casualties;
        setResults((r) => [...r.slice(-2), {
          id: seq++, battle: e.battle, where: e.pos as [number, number], won,
          mine: att ? c.attackers : c.defenders, theirs: att ? c.defenders : c.attackers, lost: lost.current.get(e.battle) ?? [],
        }]);
        lost.current.delete(e.battle);
        playSound(won ? 'notify_info' : 'notify_alert');
      }),
      game.bus.on('news.added', ({ item }) => {
        const p = (item.params ?? {}) as Record<string, string>;
        if (item.textKey === 'dip.news.warDeclared' && (p.a === me() || p.b === me())) {
          const enemy = p.a === me() ? p.b : p.a;
          setWars((w) => [...w, { id: seq++, enemy, text: p.a === me() ? `Você declarou guerra a ${countryName(enemy)}.` : `${countryName(enemy)} declarou guerra a você!` }]);
        } else if (item.textKey === 'dip.news.joined' && p.country !== me() && game.ctx.api.diplomacy.atWar(me(), p.country)) {
          setWars((w) => [...w, { id: seq++, enemy: p.country, text: `${countryName(p.country)} entrou na guerra contra você.` }]);
        } else if ((item.textKey === 'mil.news.noPath' || item.textKey === 'mil.news.halted') && p.target && item.countries?.includes(me()) && !game.ctx.api.diplomacy.atWar(me(), p.target)) {
          const q = item.params as Record<string, unknown>;
          const fid = item.where && 'formation' in item.where ? item.where.formation : null;
          setNeedWar((cur) => {
            if (cur !== p.target) stopped.current = [];
            return p.target;
          });
          if (fid && typeof q.lon === 'number' && typeof q.lat === 'number') {
            stopped.current = [...stopped.current.filter((o) => o.f !== fid), { f: fid, to: [q.lon, q.lat], attack: q.attack === true }];
          }
        }
      }),
    ];
    // enemy troops inside the player's land: one note per province they enter (again only after they leave it)
    const inside = insideByGame.get(game) ?? new Map<string, string>();
    insideByGame.set(game, inside);
    const scan = setInterval(() => {
      const c0 = me(), enemies = game.ctx.api.diplomacy.enemies(c0);
      const owner = game.state.world.owner, now = new Map<string, string>(), fresh = new Map<string, { c: string; at: [number, number] }>();
      for (const c of enemies) {
        for (const f of game.ctx.api.military.formations({ country: c })) {
          if (f.domain !== 'land' || !f.province || owner[f.province] !== c0 || !game.ctx.api.military.visibleTo(c0, f.id)) continue;
          now.set(f.id, f.province);
          if (inside.get(f.id) !== f.province && !fresh.has(f.province)) fresh.set(f.province, { c, at: [f.pos[0], f.pos[1]] });
        }
      }
      inside.clear();
      for (const [k, v] of now) inside.set(k, v);
      if (!fresh.size) return;
      playSound('notify_alert');
      setWars((w) => [...w, ...[...fresh].map(([pr, x]) => ({
        id: seq++, enemy: x.c, at: x.at, text: `Tropas de ${countryName(x.c)} entraram em ${game.world.provinceById.get(pr)?.name ?? 'seu território'}!`,
      }))].slice(-4));
    }, 1500);
    return () => { offs.forEach((f) => f()); clearInterval(scan); };
  }, [game]);

  // the player's live battles; the dialog shows the first queued one still being fought (ended ones leave the queue
  // through mil.battleEnded)
  const live = useGame((g, ctx) => battlePreviews(ctx).filter((x) => x.attackerCountries.includes(g.state.meta.playerCountryId) || x.defenderCountries.includes(g.state.meta.playerCountryId)));
  const b = (live ?? []).find((x) => x.id === queue.find((q) => (live ?? []).some((l) => l.id === q))) ?? null;
  const battleId = b?.id;
  const desktop = ['localhost', '127.0.0.1'].includes(location.hostname);
  if (!game) return null;

  const next = () => { setErr(null); setQueue((q) => q.filter((x) => x !== battleId)); };
  const auto = () => { next(); if (queue.length <= 1 && game.state.time.paused) dispatch({ type: 'game.resume', country: me() }); };
  const detailed = () => {
    if (!battleId) return;
    setBusy(true);
    setErr(null);
    void beginNativeBattle(appHost.getState().game!, battleId).then(next)
      .catch((e: unknown) => setErr(`Não foi possível abrir a batalha detalhada: ${e instanceof Error ? e.message : String(e)}`))
      .finally(() => setBusy(false));
  };
  const enemyOf = (x: NonNullable<typeof b>) => (x.attackerCountries.includes(me()) ? x.defenderCountries : x.attackerCountries);

  return (
    <>
      <div className="war-notes pe" data-testid="war-notes">
        {wars.map((w) => (
          <div key={w.id} className="war-note">
            <Flag id={w.enemy} width={30} /><b className="grow">{w.text}</b>
            <button className="btn sm" onClick={() => { goToWhere(w.at ? { lon: w.at[0], lat: w.at[1] } : { country: w.enemy }, w.at ? 150_000 : 2_500_000); setWars((l) => l.filter((x) => x.id !== w.id)); }}><Icon name="locate" />Ver</button>
            <button className="btn ghost sm" aria-label="Fechar" onClick={() => setWars((l) => l.filter((x) => x.id !== w.id))}><Icon name="close" /></button>
          </div>
        ))}
        {results.map((r) => (
          <div key={r.id} className={`battle-result ${r.won === true ? 'won' : r.won === false ? 'lost' : ''}`} data-testid="battle-result">
            <div className="row gap8">
              <b className="grow">{r.won === true ? 'Vitória' : r.won === false ? 'Derrota' : 'Batalha sem vencedor'}</b>
              <button className="btn sm" onClick={() => goToWhere({ lon: r.where[0], lat: r.where[1] }, 60_000)}><Icon name="locate" />Ver</button>
              <button className="btn ghost sm" aria-label="Fechar" onClick={() => setResults((l) => l.filter((x) => x.id !== r.id))}><Icon name="close" /></button>
            </div>
            <div>Suas baixas: <b>{fmtInt(r.mine)}</b> · baixas do inimigo: <b>{fmtInt(r.theirs)}</b></div>
            {r.lost.length > 0 && <div className="bad">Destruída{r.lost.length > 1 ? 's' : ''}: {r.lost.join(', ')}</div>}
            {r.won === false && !r.lost.length && <div className="dim">Suas tropas recuaram.</div>}
          </div>
        ))}
      </div>
      {b && (
        <div className="native-battle-shade" data-testid="battle-prompt"><section className="native-battle-dialog" role="dialog" aria-modal="true" aria-label="Batalha">
          <h2>Batalha iniciada</h2>
          <div className="row gap8" style={{ alignItems: 'center' }}>
            <Flag id={me()} width={30} /><b>{countryName(me())}</b><span className="dim">contra</span>
            {enemyOf(b).map((c) => <span key={c} className="row gap4"><Flag id={c} width={30} /><b>{countryName(c)}</b></span>)}
          </div>
          <p>{b.attackerCountries.includes(me()) ? 'Suas tropas atacaram' : 'Suas tropas foram atacadas'}. Poder em combate: você {Math.round((100 * (b.attackerCountries.includes(me()) ? b.attackerStrength : b.defenderStrength)) / Math.max(1e-6, b.attackerStrength + b.defenderStrength))}%, inimigo {Math.round((100 * (b.attackerCountries.includes(me()) ? b.defenderStrength : b.attackerStrength)) / Math.max(1e-6, b.attackerStrength + b.defenderStrength))}%. O jogo está pausado.</p>
          <div className="row gap8 wrap">
            {desktop && <button className="btn primary" disabled={busy} data-testid="prompt-detailed" onClick={detailed}><Icon name="attack" />{busy ? 'Preparando…' : 'Batalha detalhada'}</button>}
            <button className={desktop ? 'btn' : 'btn primary'} disabled={busy} data-testid="prompt-auto" onClick={auto}>Resolver automaticamente</button>
            <button className="btn ghost" onClick={() => goToWhere({ battle: b.id }, 60_000)}><Icon name="locate" />Ver no mapa</button>
          </div>
          {err && <p className="bad">{err}</p>}
          {queue.length > 1 && <p className="dim">Mais {queue.length - 1} batalha{queue.length > 2 ? 's' : ''} aguardando.</p>}
          <label className="row gap4 dim"><input type="checkbox" checked={ask} onChange={(e) => { setAsk(e.target.checked); saveAsk(e.target.checked); if (!e.target.checked) setQueue([]); }} />Perguntar a cada batalha</label>
        </section></div>
      )}
      {needWar && (
        <div className="native-battle-shade"><section className="native-battle-dialog" role="dialog" aria-modal="true" aria-label="Fronteira fechada">
          <h2>Fronteira fechada</h2>
          <div className="row gap8"><Flag id={needWar} width={30} /><b>{countryName(needWar)}</b></div>
          <p>Suas tropas pararam na fronteira: você não está em guerra com {countryName(needWar)} nem tem acesso militar. Para entrar, é preciso declarar guerra.{stopped.current.length > 0 && ' Com a guerra declarada, elas seguem para o destino.'}</p>
          <div className="row gap8">
            <button className="btn danger" onClick={() => {
              const cb = selectWarDeclaration(game.ctx, me(), needWar).options[0]?.id;
              const r = dispatch(dipCommands.declareWar(me(), needWar, cb));
              if (!r.ok) return;
              for (const o of stopped.current) if (game.state.military.forms[o.f]) dispatch({ type: 'mil.move', country: me(), formations: [o.f], to: o.to, attack: o.attack });
              stopped.current = [];
              setNeedWar(null);
            }}>Declarar guerra a {countryName(needWar)}</button>
            <button className="btn" onClick={() => { stopped.current = []; setNeedWar(null); }}>Não</button>
          </div>
        </section></div>
      )}
    </>
  );
}

/** Red chip in the top bar: who the player is at war with (click: the country on the map). */
export function WarChip() {
  const enemies = useGame((g) => g.ctx.api.diplomacy.enemies(g.state.meta.playerCountryId));
  if (!enemies?.length) return <span className="stat m-hide dim" data-testid="war-chip">Em paz</span>;
  return (
    <span className="war-chip" data-testid="war-chip">
      <b>EM GUERRA</b>
      {enemies.slice(0, 5).map((c) => <button key={c} className="btn ghost sm" title={countryName(c)} onClick={() => goToWhere({ country: c }, 2_500_000)}><Flag id={c} width={22} /></button>)}
      {enemies.length > 5 && <span>+{enemies.length - 5}</span>}
    </span>
  );
}
