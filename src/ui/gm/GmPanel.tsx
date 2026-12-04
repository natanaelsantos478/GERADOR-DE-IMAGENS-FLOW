import { useEffect, useState } from 'react';
import { t } from '../i18n';
import { Flag } from '../kit/Icon';
import { countryName, me, theWorld, useGame } from '../useGame';
import { checkOnline, createEvent, hearCountry, setAuto, useGm } from './master';

export function GmPanel() {
  const gm = useGm();
  const nbs = useGame((_g, ctx) => (theWorld().countryById.get(me())?.neighbors ?? []).filter((n) => ctx.api.worldDyn.isAlive(n)));
  const [who, setWho] = useState('');
  const target = who || nbs?.[0] || '';
  useEffect(() => { void checkOnline(); }, []);
  return (
    <div className="col" data-testid="gm-panel">
      <div className="row sp">
        <span className={gm.online ? 'good' : 'bad'}>{t(gm.online ? 'ui.gm.online' : gm.online === false ? 'ui.gm.offline' : 'ui.gm.checking')}</span>
        <button className="btn sm" onClick={() => void checkOnline()}>{t('ui.gm.check')}</button>
      </div>
      {gm.online === false && <div className="dim" style={{ fontSize: 12 }}>{t('ui.gm.howto')}</div>}
      <div className="row wrap gap4">
        <button className="btn" data-testid="gm-event" disabled={gm.busy || !gm.online} onClick={() => void createEvent()}>{t('ui.gm.event')}</button>
        <label className="row gap4"><input type="checkbox" checked={gm.auto} onChange={(e) => setAuto(e.target.checked)} />{t('ui.gm.auto')}</label>
      </div>
      {gm.last && <div className="card col gap4" data-testid="gm-last"><span className="row gap4"><Flag id={gm.last.country} width={20} /><b>{gm.last.title}</b></span><span>{gm.last.desc}</span></div>}
      {!!target && (
        <div className="row gap4">
          <select className="select grow" value={target} onChange={(e) => setWho(e.target.value)}>
            {(nbs ?? []).map((n) => <option key={n} value={n}>{countryName(n)}</option>)}
          </select>
          <button className="btn" data-testid="gm-hear" disabled={gm.busy || !gm.online} onClick={() => void hearCountry(target)}>{t('ui.gm.hear')}</button>
        </div>
      )}
      {gm.speech && <div className="card col gap4" data-testid="gm-speech"><span className="row gap4"><Flag id={gm.speech.country} width={20} /><b>{countryName(gm.speech.country)}</b><span className="dim">{gm.speech.action}</span></span><span>“{gm.speech.line}”</span></div>}
      {gm.busy && <div className="dim">{t('ui.gm.busy')}</div>}
      {gm.error && <div className="bad">{gm.error}</div>}
    </div>
  );
}
