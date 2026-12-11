import { useState } from 'react';
import { countrySummary, countryCauses, ledgerOf } from '../../sim/economy';
import { playSound } from '../../audio';
import { useAppHost } from '../../app/host';
import { clamp, fmtDate, fmtDec, fmtInt, fmtCompact, fmtMoney, fmtMw, fmtPct, fmtSigned, levelClass } from '../fmt';
import { goToWhere } from '../goto';
import { t } from '../i18n';
import { Flag, Icon } from '../kit/Icon';
import { Tip, TipLines } from '../kit/Tooltip';
import { useUi } from '../store';
import { dispatch, me, useGame } from '../useGame';
import type { Speed } from '../../core/contracts';
import { WarChip } from '../war/WarAlerts';

function causeLines(list: Array<{ key: string; value: number }>): Array<[string, string, string]> {
  return [...list].sort((a, b) => Math.abs(b.value) - Math.abs(a.value)).slice(0, 6).map((c) => [t(c.key), fmtSigned(c.value, (x) => fmtDec(x, 1)), c.value >= 0 ? 'good' : 'bad']);
}

export function TopBar() {
  const world = useAppHost((s) => s.world)!;
  const d = useGame((g, ctx) => {
    const c = g.state.meta.playerCountryId;
    const s = countrySummary(ctx, c);
    return {
      // a copy: the clock object is changed in place, so passing it as is made the bar miss speed / pause changes
      c, s, time: { ...g.state.time },
      ledger: ledgerOf(ctx, c).sort((a, b) => Math.abs(b.amount) - Math.abs(a.amount)).slice(0, 6),
      causes: countryCauses(ctx, c),
    };
  });
  const [more, setMore] = useState(false);
  if (!d?.s) return null;
  const { s, time } = d;
  const country = world.countryById.get(d.c)!;
  const setSpeed = (sp: Speed) => { playSound('ui_click'); dispatch({ type: 'game.setSpeed', country: me(), speed: sp }); if (time.paused) dispatch({ type: 'game.resume', country: me() }); };
  const energyTone = s.energy.ratio >= 0.99 ? 'good' : s.energy.ratio >= 0.9 ? 'warn' : 'bad';
  return (
    <div className="topbar pe" data-testid="topbar">
      <Tip tip={t('ui.top.gotoCapital')}>
        <button className="tb-emblem m-hide" onClick={() => goToWhere({ country: d.c }, 2_500_000)}>
          <Flag id={d.c} width={40} />
          <span className="tb-emblem-text"><b>{country.namePt}</b><span className="tb-sub">{t('ui.top.command')}</span></span>
        </button>
      </Tip>
      <WarChip />
      {/* the clock module: local time of the capital over the speed controls */}
      <div className="tb-clock">
      <span className="tb-date" data-testid="game-date" title={`Hora local de ${country.capital.name}`}>{fmtDate(time.hours + Math.round(country.capital.lon / 15), true)}</span>
      <div className="speedbar m-hide">
        <Tip tip={`${t('ui.top.pause')} (Espaço)`}>
          <button className={`btn sm ${time.paused ? 'on' : ''}`} data-testid="btn-pause" onClick={() => dispatch({ type: 'game.togglePause', country: me() })}><Icon name={time.paused ? 'play' : 'pause'} /></button>
        </Tip>
        {[1, 2, 3, 4, 5].map((n) => (
          <Tip key={n} tip={`${t('ui.top.speed', { n })} — ${t(`ui.top.rate.${n}`)} (${n})`}>
            <button className={`btn sm ${!time.paused && time.speed === n ? 'on' : ''}`} data-testid={`btn-speed-${n}`} onClick={() => setSpeed(n as Speed)}><Icon name={`speed_${n}`} /></button>
          </Tip>
        ))}
      </div>
      <span className="m-only speedbar">
        <button className={`btn sm ${time.paused ? 'on' : ''}`} data-testid="btn-pause-m" aria-label={t('ui.top.pause')} onClick={() => dispatch({ type: 'game.togglePause', country: me() })}><Icon name={time.paused ? 'play' : 'pause'} /></button>
        <button className="btn sm mono" data-testid="btn-speed-cycle" aria-label={t('ui.top.speed', { n: time.speed })} onClick={() => setSpeed((time.speed % 5 + 1) as Speed)}>{'×' + time.speed}</button>
      </span>
      </div>
      <div className="tb-gauges">
      <Tip tip={<TipLines title={t('ui.top.money')} lines={[[t('ui.top.treasury'), fmtMoney(s.treasury)], [t('ui.top.balance'), fmtMoney(s.balance, true), s.balance >= 0 ? 'good' : 'bad'], [t('ui.top.debt'), fmtMoney(s.debt)], ...d.ledger.map((l) => [t(l.key), fmtMoney(l.amount, true), l.amount >= 0 ? 'good' : 'bad'] as [string, string, string])]} />}>
        <span className="stat gauge" data-testid="stat-money"><span className="g-label"><Icon name="money" />{t('ui.top.treasury')}</span><span className="g-val"><b>{fmtMoney(s.treasury)}</b><span className={`m-hide g-delta ${s.balance >= 0 ? 'good' : 'bad'}`}>{fmtMoney(s.balance, true)}{t('ui.perMonth')}</span></span></span>
      </Tip>
      <Tip tip={<TipLines title={t('ui.top.energy')} lines={[[t('ui.top.supply'), fmtMw(s.energy.supplyMw)], [t('ui.top.demand'), fmtMw(s.energy.demandMw)], [t('ui.top.coverage'), fmtPct(s.energy.ratio), energyTone]]} />}>
        <span className="stat gauge m-hide"><span className="g-label"><Icon name="energy" />{t('ui.top.energy')}</span><span className="g-val"><b className={energyTone}>{fmtMw(s.energy.supplyMw)}</b><span className="dim g-delta">/ {fmtMw(s.energy.demandMw)}</span></span><i className={`g-bar ${energyTone}`} style={{ width: `${Math.min(100, s.energy.ratio * 100)}%` }} /></span>
      </Tip>
      <Tip tip={<TipLines title={t('ui.top.stability')} lines={causeLines(d.causes)} />}>
        <span className="stat gauge m-hide"><span className="g-label"><Icon name="stability" />{t('ui.top.stability')}</span><span className="g-val"><b className={levelClass(s.stability)}>{fmtInt(clamp(s.stability, 0, 100))}</b></span><i className={`g-bar ${levelClass(s.stability)}`} style={{ width: `${clamp(s.stability, 0, 100)}%` }} /></span>
      </Tip>
      <Tip tip={<TipLines title={t('ui.top.approval')} lines={causeLines(d.causes)} />}>
        <span className="stat gauge m-hide"><span className="g-label"><Icon name="approval" />{t('ui.top.approvalShort')}</span><span className="g-val"><b className={levelClass(s.approval)}>{fmtInt(clamp(s.approval, 0, 100))}%</b></span><i className={`g-bar ${levelClass(s.approval)}`} style={{ width: `${clamp(s.approval, 0, 100)}%` }} /></span>
      </Tip>
      <Tip tip={t('ui.top.manpowerTip')}>
        <span className="stat gauge m-hide"><span className="g-label"><Icon name="manpower" />{t('ui.top.manpower')}</span><span className="g-val"><b>{fmtCompact(s.manpower)}</b></span></span>
      </Tip>
      </div>
      <div className="grow" />
      <button className={`btn ghost m-only ${more ? 'on' : ''}`} data-testid="btn-more" aria-label={t('ui.mobile.more')} onClick={() => setMore(!more)}>⋯</button>
      <Tip tip={`${t('ui.menu.pause')} (Esc)`}>
        <button className="btn ghost" data-testid="btn-saves" title={t('ui.menu.saveLoad')} aria-label={t('ui.menu.saveLoad')} onClick={() => useUi.getState().setSaveDialog(true)}><Icon name="save" /></button>
        <button className="btn ghost" data-testid="btn-menu" aria-label={t('ui.menu.pause')} onClick={() => useUi.getState().setPauseMenu(true)}><Icon name="settings" /></button>
      </Tip>
      {more && (
        <div className="topdrawer pe m-only" data-testid="topdrawer">
          <span className="stat"><Icon name="energy" /><b className={energyTone}>{fmtMw(s.energy.supplyMw)}</b><span className="dim">/ {fmtMw(s.energy.demandMw)}</span></span>
          <span className="stat"><Icon name="manpower" /><b>{fmtCompact(s.manpower)}</b></span>
          <span className="stat"><Icon name="stability" /><b className={levelClass(s.stability)}>{fmtInt(clamp(s.stability, 0, 100))}</b></span>
          <span className="stat"><Icon name="approval" /><b className={levelClass(s.approval)}>{fmtInt(clamp(s.approval, 0, 100))}%</b></span>
          <span className="stat"><Flag id={d.c} width={22} /><b>{country.namePt}</b></span>
          <span className={`stat ${s.balance >= 0 ? 'good' : 'bad'}`}>{fmtMoney(s.balance, true)}{t('ui.perMonth')}</span>
          <div className="row" style={{ width: '100%' }}>
            {[1, 2, 3, 4, 5].map((n) => (
              <button key={n} className={`btn grow ${!time.paused && time.speed === n ? 'on' : ''}`} onClick={() => setSpeed(n as Speed)}><Icon name={`speed_${n}`} /></button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
