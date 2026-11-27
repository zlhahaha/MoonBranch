import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const cwd = fileURLToPath(new URL('../', import.meta.url));
const files = execFileSync('git', ['ls-files', '--cached', '--others', '--exclude-standard', '-z', '--', '*.mbt'], {
  cwd, encoding: 'utf8',
}).split('\0').filter(Boolean);

function count(file) {
  const source = readFileSync(new URL(`../${file}`, import.meta.url), 'utf8');
  let total = 0;
  let blocks = 0;
  for (const line of source.split(/\r?\n/)) {
    if (blocks === 0 && /^\s*[#$]\|/.test(line)) continue;
    let quote = '';
    let effective = false;
    for (let i = 0; i < line.length; i++) {
      const char = line[i], pair = line.slice(i, i + 2);
      if (quote) {
        if (char === '\\') i++;
        else if (char === quote) quote = '';
      } else if (blocks && pair === '*/') {
        blocks--;
        i++;
      } else if (pair === '/*') {
        blocks++;
        i++;
      } else if (!blocks) {
        if (pair === '//') break;
        if (/\S/.test(char)) effective = true;
        if (char === '"' || char === "'") quote = char;
      }
    }
    if (effective) total++;
  }
  return total;
}

const counts = { implementation: 0, tests: 0, examples: 0, excluded_js_ffi: 0 };
for (const file of new Set(files)) {
  if (/(^|\/)(generated|vendor)\//.test(file) || /\.generated\.mbt$/.test(file)) continue;
  if (/_w?b?test\.mbt$/.test(file)) counts.tests += count(file);
  else if (file.startsWith('examples/')) counts.examples += count(file);
  else if (file === 'cmd/main/node_ffi.mbt') counts.excluded_js_ffi += count(file);
  else counts.implementation += count(file);
}
console.log(JSON.stringify(counts));
if (process.argv[2] === '--require-6000' && counts.implementation < 6000) {
  console.error('Acceptance target not met: 6000 effective MoonBit implementation lines required');
  process.exitCode = 1;
}
