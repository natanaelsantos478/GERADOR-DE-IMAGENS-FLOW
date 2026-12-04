/**
 * Talks to the local model (`npm run gm`) and turns its answers into game master events and country speeches.
 * Lives in the UI layer: the simulation stays deterministic and only receives the resulting command.
 */
import { create } from 'zustand';
import { dipCommands, GM_COOLDOWN_DAYS, sanitizeProposal, type GmTone } from '../../sim/diplomacy';
import { t } from '../i18n';
import { bump, countryName, me, theGame, theWorld } from '../useGame';

const URL = 'http://127.0.0.1:8765';

interface GmState {
  busy: boolean;
  online: boolean | null;
  auto: boolean;
  error: string;
  last: { country: string; title: string; desc: string } | null;
  speech: { country: string; action: string; line: string } | null;
}
export const useGm = create<GmState>()(() => ({ busy: false, online: null, auto: false, error: '', last: null, speech: null }));

export async function checkOnline(): Promise<void> {
  try {
    const r = await fetch(`${URL}/health`, { signal: AbortSignal.timeout(2000) });
    useGm.setState({ online: r.ok });
  } catch {
    useGm.setState({ online: false });
  }
}

async function ask(system: string, user: string, maxTokens: number): Promise<Record<string, unknown>> {
  const r = await fetch(`${URL}/v1/chat/completions`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    signal: AbortSignal.timeout(180_000),
    body: JSON.stringify({
      messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
      max_tokens: maxTokens,
      temperature: 0.8,
      response_format: { type: 'json_object' },
      chat_template_kwargs: { enable_thinking: false },
    }),
  });
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  const j = await r.json();
  return JSON.parse(String(j.choices?.[0]?.message?.content ?? ''));
}

/** What the model is allowed to know about a country. */
function brief(id: string): string {
  const { ctx } = theGame(), w = theWorld();
  const c = w.countryById.get(id);
  const enemies = ctx.api.diplomacy.enemies(id).map(countryName);
  const nbs = (c?.neighbors ?? []).filter((n) => ctx.api.worldDyn.isAlive(n)).slice(0, 6)
    .map((n) => `${countryName(n)} (relação ${Math.round(ctx.api.diplomacy.relation(id, n))})`);
  return [
    `País: ${countryName(id)}.`,
    `Estabilidade ${Math.round(ctx.api.economy.stability(id))}/100, aprovação ${Math.round(ctx.api.economy.approval(id))}/100, poder militar ${Math.round(ctx.api.military.power(id))}.`,
    `Em guerra com: ${enemies.join(', ') || 'ninguém'}.`,
    `Vizinhos: ${nbs.join(', ') || 'nenhum'}.`,
  ].join(' ');
}

const pick = <T,>(a: T[]): T | undefined => a[Math.floor(Math.random() * a.length)];
const liveNeighbors = (id: string) => (theWorld().countryById.get(id)?.neighbors ?? []).filter((n) => theGame().ctx.api.worldDyn.isAlive(n));
const TONE_PT: Record<GmTone, string> = { good: 'um acontecimento BOM para o país', bad: 'um acontecimento RUIM para o país', mixed: 'um acontecimento com ganhos E perdas (alguns efeitos positivos e outros negativos)' };

/** One new happening: usually the player's country, sometimes a neighbour of it. */
export async function createEvent(): Promise<void> {
  if (useGm.getState().busy) return;
  const game = theGame();
  const last = game.state.diplomacy.gmLast;
  if (last !== undefined && game.state.time.hours - last < GM_COOLDOWN_DAYS * 24) {
    useGm.setState({ error: t('dip.err.gmCooldown') });      // do not make the model think for nothing
    return;
  }
  useGm.setState({ busy: true, error: '' });
  try {
    const player = me();
    const target = Math.random() < 0.7 ? player : pick(liveNeighbors(player)) ?? player;
    const other = target === player ? pick(liveNeighbors(player)) : player;
    const tone = pick<GmTone>(['good', 'bad', 'mixed'])!;
    const recent = game.state.news.filter((n) => n.textKey === 'dip.news.gm').slice(-4).map((n) => String(n.params?.title ?? ''));
    const raw = await ask(
      'Você é o mestre de um jogo de estratégia moderna. Invente um acontecimento plausível e específico, em português do Brasil, sem magia nem ficção científica, ' +
      'sem citar pessoas reais. Responda só com JSON: {"title": até 6 palavras, "desc": até 2 frases, "effects": {"economy": n, "stability": n, "approval": n, "reputation": n, "relation": n}, "days": 15 a 240}. ' +
      'Cada n é um inteiro de -10 a 10 (0 se não afeta). "relation" é a relação com o outro país citado.',
      `Crie ${TONE_PT[tone]}. ${brief(target)}${other ? ` Outro país envolvido, se fizer sentido: ${countryName(other)}.` : ''}` +
      (recent.length ? ` Não repita estes: ${recent.join('; ')}.` : ''),
      300,
    );
    if (theGame() !== game) return;                                    // another save was loaded meanwhile
    const proposal = sanitizeProposal({ ...raw, tone });
    if (!proposal) throw new Error(t('dip.err.gmInvalid'));
    const res = game.dispatch(dipCommands.gmEvent(player, target, proposal, other));
    if (!res.ok) throw new Error(t(res.reason, res.params));
    useGm.setState({ online: true, last: { country: target, title: proposal.title, desc: proposal.desc } });
    bump();
  } catch (e) {
    useGm.setState({ error: e instanceof Error ? e.message : String(e) });
    await checkOnline();
  } finally {
    useGm.setState({ busy: false });
  }
}

/** The leader of a country says what it thinks right now. Words only: nothing changes in the game. */
export async function hearCountry(id: string): Promise<void> {
  if (useGm.getState().busy) return;
  useGm.setState({ busy: true, error: '', speech: null });
  try {
    const raw = await ask(
      `Você governa ${countryName(id)} num jogo de estratégia e fala com ${countryName(me())}. Não cite pessoas reais. Responda só com JSON: ` +
      '{"action": uma de ["atacar","defender","negociar","aliar","esperar"], "line": até 2 frases no tom do líder, em português do Brasil}.',
      `${brief(id)} Relação com ${countryName(me())}: ${Math.round(theGame().ctx.api.diplomacy.relation(id, me()))} (de -100 a 100).`,
      200,
    );
    useGm.setState({ online: true, speech: { country: id, action: String(raw.action ?? '').slice(0, 20), line: String(raw.line ?? '').slice(0, 300) } });
  } catch (e) {
    useGm.setState({ error: e instanceof Error ? e.message : String(e) });
    await checkOnline();
  } finally {
    useGm.setState({ busy: false });
  }
}

// Automatic mode: an event every ~2 cooldowns of game time, also with the panel closed.
let timer: ReturnType<typeof setInterval> | null = null;
export function setAuto(auto: boolean): void {
  useGm.setState({ auto });
  if (timer) clearInterval(timer);
  timer = null;
  if (!auto) return;
  timer = setInterval(() => {
    const g = theGame();
    const last = g?.state.diplomacy.gmLast;
    if (g && !useGm.getState().busy && useGm.getState().online && (last === undefined || g.state.time.hours - last >= 2 * GM_COOLDOWN_DAYS * 24)) void createEvent();
  }, 5000);
}
