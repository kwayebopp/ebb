// Regenerates strudel_expected.json from strudel_cases.json with real Strudel.
// Usage: in a folder with `npm i @strudel/core@1.3.0 @strudel/mini@1.3.0`, run
//   node gen_strudel.mjs <path to test/fixtures>
import * as core from '@strudel/core';
import { mini, miniAllStrings } from '@strudel/mini';
import fs from 'node:fs';
import path from 'node:path';

miniAllStrings();
Object.assign(globalThis, core, { mini });

const dir = process.argv[2];
const cases = JSON.parse(fs.readFileSync(path.join(dir, 'strudel_cases.json'), 'utf8'));
const span = (s) => (s ? [s.begin.toFraction(), s.end.toFraction()] : null);
const out = cases.map((c) => {
  try {
    const pat = c.mini !== undefined ? mini(c.mini) : eval(c.js);
    const haps = pat.queryArc(c.b ?? 0, c.e ?? 1, { propagateExceptions: true });
    return { ...c, haps: haps.map((h) => [span(h.whole), span(h.part), h.value]) };
  } catch (e) {
    console.error(`${c.mini ?? c.js}: ${e.message}`);
    return { ...c, error: e.message };
  }
});
fs.writeFileSync(path.join(dir, 'strudel_expected.json'), JSON.stringify(out, null, 1) + '\n');
console.log(`wrote ${out.length} cases`);
