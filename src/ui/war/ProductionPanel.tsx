import { useState } from 'react';
import type { Cost } from '../../core/contracts';
import { FOOT_DUTY, MARCH_DUTY, milCmd, productionInfo, productionQueue, unitCatalog, type ProdTarget } from '../../sim/military';
import { countrySummary } from '../../sim/economy';
import { TECHS } from '../../sim/research';
import { fmtCompact, fmtDec, fmtInt, fmtMoney, fmtPct } from '../fmt';
import { t } from '../i18n';
import { Progress, Tabs, Toggle } from '../kit/controls';
import { Icon } from '../kit/Icon';
import { Tip, TipLines } from '../kit/Tooltip';
import { dispatch, me, theWorld, useGame } from '../useGame';

const DOMAINS = ['land', 'air', 'naval', 'missile'] as const;
type Dom = (typeof DOMAINS)[number];
const techFor = (unit: string) => TECHS.find((x) => x.unlocks.includes(`unit.${unit}`));

export function costText(c: Cost, times = 1): string {
  return Object.entries(c).filter(([, v]) => v).map(([k, v]) => (k === 'money' ? fmtMoney(v! * times) : `${fmtInt(v! * times)} ${t(`eco.res.${k}`)}`)).join(' · ');
}
/** Speed a unit really keeps over a day on the move (men and vehicles do not march around the clock). */
const marchSpeed = (u: { road: number; sea: number; fly: number }) => (u.road > 0 ? u.road * (u.road <= 12 ? FOOT_DUTY : MARCH_DUTY) : u.sea || u.fly);

/** Destinations offered for a domain: stay at the line, a base of the right kind, or an own formation to reinforce. */
function useDestinations(dom: Dom) {
  return useGame((_g, ctx) => {
    if (dom === 'missile') return [];
    const w = theWorld(), c = me(), ctl = ctx.state.world.controller;
    const mine = (pid: string | null) => !pid || (ctl[pid] ?? c) === c;
    const out: { key: string; label: string; to: ProdTarget }[] = [];
    if (dom === 'land') {
      for (const i of (w.citiesByCountry.get(c) ?? []).filter((i) => mine(w.cities[i].provinceId)).sort((a, b) => w.cities[b].pop - w.cities[a].pop).slice(0, 25))
        out.push({ key: `city:${i}`, label: w.cities[i].name, to: { kind: 'city', index: i } });
    } else {
      const kind = dom === 'air' ? 'airport' : 'port';
      const list = dom === 'air' ? w.airports : w.ports;
      for (const i of ((dom === 'air' ? w.airportsByCountry : w.portsByCountry).get(c) ?? []).filter((i) => mine(list[i].provinceId)).slice(0, 25))
        out.push({ key: `${kind}:${i}`, label: list[i].name, to: { kind, index: i } });
    }
    for (const f of ctx.api.military.formations({ country: c, domain: dom }).slice(0, 40))
      out.push({ key: `formation:${f.id}`, label: t('ui.prod.destReinforce', { name: f.name }), to: { kind: 'formation', id: f.id } });
    return out;
  }) ?? [];
}

export function ProductionPanel() {
  const [dom, setDom] = useState<Dom>('land');
  const [qty, setQty] = useState(1);
  const [site, setSite] = useState('');
  const [dest, setDest] = useState('');
  const d = useGame((g, ctx) => ({
    cat: unitCatalog(ctx, me()).map((u) => ({ u, afford: ctx.api.economy.canAfford(me(), u.cost), researched: u.available })),
    queue: productionQueue(ctx, me()), auto: g.state.meta.automation['mil.production'] === true,
    man: countrySummary(ctx, me())?.manpower ?? 0,
    info: productionInfo(ctx, me()),
  }));
  const dests = useDestinations(dom);
  if (!d) return null;
  const rows = d.cat.filter((r) => r.u.domain === dom);
  const working = d.info.sites.filter((s) => s.ok);
  // a single unit gets at most one line's share of the industry
  const perLine = d.info.industry / Math.max(1, Math.min(working.length, Math.max(1, d.queue.length + 1)));
  const to = dests.find((x) => x.key === dest)?.to ?? null;
  const order = (id: string) => dispatch(milCmd.produce(me(), id as never, qty, undefined, { site: site || null, to }));
  return (
    <div className="col" data-testid="production-panel">
      <div className="row sp">
        <Tip tip={<TipLines title={t('ui.prod.lines')} lines={d.info.sites.map((s) => [`${t(`ui.prod.line.${s.kind}`)} · ${s.name}`, s.ok ? t('ui.prod.lineOk') : t('ui.prod.lineStopped'), s.ok ? 'good' : 'bad'])} />}>
          <span><Icon name="mil_factory" /> {t('ui.prod.industry', { pts: fmtDec(d.info.industry, 1), n: working.length })}</span>
        </Tip>
        <span className="dim"><Icon name="manpower" /> {fmtCompact(d.man)}</span>
      </div>
      <div className="dim" style={{ fontSize: 11.5 }}>{t('ui.prod.industryHelp')}</div>

      <div className="row sp"><b>{t('ui.prod.queue')} ({d.queue.length})</b></div>
      {!d.queue.length && <div className="dim">{t('ui.prod.emptyQueue')}</div>}
      {d.queue.map((q) => (
        <div key={q.id} className="card row" data-testid="queue-item">
          <div className="grow">
            <div className="row sp"><b>{q.qty}× {t(`mil.unit.${q.t}`)}</b>
              <span className={q.why ? 'warn' : 'dim'} style={{ fontSize: 12 }}>
                {q.why ? t(`ui.prod.why.${q.why}`) : q.left > 0 ? `${fmtPct(q.progress)} · ${t('ui.prod.eta', { d: q.etaDays })}` : `${t('ui.prod.waiting')} · ${t('ui.prod.eta', { d: q.etaDays })}`}
              </span>
            </div>
            {q.siteName && <div className="dim" style={{ fontSize: 11.5 }}>{t('ui.prod.at', { name: q.siteName })}</div>}
            <Progress value={q.progress} />
          </div>
          <button className="btn sm" onClick={() => dispatch(milCmd.cancelProduction(me(), q.id))}>{t('ui.prod.cancel')}</button>
        </div>
      ))}
      <Toggle on={d.auto} onChange={(v) => dispatch({ type: 'game.setAutomation', country: me(), key: 'mil.production', value: v } as never)} label={<span title={t('ui.autoHelp.mil.production')}>{t('ui.auto.mil.production')}</span>} />

      <div className="sect-title">{t('ui.prod.catalog')}</div>
      <Tabs value={dom} onChange={(v: Dom) => { setDom(v); setDest(''); }} tabs={DOMAINS.map((x) => [x, t(`ui.mil.domain.${x}`)])} />
      <div className="col" style={{ gap: 4 }}>
        <label className="row gap4" style={{ fontSize: 12 }}><span className="dim" style={{ width: 70 }}>{t('ui.prod.site')}</span>
          <select className="select grow" value={site} onChange={(e) => setSite(e.target.value)} data-testid="prod-site">
            <option value="">{t('ui.prod.siteAuto')}</option>
            {working.map((s) => <option key={s.key} value={s.key}>{t(`ui.prod.line.${s.kind}`)} · {s.name}</option>)}
          </select>
        </label>
        {dom !== 'missile' && (
          <label className="row gap4" style={{ fontSize: 12 }}><span className="dim" style={{ width: 70 }}>{t('ui.prod.dest')}</span>
            <select className="select grow" value={dest} onChange={(e) => setDest(e.target.value)} data-testid="prod-dest">
              <option value="">{t(dom === 'land' ? 'ui.prod.destStay' : 'ui.prod.destNearest')}</option>
              {dests.map((x) => <option key={x.key} value={x.key}>{x.label}</option>)}
            </select>
          </label>
        )}
        <label className="row gap4" style={{ fontSize: 12 }}><span className="dim" style={{ width: 70 }}>{t('ui.prod.qty')}</span>
          <input className="input" type="number" min={1} max={20} value={qty} style={{ width: 56 }} onChange={(e) => setQty(Math.max(1, Math.min(20, Number(e.target.value) || 1)))} />
        </label>
      </div>
      <table className="tbl"><tbody>
        {rows.map(({ u, afford, researched }) => {
          const tech = techFor(u.id);
          const block = !researched ? t('ui.prod.needsTech', { tech: tech ? t(`tech.${tech.id}`) : '—' }) : !afford ? t('ui.prod.noResources') : null;
          return (
            <tr key={u.id} data-testid={`unit-${u.id}`}>
              <td><Tip tip={<TipLines title={t(`mil.unit.${u.id}`)} lines={[[t('ui.prod.men'), fmtInt(u.men)], [t('ui.prod.range'), `${fmtInt(u.range)} km`], [t('ui.prod.speed'), `${fmtInt(marchSpeed(u))} km/h`], [t('ui.prod.upkeep'), fmtMoney(u.upkeep)], ...(u.cap ? [[t('ui.prod.cap'), String(u.cap)] as [string, string]] : [])]} />}><span><Icon name={u.iconId} /> {t(`mil.unit.${u.id}`)}</span></Tip></td>
              <td className="dim" style={{ fontSize: 11.5 }}>{costText(u.cost, qty)}<br />{t('ui.prod.perUnit', { d: fmtDec(u.pts / Math.max(0.1, perLine), 0) })}</td>
              <td className="r" style={{ width: 150 }}>
                {block ? <span className="dim" style={{ fontSize: 11.5, whiteSpace: 'normal' }}>{block}</span>
                  : <button className="btn sm primary" data-testid={`produce-${u.id}`} onClick={() => order(u.id)}>{t('ui.prod.produce')} ×{qty}</button>}
              </td>
            </tr>
          );
        })}
      </tbody></table>
    </div>
  );
}
