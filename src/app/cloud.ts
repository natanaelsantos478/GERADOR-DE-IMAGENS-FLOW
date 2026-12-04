/**
 * Cloud saves on Supabase (schema in supabase/migrations). Plain REST, no SDK.
 * One row of metadata per slot; the gzipped save is a file in Storage, with the previous one kept beside it.
 * The URL and the publishable key are public by design: row level security is what protects each player's data.
 */
import type { Game } from '../core/game';
import { decodeSave, encodeSave } from './save';

const URL_BASE = 'https://ozkxifigfhhxotkduzvs.supabase.co';
const KEY = 'sb_publishable_8MoHM6-LrvozvGFGLfNpZg_F6G2fMhF';
const SESSION = 'meridiano.cloud';
export const CLOUD_SLOTS = [1, 2, 3] as const;
export type CloudVersion = 'atual' | 'anterior';

export interface CloudSession { userId: string; email: string; access: string; refresh: string; expiresAt: number }
export interface CloudSlot { slot: number; country: string; difficulty: string; game_hours: number; size_bytes: number; updated_at: string }

export class CloudError extends Error {
  constructor(message: string, public readonly status: number, public readonly code = '') { super(message); }
}

export function session(): CloudSession | null {
  try { return JSON.parse(localStorage.getItem(SESSION) ?? 'null') as CloudSession | null; } catch { return null; }
}
function keep(s: CloudSession | null): void {
  try {
    if (s) localStorage.setItem(SESSION, JSON.stringify(s));
    else localStorage.removeItem(SESSION);
  } catch { /* storage blocked: the session lasts only for this call */ }
}

async function call(path: string, init: RequestInit & { token?: string } = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  headers.set('apikey', KEY);
  if (init.token) headers.set('Authorization', `Bearer ${init.token}`);
  const r = await fetch(URL_BASE + path, { ...init, headers, cache: 'no-store' });
  if (r.ok) return r;
  const j = (await r.json().catch(() => ({}))) as Record<string, unknown>;
  throw new CloudError(String(j.msg ?? j.message ?? j.error_description ?? j.error ?? `HTTP ${r.status}`), r.status, String(j.error_code ?? j.code ?? ''));
}
const json = (body: unknown): RequestInit => ({ method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });

interface TokenReply { access_token?: string; refresh_token?: string; expires_in?: number; user?: { id: string; email?: string } }
function toSession(j: TokenReply): CloudSession {
  const s = { userId: j.user!.id, email: j.user!.email ?? '', access: j.access_token!, refresh: j.refresh_token!, expiresAt: Date.now() + (j.expires_in ?? 3600) * 1000 };
  keep(s);
  return s;
}

export async function signIn(email: string, password: string): Promise<CloudSession> {
  const r = await call('/auth/v1/token?grant_type=password', json({ email, password }));
  return toSession(await r.json());
}

/** Returns null when the account still has to be confirmed through the e-mail Supabase sends. */
export async function signUp(email: string, password: string): Promise<CloudSession | null> {
  const r = await call(`/auth/v1/signup?redirect_to=${encodeURIComponent(location.origin)}`, json({ email, password }));
  const j = (await r.json()) as TokenReply;
  return j.access_token ? toSession(j) : null;
}

export async function signOut(): Promise<void> {
  const s = session();
  keep(null);
  if (s) await call('/auth/v1/logout?scope=local', { method: 'POST', token: s.access }).catch(() => {});
}

/** A session with an access token that is still valid, refreshing it when needed. */
async function live(): Promise<CloudSession> {
  const s = session();
  if (!s) throw new CloudError('sem sessão', 401);
  if (s.expiresAt - Date.now() > 60_000) return s;
  try {
    const r = await call('/auth/v1/token?grant_type=refresh_token', json({ refresh_token: s.refresh }));
    return toSession(await r.json());
  } catch (e) {
    if (e instanceof CloudError && e.status >= 400 && e.status < 500) keep(null);
    throw e;
  }
}

export async function listCloud(): Promise<CloudSlot[]> {
  const s = await live();
  const r = await call('/rest/v1/saves?select=slot,country,difficulty,game_hours,size_bytes,updated_at&order=slot', { token: s.access });
  return r.json();
}

const filePath = (userId: string, slot: number, v: CloudVersion) => `${userId}/slot-${slot}.${v}.json.gz`;

async function fetchFile(s: CloudSession, slot: number, v: CloudVersion): Promise<Uint8Array | null> {
  try {
    const r = await call(`/storage/v1/object/authenticated/saves/${filePath(s.userId, slot, v)}`, { token: s.access });
    return new Uint8Array(await r.arrayBuffer());
  } catch (e) {
    // Storage answers 400 or 404 for a file that does not exist.
    if (e instanceof CloudError && (e.status === 404 || /not.?found/i.test(e.message))) return null;
    throw e;
  }
}
async function putFile(s: CloudSession, slot: number, v: CloudVersion, bytes: Uint8Array): Promise<void> {
  await call(`/storage/v1/object/saves/${filePath(s.userId, slot, v)}`, {
    method: 'POST', token: s.access,
    headers: { 'Content-Type': 'application/gzip', 'x-upsert': 'true', 'cache-control': 'max-age=0' },
    body: bytes as BodyInit,
  });
}

/** Overwrites a slot, first moving what was there to the single previous copy. */
export async function saveToCloud(slot: number, game: Game): Promise<void> {
  const save = game.serialize();
  const { bytes, compressed } = await encodeSave(save);
  if (!compressed) throw new Error('Este navegador não compacta o save');
  const s = await live();
  const old = await fetchFile(s, slot, 'atual');
  if (old) await putFile(s, slot, 'anterior', old);
  await putFile(s, slot, 'atual', bytes);
  await call('/rest/v1/saves?on_conflict=user_id,slot', {
    ...json({ user_id: s.userId, slot, country: save.playerCountryId, difficulty: save.state.meta.difficulty, game_hours: Math.floor(save.hours), size_bytes: bytes.byteLength }),
    headers: { 'Content-Type': 'application/json', Prefer: 'resolution=merge-duplicates,return=minimal' },
    token: s.access,
  });
}

export async function loadFromCloud(slot: number, game: Game, version: CloudVersion = 'atual'): Promise<void> {
  const bytes = await fetchFile(await live(), slot, version);
  if (!bytes) throw new Error(version === 'anterior' ? 'Este espaço ainda não tem cópia anterior' : 'Não há save neste espaço');
  game.hydrate(await decodeSave(bytes));
}
