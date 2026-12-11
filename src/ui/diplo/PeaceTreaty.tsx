/** End-of-war treaty editor: every term of the peace, negotiated during the war or dictated after a capitulation. */
import { useState } from 'react';
import { dipCommands, PEACE_EXTRAS, scoreNeeded, selectPeaceChance, WHITE_TERMS, type PeaceExtra, type PeaceTerms } from '../../sim/diplomacy';
import { fmtPct } from '../fmt';
import { t } from '../i18n';
import { Icon } from '../kit/Icon';
import { dispatch, me, useGame } from '../useGame';

type Choice = Exclude<keyof PeaceTerms, 'extra'>;
const CHOICES: { [K in Choice]: readonly PeaceTerms[K][] } = {
  land: ['return', 'keep', 'all'],
  troops: ['withdraw', 'stay', 'permanent'],
  gov: ['keep', 'regime', 'puppet', 'purge'],
  prisoners: ['return', 'keep', 'execute', 'mass'],
};
/** Options that are war crimes or close to it: shown in red with what they cost. */
const GRAVE = new Set(['gov.purge', 'prisoners.execute', 'prisoners.mass']);

/** `war` + `score`: a proposal the enemy leader may refuse; `conference`: terms imposed on a capitulated enemy. */
export function PeaceTreaty({ war, score, conference, onDone }: { war?: string; score?: number; conference?: number; onDone?(): void }) {
  const [terms, setTerms] = useState<PeaceTerms>({ ...WHITE_TERMS, extra: [] });
  const ev = useGame((_g, ctx) => (war ? selectPeaceChance(ctx, me(), war, terms) : null));
  const need = scoreNeeded(terms);
  const imposed = !!ev?.imposed;
  const short = war !== undefined && !imposed && (score ?? 0) < need;
  const set = <K extends Choice>(k: K, v: PeaceTerms[K]) => setTerms((p) => ({ ...p, [k]: v }));
  const toggle = (x: PeaceExtra) => setTerms((p) => ({ ...p, extra: p.extra.includes(x) ? p.extra.filter((y) => y !== x) : [...p.extra, x] }));
  const send = () => {
    const r = conference !== undefined ? dispatch(dipCommands.peaceTerms(me(), conference, terms)) : dispatch(dipCommands.proposePeace(me(), war!, terms));
    if (r.ok) onDone?.();
  };
  return (
    <div className="col gap4" data-testid="peace-treaty">
      {(Object.keys(CHOICES) as Choice[]).map((k) => (
        <div key={k} className="col" style={{ gap: 2 }}>
          <span className="dim" style={{ fontSize: 12 }}>{t(`ui.peace.${k}`)}</span>
          <select className="select" value={terms[k]} data-testid={`peace-${k}`} onChange={(e) => set(k, e.target.value as never)}>
            {CHOICES[k].map((v) => <option key={v} value={v}>{t(`ui.peace.${k}.${v}`)}</option>)}
          </select>
          {GRAVE.has(`${k}.${terms[k]}`) && <span className="bad" style={{ fontSize: 11.5 }}>{t(`ui.peace.warn.${k}.${terms[k]}`)}</span>}
        </div>
      ))}
      <span className="dim" style={{ fontSize: 12 }}>{t('ui.peace.extra')}</span>
      <div className="col" style={{ gap: 2 }}>
        {PEACE_EXTRAS.map((x) => (
          <label key={x} className="row gap4" style={{ fontSize: 12.5 }}>
            <input type="checkbox" checked={terms.extra.includes(x)} onChange={() => toggle(x)} />{t(`ui.peace.extra.${x}`)}
          </label>
        ))}
      </div>
      {imposed && <div className="good" style={{ fontSize: 12 }}>{t('ui.peace.dominant')}</div>}
      {war !== undefined && !imposed && (
        <div className="row sp" style={{ fontSize: 12 }}>
          <span className={short ? 'bad' : 'dim'}>{t('ui.peace.need', { need, score: Math.round(score ?? 0) })}</span>
          {ev && <span>{t('ui.peace.chance')} <b className={ev.chance >= 0.6 ? 'good' : ev.chance >= 0.3 ? 'warn' : 'bad'}>{fmtPct(ev.chance)}</b></span>}
        </div>
      )}
      <button className="btn sm primary" data-testid="peace-send" disabled={short} onClick={send}>
        <Icon name="peace" />{t(conference !== undefined || imposed ? 'ui.peace.impose' : 'ui.peace.propose')}
      </button>
    </div>
  );
}
