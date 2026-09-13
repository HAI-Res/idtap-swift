// Golden-value generator: runs the reference TypeScript model and dumps what the Swift port
// must reproduce. Read-only against idtap-platform.
import { Trajectory, Pitch, Raga } from '@model';

const raga = new Raga({ name: 'Yaman', fundamental: 246.0 });
const ratios = raga.stratifiedRatios;
const f = raga.fundamental;
const P = (swara: number, oct = 0, raised = true, logOffset = 0) =>
  new Pitch({ swara, oct, raised, fundamental: f, ratios, logOffset });

// `vibObj` is v2 (idtap-contract PROP-6): {rate, extentStart, extentEnd, vertOffset, phase}. The v1
// heal is golden-tested separately from idtap-platform/src/ts/tests/fixtures/vibrato-v2-golden.json.
type Case = { name: string, id: number, pitches: any[], durArray?: number[], slope?: number, vibObj?: any };

const twoPitch = () => [P(0), P(2)];
const threePitch = () => [P(0), P(2), P(4)];
const fourPitch = () => [P(0), P(2), P(4), P(6)];
const sixPitch = () => [P(0), P(1), P(2), P(3), P(4), P(5)];

const cases: Case[] = [
  { name: 'id0-fixed', id: 0, pitches: [P(0)] },
  { name: 'id0-logoffset', id: 0, pitches: [P(2, 1, true, 0.13)] },
  { name: 'id1-bend', id: 1, pitches: twoPitch() },
  { name: 'id1-down', id: 1, pitches: [P(4, 1), P(0)] },
  { name: 'id2-sloped-start', id: 2, pitches: twoPitch() },
  { name: 'id2-slope3', id: 2, pitches: twoPitch(), slope: 3 },
  { name: 'id3-sloped-end', id: 3, pitches: twoPitch() },
  { name: 'id3-slope05', id: 3, pitches: twoPitch(), slope: 0.5 },
  { name: 'id4-ladle-default', id: 4, pitches: threePitch() },
  { name: 'id4-ladle-custom', id: 4, pitches: threePitch(), durArray: [0.25, 0.75] },
  { name: 'id5-reverse-ladle-default', id: 5, pitches: threePitch() },
  { name: 'id5-reverse-ladle-custom', id: 5, pitches: threePitch(), durArray: [0.4, 0.6] },
  { name: 'id6-yoyo-default', id: 6, pitches: fourPitch() },
  { name: 'id6-yoyo-custom', id: 6, pitches: fourPitch(), durArray: [0.5, 0.25, 0.25] },
  { name: 'id7-krintin-default', id: 7, pitches: twoPitch() },
  { name: 'id7-krintin-down', id: 7, pitches: [P(4), P(0)] },
  { name: 'id7-krintin-custom', id: 7, pitches: twoPitch(), durArray: [0.6, 0.4] },
  { name: 'id8-krintin-slide-default', id: 8, pitches: threePitch() },
  { name: 'id8-krintin-slide-custom', id: 8, pitches: threePitch(), durArray: [0.2, 0.5, 0.3] },
  { name: 'id9-ksh-default', id: 9, pitches: fourPitch() },
  { name: 'id9-ksh-custom', id: 9, pitches: fourPitch(), durArray: [0.1, 0.2, 0.3, 0.4] },
  { name: 'id10-dense-default', id: 10, pitches: sixPitch() },
  { name: 'id10-dense-custom', id: 10, pitches: sixPitch(), durArray: [0.1, 0.1, 0.2, 0.2, 0.3, 0.1] },
  { name: 'id11-slide-default', id: 11, pitches: twoPitch() },
  { name: 'id11-slide-custom', id: 11, pitches: twoPitch(), durArray: [0.3, 0.7] },
  { name: 'id12-silent', id: 12, pitches: [] },
  { name: 'id13-vibrato-default', id: 13, pitches: [P(2)] },
  // The healed forms of the former v1 inputs {periods: 3, initUp: false, …} and {periods: 5,
  // initUp: true, …} over durTot 2: rate = periods / 2, phase = initUp ? pi : 0.
  { name: 'id13-vibrato-custom', id: 13, pitches: [P(2)],
    vibObj: { rate: 1.5, extentStart: 0.08, extentEnd: 0.08, vertOffset: 0.01, phase: 0 } },
  { name: 'id13-vibrato-clamped-offset', id: 13, pitches: [P(6, -1)],
    vibObj: { rate: 2.5, extentStart: 0.04, extentEnd: 0.04, vertOffset: 0.9, phase: Math.PI } },
  { name: 'id6-zero-duration-drop', id: 6, pitches: fourPitch(), durArray: [0.5, 0, 0.5] },
];

const xs = Array.from({ length: 21 }, (_, i) => i / 20);

const out = cases.map(c => {
  const opts: any = { id: c.id, pitches: c.pitches, durTot: 2.0, uniqueId: `u-${c.name}` };
  if (c.durArray !== undefined) opts.durArray = c.durArray;
  if (c.slope !== undefined) opts.slope = c.slope;
  if (c.vibObj !== undefined) opts.vibObj = c.vibObj;
  if (c.id === 12) opts.fundID12 = f;
  const t = new Trajectory(opts);
  const arts: Record<string, string> = {};
  Object.keys(t.articulations).forEach(k => { arts[k] = t.articulations[k].name });
  return {
    name: c.name,
    id: c.id,
    inputPitches: c.pitches.map((p: Pitch) => ({ swara: p.swara, oct: p.oct, raised: p.raised, logOffset: p.logOffset })),
    inputDurArray: c.durArray ?? null,
    slope: t.slope,
    vibObj: t.vibObj,
    durArray: t.durArray ?? null,
    pitchCount: t.pitches.length,
    articulations: arts,
    logFreqs: t.logFreqs,
    values: xs.map(x => t.compute(x)),
    logValues: xs.map(x => t.compute(x, true)),
    json: t.toJSON(),
  };
});

console.log(JSON.stringify({ fundamental: f, ratios, xs, cases: out }, null, 1));
