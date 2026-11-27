import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const files = mkdtempSync(join(tmpdir(), 'moonbranch-pgbench-'));
const prefix = 'moonbranch_pgbench_' + randomUUID().replaceAll('-', '');
const source = prefix + '_src', target = prefix + '_dst';
const admin = process.env.PGDATABASE || 'postgres';
const created = [];
const config = { ...process.env, MOONBRANCH_SOURCE: source, MOONBRANCH_TARGET: target };

function run(command, args, input) {
  return execFileSync(command, args, {
    cwd: root, env: config, encoding: 'utf8', timeout: 90000,
    windowsHide: true, input, stdio: ['pipe', 'pipe', 'pipe'],
  }).trim();
}

function sql(database, statement) {
  return run(process.env.MOONBRANCH_PSQL || 'psql',
    ['-XwqAt', '-v', 'ON_ERROR_STOP=1', '-d', database], statement);
}

function pgbench(database, ...opts) {
  return run(process.env.MOONBRANCH_PGBENCH || 'pgbench', [...opts, database]);
}

function transaction(database) {
  pgbench(database, '--random-seed=2026', '-n', '-b', 'tpcb-like', '-c', '1', '-j', '1', '-t', '1');
}

function cli(...args) {
  return JSON.parse(run(process.execPath, ['bin/moonbranch.mjs', ...args]));
}

function jsonFile(name, value) {
  const path = join(files, name + '.json');
  writeFileSync(path, JSON.stringify(value));
  return path;
}

function balances(database, entry) {
  return JSON.parse(sql(database, `SELECT json_build_array(a.abalance, t.tbalance, b.bbalance)
    FROM pgbench_accounts a JOIN pgbench_branches b ON b.bid=a.bid
    JOIN pgbench_tellers t ON t.bid=b.bid
    WHERE a.aid=${entry.aid} AND t.tid=${entry.tid} AND b.bid=${entry.bid}`));
}

try {
  for (const database of [source, target]) {
    sql(admin, 'CREATE DATABASE ' + database);
    created.push(database);
  }
  // Both schemas, the synthetic data and the transaction are supplied by pgbench.
  pgbench(source, '-i', '-s', '1', '-I', 'tGpf');
  pgbench(target, '-i', '-I', 'tpf');
  const sourceRows = Number(sql(source, `SELECT (SELECT count(*) FROM pgbench_accounts)
    + (SELECT count(*) FROM pgbench_tellers) + (SELECT count(*) FROM pgbench_branches)`));
  assert.equal(sourceRows, 100011);
  transaction(source);
  const history = 'SELECT row_to_json(e) FROM (SELECT aid, tid, bid, delta FROM pgbench_history) e';
  const entry = JSON.parse(sql(source, history));
  for (const field of ['aid', 'tid', 'bid', 'delta']) assert.ok(Number.isSafeInteger(entry[field]));
  assert.notEqual(entry.delta, 0);
  const before = balances(source, entry);
  assert.deepEqual(before, Array(3).fill(entry.delta));

  const catalog = jsonFile('catalog', cli('catalog', 'public'));
  const scope = jsonFile('scope', {
    max_rows: 3, masks: [], follow: [],
    tables: [
      { name: 'pgbench_accounts', columns: ['aid', 'bid', 'abalance'] },
      { name: 'pgbench_tellers', columns: ['tid', 'bid', 'tbalance'] },
      { name: 'pgbench_branches', columns: ['bid', 'bbalance'] },
    ],
    roots: [
      { table: 'pgbench_accounts', keys: [[String(entry.aid)]] },
      { table: 'pgbench_tellers', keys: [[String(entry.tid)]] },
    ],
  });
  const recipe = jsonFile('recipe', cli('recipe', catalog, scope));
  const branch = join(files, 'transaction.branch.json');
  const captured = cli('capture', recipe, branch);
  assert.deepEqual(captured.rows, { pgbench_accounts: 1, pgbench_tellers: 1, pgbench_branches: 1 });
  assert.deepEqual(cli('verify', branch), captured);
  cli('restore', branch);
  assert.deepEqual(balances(target, entry), before);
  transaction(source);
  transaction(target);
  assert.deepEqual(JSON.parse(sql(target, history)), entry);
  assert.equal(sql(source, 'SELECT count(*) FROM pgbench_history'), '2');
  const after = balances(target, entry);
  assert.deepEqual(after, balances(source, entry));
  assert.deepEqual(after, before.map(balance => balance + entry.delta));
  console.log(JSON.stringify({ workload: 'pgbench/tpcb-like', server: sql(source, 'SHOW server_version'),
    seed: 2026, source_rows_in_scope: sourceRows, restored_rows: captured.rows, transaction: entry,
    balances_before: before, balances_after_in_both_databases: after }, null, 2));
} finally {
  for (const database of created) sql(admin, 'DROP DATABASE ' + database);
  rmSync(files, { recursive: true, force: true });
}
