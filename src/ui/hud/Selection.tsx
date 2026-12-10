/** Globe → selection: clicks pick the contextual target; hover highlights the province; pick mode for placement. */
import { useEffect, useState } from 'react';
import { appHost } from '../../app/host';
import { onGlobe } from '../../render/globe/registry';
import { playSound } from '../../audio';
import { getInspector, useRegistry } from '../registry';
import { useUi, ui, type Selection } from '../store';
import { mode } from '../../render/units/common';
import { t } from '../i18n';

const POINT_KINDS = ['city', 'plant', 'airport', 'port'];

export function SelectionController() {
  const selection = useUi((s) => s.selection);
  const pick = useUi((s) => s.pickMode);
  // the placement cursor: what the place under the mouse allows (only while a pick has a preview)
  const [hint, setHint] = useState<{ x: number; y: number; ok: boolean; title: string; lines: string[] } | null>(null);
  useEffect(() => { if (!pick?.preview) setHint(null); }, [pick]);

  useEffect(() => {
    let offs: Array<() => void> = [];
    let lastHover: string | null = null;
    const un = onGlobe((g) => {
      offs.forEach((f) => f());
      offs = [];
      if (!g) return;
      let lastHint = 0;
      offs.push(g.on('hover', (e) => {
        if (e.pick.provinceId !== lastHover) { lastHover = e.pick.provinceId; g.highlightProvince(lastHover, 'hover'); }
        const pm = ui().pickMode;
        if (!pm?.preview) return;
        const now = performance.now();
        if (now - lastHint < 60) return;
        lastHint = now;
        if (!e.pick.lonLat) { setHint(null); return; }
        const r = pm.preview(e.pick.lonLat);
        setHint({ x: e.x, y: e.y, ...r });
      }));
      offs.push(g.on('click', (e) => {
        const game = appHost.getState().game;
        if (!game || ui().screen !== 'game') return;
        const p = e.pick;
        const pm = ui().pickMode;
        if (pm) {
          // answered after this click reaches every listener, so the units layer still sees the pick and leaves the selection alone
          if (p.lonLat) { const at = { lonLat: p.lonLat, province: p.provinceId, feature: p.feature }; setTimeout(() => { if (ui().pickMode !== pm) return; ui().setPick(null); pm.onPick(at); }, 0); }
          return;
        }
        playSound('ui_click');
        const me = game.state.meta.playerCountryId;
        const base = { province: p.provinceId, country: p.countryId, lonLat: p.lonLat };
        const f = p.feature;
        if (f && (POINT_KINDS.includes(f.kind) || getInspector(f.kind))) {
          ui().select({ ...base, kind: f.kind, id: f.id, index: f.index });
          return;
        }
        if (p.lonLat) {
          const st = game.ctx.api.economy.structureAt(p.lonLat[0], p.lonLat[1], 4);
          if (st) { ui().select({ ...base, kind: 'structure', id: st.id }); return; }
        }
        const prov = p.provinceId;
        const owner = prov ? game.state.world.owner[prov] ?? p.countryId : p.countryId;
        if (!prov && !owner) { ui().select(null); return; }
        if (owner && owner !== me) ui().select({ ...base, kind: 'country', country: owner, id: owner });
        else ui().select({ ...base, kind: 'province', id: prov ?? undefined });
      }));
    });
    return () => { un(); offs.forEach((f) => f()); };
  }, []);

  useEffect(() => { mode.picking = !!pick; }, [pick]);
  useEffect(() => onGlobe((g) => g?.highlightProvince(selection?.province ?? null, 'select')), [selection]);
  useEffect(() => () => onGlobe((g) => g?.highlightProvince(null, 'select'))(), []);
  return pick ? (
    <>
      <div className="banner pe" data-testid="pick-banner">{t(pick.labelKey)} <button className="btn sm" onClick={() => ui().setPick(null)}>{t('ui.cancel')}</button></div>
      {hint && (
        <div className="card" data-testid="place-hint" style={{ position: 'fixed', left: hint.x + 18, top: hint.y + 14, pointerEvents: 'none', zIndex: 60, maxWidth: 280, fontSize: 12, borderLeft: `4px solid ${hint.ok ? '#3fbf6f' : '#e5484d'}` }}>
          <b className={hint.ok ? 'good' : 'bad'}>{hint.title}</b>
          {hint.lines.map((l, i) => <div key={i} className="dim">{l}</div>)}
        </div>
      )}
    </>
  ) : null;
}

/** The right-hand inspector dock: renders the component registered for `selection.kind`. */
export function InspectorDock() {
  const sel = useUi((s) => s.selection);
  const inspectors = useRegistry((s) => s.inspectors);
  if (!sel) return null;
  const C = inspectors[sel.kind];
  if (!C) return null;
  return (
    <div className="inspector pe" data-testid={`inspector-${sel.kind}`}>
      <button className="btn ghost sm m-only insp-close" aria-label={t('ui.close')} data-testid="insp-close" onClick={() => ui().select(null)}>✕</button>
      <div className="win-body"><C sel={sel as Selection} /></div>
    </div>
  );
}
