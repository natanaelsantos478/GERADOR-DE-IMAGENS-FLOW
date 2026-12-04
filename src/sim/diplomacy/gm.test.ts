import { describe, expect, it } from 'vitest';
import { proposalFx, sanitizeProposal } from './gm';

describe('game master referee', () => {
  it('clamps numbers and forces the signs of the tone', () => {
    const p = sanitizeProposal({ title: 'Greve nos portos', desc: 'Tudo parou.', tone: 'bad', days: 9999, effects: { economy: 500, stability: -3, nuke: 10 } })!;
    expect(p.effects).toEqual({ economy: -10, stability: -3 });
    expect(p.days).toBe(240);
    expect(proposalFx(p)).toContainEqual(['unrest', expect.closeTo(1.8, 5), 240]);
  });

  it('refuses a proposal with no text or no effect', () => {
    expect(sanitizeProposal(null)).toBeNull();
    expect(sanitizeProposal({ title: 'x', desc: 'y', effects: { economy: 'muito' } })).toBeNull();
    expect(sanitizeProposal({ title: '', desc: 'y', effects: { economy: 1 } })).toBeNull();
  });
});
