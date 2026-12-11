import { useEffect, useState } from 'react';
import type { Legend } from '../../render/globe';
import { getGlobe, onGlobe } from '../../render/globe/registry';
import { playSound } from '../../audio';
import { hasText, t } from '../i18n';
import { Icon } from '../kit/Icon';
import { resetView } from '../goto';
import { LAYERS } from '../menu/Settings';
import { useSettings } from '../settings';

type ModeInfo = { id: string; label: string; labelKey?: string; available: boolean; legend: Legend | null };
const tr = (key: string | undefined, fallback: string) => (key && hasText(key) ? t(key) : fallback);

export function MapControls() {
  const [modes, setModes] = useState<ModeInfo[]>([]);
  const [cur, setCur] = useState('');
  const [open, setOpen] = useState(false);
  const [lost, setLost] = useState(false);
  const layers = useSettings((s) => s.layers);
  // lost in space (tilted away or too far): the globe is not under the middle of the screen
  useEffect(() => {
    let n = 0;
    const id = setInterval(() => {
      n = getGlobe()?.isLost() ? n + 1 : 0;
      setLost(n >= 2);
    }, 600);
    return () => clearInterval(id);
  }, []);
  useEffect(() => {
    let off: (() => void) | undefined;
    let timer: ReturnType<typeof setInterval> | undefined;
    const un = onGlobe((g) => {
      off?.();
      clearInterval(timer);
      if (!g) return;
      const sync = () => { setModes(g.mapModes()); setCur(g.currentMapMode()); };
      sync();
      off = g.onMapModeChange(sync);
      timer = setInterval(sync, 1500); // availability/legend of dynamic modes
    });
    return () => { un(); off?.(); clearInterval(timer); };
  }, []);
  const mode = modes.find((m) => m.id === cur);
  const g = getGlobe();
  return (
    <>
      <div className="row pe" style={{ justifyContent: 'flex-end' }}>
        <select className="select grow" data-testid="mapmode" value={cur} onChange={(e) => { playSound('ui_click'); g?.setMapMode(e.target.value); setCur(e.target.value); }}>
          {modes.map((m) => <option key={m.id} value={m.id} disabled={!m.available}>{tr(m.labelKey, m.label)}</option>)}
        </select>
        <button className="btn" data-testid="btn-reset-view" title={t('ui.resetViewHelp')} onClick={() => { playSound('ui_click'); resetView(); }}><Icon name="locate" />{t('ui.resetView')}</button>
        <button className={`btn ${open ? 'on' : ''}`} data-testid="btn-layers" onClick={() => setOpen(!open)}><Icon name="road" />{t('ui.layers')}</button>
      </div>
      {lost && (
        <div className="lost-view pe" data-testid="lost-view">
          <div>{t('ui.lostView')}</div>
          <button className="btn primary" onClick={() => { playSound('ui_click'); resetView(); }}><Icon name="locate" />{t('ui.lostViewBtn')}</button>
        </div>
      )}
      {open && (
        <div className="legend pe col gap4" data-testid="layers-pop">
          {LAYERS.map((id) => (
            <label key={id} className="row" style={{ cursor: 'pointer' }}>
              <input type="checkbox" style={{ accentColor: 'var(--accent)' }} checked={layers[id] ?? g?.isLayerVisible(id) ?? true} onChange={(e) => { g?.setLayerVisible(id, e.target.checked); useSettings.getState().set({ layers: { ...layers, [id]: e.target.checked } }); }} />
              {t(`ui.layer.${id}`)}
            </label>
          ))}
        </div>
      )}
      {mode?.legend && mode.legend.items.length > 0 && (
        <div className="legend legend-fix pe" style={{ position: 'fixed', right: 12, bottom: 166 }} data-testid="legend">
          <b>{tr(mode.legend.titleKey, mode.legend.title)}</b>
          {mode.legend.items.map((it, i) => <div key={i}><i style={{ background: it.color }} />{tr(it.labelKey, it.label)}</div>)}
        </div>
      )}
    </>
  );
}
