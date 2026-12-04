/**
 * Game master events: a local language model proposes a happening, this module is the referee. Only the effect ops of
 * the random-event engine can be used, every number is clamped and the tone fixes the signs, so a bad or absurd
 * proposal cannot break a game.
 */
import type { Command, CommandResult, Ctx } from '../../core/contracts';
import { fail } from './actions';
import { applyFx, type Fx } from './events';
import { DAY, isLive, st } from './relations';

export type GmTone = 'good' | 'bad' | 'mixed';
export const GM_COOLDOWN_DAYS = 15;
export const GM_FIELDS = ['economy', 'stability', 'approval', 'reputation', 'relation'] as const;
export interface GmProposal {
  title: string;
  desc: string;
  tone: GmTone;
  /** Each −10..10. */
  effects: Partial<Record<(typeof GM_FIELDS)[number], number>>;
  days: number;
}

const num = (v: unknown, lo: number, hi: number): number => {
  const n = Math.round(Number(v));
  return Number.isFinite(n) ? Math.min(hi, Math.max(lo, n)) : 0;
};
const text = (v: unknown, max: number): string => String(typeof v === 'string' ? v : '').replace(/\s+/g, ' ').trim().slice(0, max);

/** Cleans an untrusted proposal; null when there is nothing usable in it. */
export function sanitizeProposal(raw: unknown): GmProposal | null {
  const r = (raw ?? {}) as Record<string, unknown>;
  const title = text(r.title, 80), desc = text(r.desc, 240);
  if (!title || !desc) return null;
  const tone: GmTone = r.tone === 'good' || r.tone === 'bad' ? r.tone : 'mixed';
  const src = (r.effects ?? {}) as Record<string, unknown>;
  const effects: GmProposal['effects'] = {};
  for (const k of GM_FIELDS) {
    let v = num(src[k], -10, 10);
    if (tone === 'good') v = Math.abs(v);
    if (tone === 'bad') v = -Math.abs(v);
    if (v) effects[k] = v;
  }
  if (!Object.keys(effects).length) return null;
  return { title, desc, tone, effects, days: num(r.days, 15, 240) || 15 };
}

export function proposalFx(p: GmProposal): Fx[] {
  const e = p.effects;
  const fx: Fx[] = [];
  if (e.economy) fx.push(['money', e.economy * 0.05], ['mod', 'eco.industry', 1 + e.economy * 0.005, p.days]);
  if (e.stability) fx.push(['unrest', -e.stability * 0.6, p.days]);
  if (e.approval) fx.push(['mod', 'eco.approval', 1 + e.approval * 0.004, p.days]);
  if (e.reputation) fx.push(['rep', Math.round(e.reputation * 0.3)]);
  if (e.relation) fx.push(['rel', e.relation]);
  return fx;
}

export function gmEvent(ctx: Ctx, cmd: Command): CommandResult {
  const s = st(ctx);
  const target = String(cmd.target ?? '');
  const other = typeof cmd.other === 'string' && cmd.other !== target && isLive(ctx, cmd.other) ? cmd.other : undefined;
  if (!isLive(ctx, target)) return fail('dip.err.gmTarget');
  const now = ctx.state.time.hours;
  if (s.gmLast !== undefined && now - s.gmLast < GM_COOLDOWN_DAYS * DAY) return fail('dip.err.gmCooldown');
  const p = sanitizeProposal(cmd.proposal);
  if (!p) return fail('dip.err.gmInvalid');
  s.gmLast = now;
  applyFx(ctx, target, other, proposalFx(p), 'gm');
  const mine = target === ctx.state.meta.playerCountryId;
  ctx.news('world', 'dip.news.gm', { country: target, title: p.title, desc: p.desc }, { country: target }, { countries: other ? [target, other] : [target], importance: mine ? 2 : 1 });
  return { ok: true };
}
