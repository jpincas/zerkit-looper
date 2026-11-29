// Exports the synth's and FX's layouts, presets and knob labels from the browser version's own
// modules (src/synth.js, src/fx.js) to mac/Resources/presets.json, so the Mac app has the same
// sounds and the same readouts. Run after changing either: node mac/tools/export_presets.mjs
import { writeFileSync } from 'node:fs';
import * as synth from '../../src/synth.js';
import * as fx from '../../src/fx.js';

const steps = 101;                                      // each knob's label at 0, 0.01, ... 1
const table = fmt => Array.from({ length: steps }, (_, i) => fmt(i / (steps - 1)));
const param = p => ({ name: p.name, steps: p.steps ?? 0, labels: table(p.fmt) });

const out = {
  synth: {
    sections: Object.fromEntries(Object.entries(synth.SECTIONS).map(([k, s]) => [k, { name: s.name, color: s.color, code: s.code }])),
    cols: synth.SYNTH_COLS.map(c => ({ id: c.id, name: c.name, section: c.section, main: param(c.main), params: c.params.map(param) })),
    voiceKnobs: synth.VOICE_KNOBS.map(k => ({ id: k.id, name: k.name, dflt: k.dflt, labels: table(k.fmt) })),
    modes: synth.MODES,
    presetRows: synth.PRESET_ROWS.map(r => ({ kind: r.kind, color: r.color, code: r.code, presets: r.presets.map(p => p.name) })),
    presets: synth.PRESETS.map((_, i) => synth.fromPreset(i)),
  },
  fx: {
    pedals: fx.PEDALS.map(p => ({ id: p.id, name: p.name, color: p.color, code: p.code, params: p.params.map(param) })),
    mixLabels: table(v => `${Math.round(v * 100)}%`),
    presetRows: fx.PRESET_ROWS.map(r => ({ kind: r.kind, color: r.color, code: r.code, presets: r.presets.map(p => p.name) })),
    presets: fx.PRESETS.map((_, i) => fx.fromPreset(i)),
  },
};
const path = new URL('../Resources/presets.json', import.meta.url);
writeFileSync(path, JSON.stringify(out));
console.log(`wrote ${path.pathname}: ${out.synth.presets.length} synth and ${out.fx.presets.length} FX presets`);
