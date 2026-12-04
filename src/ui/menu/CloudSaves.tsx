/** Cloud section of the save/load dialog: e-mail sign-in and the three slots. */
import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { CLOUD_SLOTS, CloudError, listCloud, session, signIn, signOut, signUp, type CloudSlot } from '../../app/cloud';
import { useAppHost } from '../../app/host';
import { fmtDate, fmtInt } from '../fmt';
import { t } from '../i18n';
import { Flag } from '../kit/Icon';
import { loadCloudSlot, saveCloudSlot } from './saveOps';

const KNOWN: Record<string, string> = {
  invalid_credentials: 'ui.cloud.errLogin', email_not_confirmed: 'ui.cloud.errConfirm', weak_password: 'ui.cloud.errWeak',
  over_email_send_rate_limit: 'ui.cloud.errRate', email_address_not_authorized: 'ui.cloud.errMail', user_already_exists: 'ui.cloud.errExists',
};
function explain(e: unknown): string {
  if (e instanceof CloudError && KNOWN[e.code]) return t(KNOWN[e.code]!);
  if (e instanceof TypeError) return t('ui.cloud.errNet');
  return e instanceof Error ? e.message : String(e);
}

export function CloudSaves({ inGame, onClose }: { inGame: boolean; onClose(): void }) {
  const world = useAppHost((s) => s.world);
  const [user, setUser] = useState(session);
  const [list, setList] = useState<CloudSlot[]>([]);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState('');

  const run = useCallback(async (work: () => Promise<void>) => {
    setBusy(true);
    setMsg('');
    try { await work(); } catch (e) { setMsg(explain(e)); }
    setUser(session());
    setBusy(false);
  }, []);
  const refresh = useCallback(() => run(async () => setList(await listCloud())), [run]);
  useEffect(() => { if (session()) void refresh(); }, [refresh]);

  const enter = (e: FormEvent) => {
    e.preventDefault();
    void run(async () => {
      await signIn(email.trim(), password);
      setPassword('');
      setList(await listCloud());
    });
  };
  const create = () => void run(async () => {
    const s = await signUp(email.trim(), password);
    if (s) setList(await listCloud());
    else setMsg(t('ui.cloud.confirmSent'));
    setPassword('');
  });

  return (
    <div className="col" data-testid="cloud">
      <div className="row">
        <b className="grow">{t('ui.cloud.title')}</b>
        {user && <><span className="faint">{user.email}</span><button className="btn sm" data-testid="cloud-out" disabled={busy} onClick={() => void run(async () => { await signOut(); setList([]); })}>{t('ui.cloud.signOut')}</button></>}
      </div>
      {!user && (
        <form className="col" onSubmit={enter}>
          <div className="row">
            <input className="input grow" data-testid="cloud-email" type="email" autoComplete="username" required value={email} onChange={(e) => setEmail(e.target.value)} placeholder={t('ui.cloud.email')} />
            <input className="input grow" data-testid="cloud-password" type="password" autoComplete="current-password" required minLength={6} value={password} onChange={(e) => setPassword(e.target.value)} placeholder={t('ui.cloud.password')} />
          </div>
          <div className="row">
            <button className="btn primary" data-testid="cloud-in" type="submit" disabled={busy}>{t('ui.cloud.signIn')}</button>
            <button className="btn" data-testid="cloud-up" type="button" disabled={busy || !email.trim() || password.length < 6} onClick={create}>{t('ui.cloud.signUp')}</button>
          </div>
        </form>
      )}
      {user && (
        <table className="tbl">
          <tbody>
            {CLOUD_SLOTS.map((n) => {
              const s = list.find((x) => x.slot === n);
              const load = (v: 'atual' | 'anterior') => void run(async () => { if (await loadCloudSlot(n, v)) onClose(); });
              return (
                <tr key={n} data-testid={`cloud-slot-${n}`}>
                  <td><b>{t('ui.cloud.slot', { n })}</b>{s && <div className="faint" style={{ fontSize: 11 }}>{new Date(s.updated_at).toLocaleString('pt-BR')}</div>}</td>
                  <td>{s ? <span className="row gap4"><Flag id={s.country} width={20} />{world?.countryById.get(s.country)?.namePt}</span> : <span className="dim">{t('ui.cloud.empty')}</span>}</td>
                  <td>{s ? fmtDate(s.game_hours) : ''}</td>
                  <td className="num">{s ? `${fmtInt(s.size_bytes / 1024)} KB` : ''}</td>
                  <td className="r">
                    {inGame && <button className="btn sm primary" data-testid={`cloud-save-${n}`} disabled={busy} onClick={() => void run(async () => { await saveCloudSlot(n); setList(await listCloud()); })}>{t('ui.save.save')}</button>}{' '}
                    {s && <button className="btn sm" data-testid={`cloud-load-${n}`} disabled={busy} onClick={() => load('atual')}>{t('ui.load.load')}</button>}{' '}
                    {s && <button className="btn sm" disabled={busy} title={t('ui.cloud.prevTitle')} onClick={() => load('anterior')}>{t('ui.cloud.prev')}</button>}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      )}
      {busy && <div className="dim">{t('ui.cloud.wait')}</div>}
      {msg && <div className="dim" data-testid="cloud-msg" role="status">{msg}</div>}
    </div>
  );
}
