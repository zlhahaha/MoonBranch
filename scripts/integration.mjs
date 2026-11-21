import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { performance } from 'node:perf_hooks';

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
  const scanned = join(dir, 'scanned.json');
  cli(['capture', '--scan', recipe, scanned], { env });
  assert.equal(contents, readFileSync(scanned, 'utf8'));
  assert.doesNotMatch(contents, /private-|private note|not-in-branch/);
  cli(['capture', recipe, branch], { env, failure: true });
  assert.equal(readFileSync(branch, 'utf8'), contents);

  assert.deepEqual(JSON.parse(cli(['verify', branch])), output);
  const corrupt = join(dir, 'corrupt.json');
  writeFileSync(corrupt, contents.replace('fixture@example.test', 'tampered@example.test'));
  assert.match(cli(['verify', corrupt], { failure: true }), /SHA-256/);

  assert.equal(JSON.parse(cli(['rehearse', branch], { env })).status, 'checked-and-rolled-back');
  const total = 'SELECT (SELECT count(*) FROM shop.customers) + (SELECT count(*) FROM shop.orders) + (SELECT count(*) FROM shop.items);';
  assert.equal(sql(target, total), '0');
  cli(['restore', branch], { env });
  assert.equal(sql(target, 'SELECT id, email, contact_note IS NULL FROM shop.customers;'),
    '9223372036854775806|fixture@example.test|t');
  assert.equal(sql(target, 'SELECT tenant, id, metadata->>\'gift\' FROM shop.orders;'), 'eu|42|true');
  assert.deepEqual(JSON.parse(sql(target, 'SELECT json_agg(sku ORDER BY id) FROM shop.items;')),
    ["Alice's 茶", 'multi\nline\\SKU']);
  cli(['restore', branch], { env, failure: true });
  assert.equal(sql(target, 'SELECT count(*) FROM shop.items;'), '2');

  sql(failing, 'ALTER TABLE shop.items ADD CHECK (id > 100);');
  for (const action of ['restore', 'rehearse']) {
    assert.match(cli([action, branch], { env: { ...env, MOONBRANCH_TARGET: failing }, failure: true }), /SQLSTATE 23514/);
    assert.equal(sql(failing, total), '0');
  }

  const limited = join(dir, 'limited.json');
  const spec = JSON.parse(readFileSync(join(root, recipe), 'utf8'));
  writeFileSync(limited, JSON.stringify({ ...spec, max_rows: 3 }));
  assert.match(cli(['capture', limited, join(dir, 'overflow.json')], { env, failure: true }), /exceeds max_rows/);
  writeFileSync(limited, JSON.stringify({ ...spec, max_rows: 4 }));
  assert.deepEqual(JSON.parse(cli(['capture', limited, join(dir, 'exact.json')], { env })).rows, output.rows);
  writeFileSync(limited, JSON.stringify({ ...spec, roots: [{ table: 'orders', keys: [['eu', '042']] }] }));
  assert.match(cli(['capture', limited, join(dir, 'noncanonical.json')], { env, failure: true }), /not found/);

  sql(source, `CREATE INDEX ON shop.items (tenant, order_id);
    INSERT INTO shop.orders SELECT 'noise', i, 9223372036854775806, '{}' FROM generate_series(100, 50100) i;
    INSERT INTO shop.items SELECT i, 'noise', i, 'not-in-branch' FROM generate_series(100, 50100) i;
    ANALYZE shop.orders; ANALYZE shop.items;`);
  const large = join(dir, 'large.json');
  const start = performance.now();
  cli(['capture', recipe, large], { env });
  const elapsed = Math.round(performance.now() - start);
  assert.equal(contents, readFileSync(large, 'utf8'));
  assert.match(cli(['capture', '--scan', recipe, join(dir, 'too-large.json')], { env, failure: true }), /scan cap exceeded/);
  console.log(`Sparse PostgreSQL fixture: 100011 source rows, 4 exported, byte-identical; indexed CLI wall time ${elapsed} ms.`);

  for (const database of [source, failing]) {
    sql(database, `CREATE TABLE shop.a (id integer PRIMARY KEY, b_id integer NOT NULL);
      CREATE TABLE shop.b (id integer PRIMARY KEY, a_id integer NOT NULL REFERENCES shop.a DEFERRABLE);
      ALTER TABLE shop.a ADD FOREIGN KEY (b_id) REFERENCES shop.b DEFERRABLE;`);
  }
  sql(source, 'BEGIN; SET CONSTRAINTS ALL DEFERRED; INSERT INTO shop.a VALUES (1,2); INSERT INTO shop.b VALUES (2,1); COMMIT;');
  const cycleRecipe = join(dir, 'cycle-recipe.json'), cycle = join(dir, 'cycle.json'), cycleScan = join(dir, 'cycle-scan.json');
  const table = (name, parent) => ({ name, columns: ['id', `${parent}_id`], key: ['id'],
    foreign_keys: [{ columns: [`${parent}_id`], parent, references: ['id'] }] });
  writeFileSync(cycleRecipe, JSON.stringify({
    version: 1, schema: 'shop', tables: [table('b', 'a'), table('a', 'b')], max_rows: 2,
    roots: [{ table: 'a', keys: [['1']] }], follow: [{ from: 'a', child: 'b', foreign_key: 0 }], masks: [],
  }));
  cli(['capture', cycleRecipe, cycle], { env });
  cli(['capture', '--scan', cycleRecipe, cycleScan], { env });
  assert.equal(readFileSync(cycle, 'utf8'), readFileSync(cycleScan, 'utf8'));
  const cycleEnv = { ...env, MOONBRANCH_TARGET: failing };
  cli(['rehearse', cycle], { env: cycleEnv });
  assert.equal(sql(failing, 'SELECT count(*) FROM shop.a;'), '0');
  cli(['restore', cycle], { env: cycleEnv });
  assert.equal(sql(failing, 'SELECT a.id, b.id FROM shop.a a JOIN shop.b b ON a.b_id = b.id AND b.a_id = a.id;'), '1|2');

  sql(source, 'ALTER TABLE shop.orders ADD COLUMN related bigint REFERENCES shop.customers;');
  assert.match(cli(['capture', recipe, join(dir, 'drift.json')], { env, failure: true }), /PostgreSQL capture failed/);
  console.log('PostgreSQL integration passed: both capture paths, cycles, budgets, masking, rehearsal, restore, rollback, drift and tamper check.');
} finally {
  for (const database of made) sql(admin, `DROP DATABASE ${database};`);
  rmSync(dir, { recursive: true, force: true });
}
