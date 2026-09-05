// Golden-value generator for Meter: runs idtap-platform's own src/js/meter.ts.
import { Meter } from '@/js/meter';
import { TalaName } from '@shared/enums';

type Case = { name: string, opts: any };
const cases: Case[] = [
  { name: 'default-4x4', opts: { hierarchy: [4, 4], startTime: 0, tempo: 60, repetitions: 1 } },
  { name: 'tintal-1rep', opts: { hierarchy: [[4, 4, 4, 4], 4], startTime: 1.5, tempo: 120, repetitions: 1 } },
  { name: 'tintal-3rep', opts: { hierarchy: [[4, 4, 4, 4], 4], startTime: 0, tempo: 90, repetitions: 3 } },
  { name: 'jhoomra', opts: { hierarchy: [[3, 4, 3, 4], 4], startTime: 0.25, tempo: 45, repetitions: 2 } },
  { name: 'rupak-three-layer', opts: { hierarchy: [3, 2, 2], startTime: 0, tempo: 100, repetitions: 2 } },
  { name: 'ektal', opts: { hierarchy: [[2, 2, 2, 2, 2, 2], 4], startTime: 0, tempo: 60, repetitions: 1 } },
  { name: 'segmented-second-layer', opts: { hierarchy: [4, [2, 3]], startTime: 0, tempo: 60, repetitions: 1 } },
  { name: 'single-layer', opts: { hierarchy: [[3, 3]], startTime: 2, tempo: 72, repetitions: 2 } },
];

const talaCases = ['Tintal', 'Ektal', 'Rupak', 'Dadra', 'Jhaptal'];

const dump = (m: any, name: string) => ({
  name,
  uniqueId: m.uniqueId,
  cycleDur: m.cycleDur,
  durTot: m.durTot,
  pulsesPerCycle: m.getPulsesPerCycle(),
  layerSizes: m.pulseStructures.map((l: any[]) => l.length),
  psSizes: m.pulseStructures.map((l: any[]) => l.map(ps => ps.size)),
  psStartTimes: m.pulseStructures.map((l: any[]) => l.map(ps => ps.startTime)),
  psTempos: m.pulseStructures.map((l: any[]) => l.map(ps => ps.tempo)),
  allPulseCount: m.allPulses.length,
  realTimes: m.realTimes,
  lowestLayers: m.allPulses.map((p: any) => p.lowestLayer),
  corporeal: m.allPulses.map((p: any) => p.corporeal),
  matraTimes: m.allPulses.filter((p: any) => p.lowestLayer === 0).map((p: any) => p.realTime),
  vibhaga: m.vibhaga,
  relCorpLims: m.relCorpLims,
  propCorpLims: m.propCorpLims,
});

const out: any[] = [];
for (const c of cases) out.push(dump(new Meter(c.opts), c.name));
for (const t of talaCases) {
  out.push(dump(Meter.fromTala(t as TalaName, 0.5, 80, 2), `tala-${t}`));
}
// round-trip: serialize a built meter and reload it
const built = new Meter({ hierarchy: [[4, 4, 4, 4], 4], startTime: 1, tempo: 100, repetitions: 2 });
const json = JSON.parse(JSON.stringify(built.toJSON()));
const reloaded = new Meter(json);
out.push(dump(reloaded, 'reloaded-tintal'));

console.log(JSON.stringify({ cases: out, reloadSource: json }, null, 0));
