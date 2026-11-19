import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { performance } from 'node:perf_hooks';
import { fileURLToPath } from 'node:url';

const engine = fileURLToPath(new URL('../_build/js/release/build/cmd/main/main.js', import.meta.url));
const spec = JSON.parse(readFileSync(new URL('../examples/shop/recipe.json', import.meta.url), 'utf8'));
const N = [500, 5_000, 25_000];

function snapshot(n) {
  const tables = { customers: [{ id: '1', email: 'fixture@example.test', contact_note: null }], orders: [], items: [] };
  for (let i = 0; i < n; i++) {
    const id = String(i + 42);
    tables.orders.push({ tenant: 'eu', id, customer_id: '1', metadata: '{}' });
    tables.items.push({ id, tenant: 'eu', order_id: id, sku: 'fixture' });
  }
  return JSON.stringify({ spec, data: { tables } });
}

for (const n of N) {
  const input = snapshot(n);
  const times = [];
  for (let i = 0; i < 5; i++) {
    const start = performance.now();
    const out = spawnSync(process.execPath, [engine, 'slice'], {
      input, encoding: 'utf8', timeout: 30_000, windowsHide: true,
    });
    times.push(performance.now() - start);
    if (out.error) throw out.error;
    assert.equal(out.status, 0, out.stderr);
    const result = JSON.parse(out.stdout).tables;
    assert.deepEqual([result.customers.length, result.orders.length, result.items.length], [1, 1, 1]);
  }
  times.sort((a, b) => a - b);
  console.log(JSON.stringify({ input_rows: 2 * n + 1, result_rows: 3, median_ms: Math.round(times[2]) }));
}
