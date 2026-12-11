/** Supplies at a glance: food, fuel, power, jobs, industry inputs. Each card says how long it lasts, whether it is
 * rising or falling, and the one or two things that fix it (buy, sell the surplus, build). */
import type { StockResource } from '../../core/contracts';
import { countryCauses, countrySummary, trade } from '../../sim/economy';
import { fmtCompact, fmtDec, fmtInt, fmtMoney } from '../fmt';
import { t } from '../i18n';
import { Icon } from '../kit/Icon';
import { ui } from '../store';
import { dispatch, me, useGame } from '../useGame';
import { AutoToggle, resIcon } from './common';

/** What matters most first; the rest after. */
const ORDER: StockResource[] = ['food', 'oil', 'munitions', 'consumerGoods', 'steel', 'electronics', 'uranium', 'rareEarth'];
/** Where a shortage is fixed by building. */
const BUILD_FOR: Partial<Record<StockResource, string>> = { food: 'farm', oil: 'refinery', steel: 'mine', consumerGoods: 'civilFactory', electronics: 'civilFactory', munitions: 'militaryFactory' };

type Level = 'ok' | 'warn' | 'bad';
const levelOf = (days: number, net: number): Level => (days < 15 ? 'bad' : days < 45 || (net < 0 && days < 120) ? 'warn' : 'ok');

function Meter({ prod, cons }: { prod: number; cons: number }) {
  const top = Math.max(prod, cons, 1e-9);
  return (
    <div className="supply-meter" title={`${fmtDec(prod, 1)} / ${fmtDec(cons, 1)}`}>
      <div className="supply-meter-row"><span>{t('ui.sup.made')}</span><i style={{ width: `${(prod / top) * 100}%` }} className="m-prod" /></div>
      <div className="supply-meter-row"><span>{t('ui.sup.used')}</span><i style={{ width: `${(cons / top) * 100}%` }} className="m-cons" /></div>
    </div>
  );
}

export function SuppliesPanel() {
  const d = useGame((_g, ctx) => {
    const s = countrySummary(ctx, me());
    if (!s) return null;
    const jobs = countryCauses(ctx, me()).find((c) => c.key === 'eco.cause.jobs')?.value ?? 0;
    return { s, jobs };
  });
  if (!d) return null;
  const { s } = d;
  const rows = ORDER.map((r) => s.stocks.find((x) => x.res === r)).filter((x): x is NonNullable<typeof x> => !!x && (x.consPerDay > 0.01 || x.prodPerDay > 0.01 || x.stock > 1));
  const power = s.energy.ratio;
  const openBuild = () => ui().openWin('construction');
  return (
    <div className="col supplies" data-testid="supplies-panel">
      <div className="supply-grid">
        {/* power and jobs first: they reach every city */}
        <div className={`supply-card lvl-${power >= 1 ? 'ok' : power >= 0.95 ? 'warn' : 'bad'}`}>
          <div className="supply-head"><Icon name="energy" /><b>{t('ui.sup.power')}</b><span className="supply-big">{fmtInt(power * 100)}%</span></div>
          <Meter prod={s.energy.supplyMw} cons={s.energy.demandMw} />
          <div className="supply-foot dim">{t('ui.sup.powerLine', { s: fmtCompact(s.energy.supplyMw), d: fmtCompact(s.energy.demandMw) })}</div>
          {power < 1 && <div className="supply-acts"><button className="btn sm primary" onClick={() => ui().openWin('energy')}>{t('ui.sup.fixPower')}</button><button className="btn sm" onClick={openBuild}>{t('ui.sup.build')}</button></div>}
        </div>
        <div className={`supply-card lvl-${d.jobs >= 0 ? 'ok' : d.jobs > -3 ? 'warn' : 'bad'}`}>
          <div className="supply-head"><Icon name="population" /><b>{t('ui.sup.jobs')}</b><span className="supply-big">{d.jobs >= 0 ? '+' : ''}{fmtDec(d.jobs, 1)}</span></div>
          <div className="supply-foot dim">{t(d.jobs >= 0 ? 'ui.sup.jobsOk' : 'ui.sup.jobsBad')}</div>
          {d.jobs < 0 && <div className="supply-acts"><button className="btn sm primary" onClick={openBuild}>{t('ui.sup.buildJobs')}</button><button className="btn sm" onClick={() => ui().openWin('budget')}>{t('ui.sup.taxes')}</button></div>}
        </div>
        {rows.map((r) => {
          const net = r.prodPerDay - r.consPerDay;
          const days = r.consPerDay > 0 ? r.stock / r.consPerDay : 999;
          const lvl = r.unmet > 0.01 ? 'bad' : levelOf(days, net);
          const res = r.res as StockResource;
          const surplus = days > 150 && net > 0;
          return (
            <div key={r.res} className={`supply-card lvl-${lvl}`} data-testid={`supply-${r.res}`}>
              <div className="supply-head"><Icon name={resIcon(r.res)} /><b>{t(`eco.res.${r.res}`)}</b>
                <span className="supply-big">{days >= 999 ? '∞' : t('ui.sup.days', { d: fmtInt(days) })}</span></div>
              <Meter prod={r.prodPerDay} cons={r.consPerDay} />
              <div className="supply-foot">
                <span className={net >= 0 ? 'good' : 'bad'}>{net >= 0 ? '▲' : '▼'} {fmtDec(Math.abs(net), 1)}/{t('ui.sup.day')}</span>
                <span className="dim">{t('ui.sup.stock', { n: fmtCompact(r.stock) })}</span>
              </div>
              {r.unmet > 0.01 && <div className="bad" style={{ fontSize: 11.5 }}>{t('ui.sup.short', { n: fmtDec(r.unmet, 1) })}</div>}
              <div className="supply-acts">
                {r.consPerDay > 0 && ((net < 0 && days < 60) || days < 20 || r.unmet > 0.01) && <button className="btn sm primary" data-testid={`sup-buy-${r.res}`} onClick={() => dispatch(trade(me(), res, Math.ceil(r.consPerDay * 30)))}>{t('ui.sup.buy30', { cost: fmtMoney(r.consPerDay * 30 * r.price * 1.08) })}</button>}
                {surplus && <button className="btn sm" onClick={() => dispatch(trade(me(), res, -Math.floor(r.stock - r.consPerDay * 120)))}>{t('ui.sup.sellSurplus')}</button>}
                {net < 0 && BUILD_FOR[res] && <button className="btn sm" onClick={openBuild}>{t(`ui.sup.buildFor.${BUILD_FOR[res]}`)}</button>}
              </div>
            </div>
          );
        })}
      </div>
      <AutoToggle k="eco.trade" />
      <div className="dim" style={{ fontSize: 11.5 }}>{t('ui.sup.help')}</div>
    </div>
  );
}
