import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const dir = mkdtempSync(join(tmpdir(), 'moonbranch-it-'));
const named = `moonbranch_it_${process.pid}`;
const source = `${named}_source`, target = `${named}_target`, failing = `${named}_failing`;
const admin = process.env.PGDATABASE || 'postgres';
const psqlPath = process.env.MOONBRANCH_PSQL || 'psql';
const made = [];

function exec(exe, args, { input, env, failure = false } = {}) {
  const out = spawnSync(exe, args, {
    cwd: root, input, encoding: 'utf8', timeout: 60_000, windowsHide: true,
    env: { ...process.env, PGCLIENTENCODING: 'UTF8', ...env },
  });
  if (out.error) throw out.error;
  const description = `${exe} ${args.join(' ')}\n${out.stderr}`;
  if (failure) assert.equal(out.status, 1, description);
  else assert.equal(out.status, 0, description);
  return failure ? out.stderr : out.stdout.trim();
}

function sql(db, input) {
  return exec(psqlPath, ['-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', `--dbname=${db}`], { input });
}
function cli(args, opts) {
  return exec(process.execPath, ['bin/moonbranch.mjs', ...args], opts);
}

try {
  const schema = readFileSync(join(root, 'examples/shop/schema.sql'), 'utf8');
  const seed = readFileSync(join(root, 'examples/shop/seed.sql'), 'utf8');
  for (const database of [source, target, failing]) {
    sql(admin, `CREATE DATABASE ${database};`);
    made.push(database);
    sql(database, schema);
  }
  sql(source, seed);
  const branch = join(dir, 'branch.json'), second = join(dir, 'second.json');
  const recipe = 'examples/shop/recipe.json';
  const env = { MOONBRANCH_SOURCE: source, MOONBRANCH_TARGET: target };
  const output = JSON.parse(cli(['capture', recipe, branch], { env }));
  assert.deepEqual(output.rows, { items: 2, orders: 1, customers: 1 });
  cli(['capture', recipe, second], { env });
  const contents = readFileSync(branch, 'utf8');
  assert.equal(contents, readFileSync(second, 'utf8'));
  assert.doesNotMatch(contents, /private-|private note|not-in-branch/);
  cli(['capture', recipe, branch], { env, failure: true });
  assert.equal(readFileSync(branch, 'utf8'), contents);

  assert.deepEqual(JSON.parse(cli(['verify', branch])), output);
  const corrupt = join(dir, 'corrupt.json');
  writeFileSync(corrupt, contents.replace('fixture@example.test', 'tampered@example.test'));
  assert.match(cli(['verify', corrupt], { failure: true }), /SHA-256/);

  cli(['restore', branch], { env });
  assert.equal(sql(target, 'SELECT id, email, contact_note IS NULL FROM shop.customers;'),
    '9223372036854775806|fixture@example.test|t');
  assert.equal(sql(target, 'SELECT tenant, id, metadata->>\'gift\' FROM shop.orders;'), 'eu|42|true');
  assert.deepEqual(JSON.parse(sql(target, 'SELECT json_agg(sku ORDER BY id) FROM shop.items;')),
    ["Alice's 茶", 'multi\nline\\SKU']);
  cli(['restore', branch], { env, failure: true });
  assert.equal(sql(target, 'SELECT count(*) FROM shop.items;'), '2');

  sql(failing, 'ALTER TABLE shop.items ADD CHECK (id > 100);');
  cli(['restore', branch], { env: { ...env, MOONBRANCH_TARGET: failing }, failure: true });
  assert.equal(sql(failing, 'SELECT (SELECT count(*) FROM shop.customers) + (SELECT count(*) FROM shop.orders) + (SELECT count(*) FROM shop.items);'), '0');

  sql(source, 'ALTER TABLE shop.orders ADD COLUMN related bigint REFERENCES shop.customers;');
  assert.match(cli(['capture', recipe, join(dir, 'drift.json')], { env, failure: true }), /PostgreSQL capture failed/);
  console.log('PostgreSQL integration passed: deterministic capture, scope, masking, restore, rollback, drift and tamper check.');
} finally {
  for (const database of made) sql(admin, `DROP DATABASE ${database};`);
  rmSync(dir, { recursive: true, force: true });
}
