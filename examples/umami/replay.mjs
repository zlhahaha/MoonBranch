import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const example = fileURLToPath(new URL('./', import.meta.url));
const lock = JSON.parse(readFileSync(join(example, 'upstream-lock.json'), 'utf8'));
const upstream = new Map();
for (const [path, digest] of Object.entries(lock.sha256)) {
  const bytes = readFileSync(join(example, 'upstream', path));
  assert.equal(createHash('sha256').update(bytes).digest('hex'), digest, path);
  upstream.set(path, bytes.toString('utf8'));
}
const migrations = [...upstream.keys()].filter(path => path.endsWith('/migration.sql')).sort();
assert.equal(migrations.length, 5);
const upgrade = upstream.get(migrations[4]);
const website = JSON.parse(upstream.get('cypress/fixtures/websites.json')).websiteCreate;
const site = '00000000-0000-4000-8000-000000000001';
const otherSite = '00000000-0000-4000-8000-000000000002';
const firstEvent = '00000000-0000-4000-8000-000000000101';
const missingTime = '00000000-0000-4000-8000-000000000203';
const prefix = 'moonbranch_umami_' + randomUUID().replaceAll('-', '');
const full = prefix + '_full', sample = prefix + '_sample', single = prefix + '_one';
const admin = process.env.PGDATABASE || 'postgres';
const files = mkdtempSync(join(tmpdir(), 'moonbranch-umami-'));
const created = [];

function run(exe, args, input, env = {}) {
  return execFileSync(exe, args, {
    cwd: root, input, encoding: 'utf8', timeout: 60000, windowsHide: true,
    stdio: ['pipe', 'pipe', 'pipe'],
    env: { ...process.env, PGTZ: 'UTC', PGCLIENTENCODING: 'UTF8', ...env },
  }).trim();
}

function sql(db, statement, { atomic = false, vars = {} } = {}) {
  const args = ['-XwqAt', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=sqlstate', '-d', db];
  for (const [name, value] of Object.entries(vars)) args.push('-v', name + '=' + value);
  if (atomic) args.push('--single-transaction');
  return run(process.env.MOONBRANCH_PSQL || 'psql', [...args, '-f', '-'], statement);
}

function cli(target, ...args) {
  return JSON.parse(run(process.execPath, ['bin/moonbranch.mjs', ...args], undefined,
    { MOONBRANCH_SOURCE: full, MOONBRANCH_TARGET: target }));
}

function jsonFile(name, value) {
  const path = join(files, name + '.json');
  writeFileSync(path, JSON.stringify(value));
  return path;
}

// Snapshot every original event column; visit_id is generated separately in each database.
function events(db, predicate = 'TRUE', vars = {}) {
  return JSON.parse(sql(db, `SELECT coalesce(jsonb_agg(to_jsonb(e) - 'visit_id' ORDER BY event_id), '[]')
    FROM website_event e WHERE ${predicate}`, { vars }));
}

function captureAndRestore(name, target, base, predicate, expected) {
  const query = jsonFile(name + '-selection', { version: 1, queries: [{
    table: 'website_event', all: [predicate],
    order: [{ column: 'event_id', direction: 'asc', nulls: 'last' }], limit: 8,
  }] });
  const recipe = jsonFile(name + '-recipe', cli(target, 'select-roots', base, query));
  const path = join(files, name + '.branch.json');
  const captured = cli(target, 'capture', recipe, path);
  assert.deepEqual(captured.rows, { website_event: expected.length });
  assert.deepEqual(cli(target, 'verify', path), captured);
  assert.equal(cli(target, 'rehearse', path).status, 'checked-and-rolled-back');
  assert.deepEqual(events(target), []);
  cli(target, 'restore', path);
  assert.deepEqual(events(target), expected);
  return captured;
}

function migrationState(db) {
  return JSON.parse(sql(db, `SELECT json_build_object(
    'column', (SELECT is_nullable FROM information_schema.columns WHERE table_schema='public'
      AND table_name='website_event' AND column_name='visit_id'),
    'indexes', (SELECT count(*) FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid
      WHERE i.indrelid='website_event'::regclass AND i.indisvalid AND c.relname IN
        ('website_event_visit_id_idx','website_event_website_id_visit_id_created_at_idx')))`));
}

function reproduceFailure(db) {
  const before = events(db);
  assert.deepEqual(migrationState(db), { column: null, indexes: 0 });
  let state;
  try {
    sql(db, upgrade, { atomic: true });
  } catch (error) {
    state = String(error.stderr).match(/\b23502\b/)?.[0];
    if (!state) throw error;
  }
  assert.equal(state, '23502', 'expected NOT NULL violation from migration 05');
  assert.deepEqual(migrationState(db), { column: null, indexes: 0 });
  assert.deepEqual(events(db), before);
  return state;
}

function upgradeAndVerify(db) {
  const before = events(db);
  sql(db, upgrade, { atomic: true });
  assert.deepEqual(migrationState(db), { column: 'NO', indexes: 2 });
  assert.deepEqual(events(db), before);
  assert.equal(sql(db, 'SELECT count(*) FROM website_event WHERE visit_id IS NULL'), '0');
}

function visitGroups(db) {
  return JSON.parse(sql(db, `SELECT json_agg(pages ORDER BY first_event)
    FROM (SELECT array_agg(url_path ORDER BY event_id) AS pages, min(event_id::text) AS first_event
      FROM website_event WHERE website_id=:'site' GROUP BY visit_id) visits`, { vars: { site } }));
}

try {
  for (const db of [full, sample, single]) {
    sql(admin, 'CREATE DATABASE ' + db + ' TEMPLATE template0');
    created.push(db);
    for (const path of migrations.slice(0, 4)) sql(db, upstream.get(path), { atomic: true });
  }
  sql(full, readFileSync(join(example, 'seed.sql'), 'utf8'), {
    atomic: true, vars: { site, other_site: otherSite, name: website.name, domain: website.domain },
  });
  const all = events(full);
  const selected = events(full, "website_id=:'site'", { site });
  const invalid = events(full, 'created_at IS NULL');
  assert.equal(all.length, 7);
  assert.equal(selected.length, 4);
  assert.deepEqual(invalid.map(row => row.event_id), [missingTime]);
  const catalog = jsonFile('catalog', cli(sample, 'catalog', 'public'));
  const scope = jsonFile('scope', {
    tables: [{ name: 'website_event', columns: [
      'created_at', 'event_id', 'event_name', 'event_type', 'page_title', 'referrer_domain',
      'referrer_path', 'referrer_query', 'session_id', 'url_path', 'url_query', 'website_id',
    ] }],
    roots: [{ table: 'website_event', keys: [[firstEvent]] }], follow: [], masks: [], max_rows: 8,
  });
  const base = jsonFile('base', cli(sample, 'recipe', catalog, scope));
  const good = captureAndRestore('website', sample, base,
    { column: 'website_id', operator: 'eq', values: [site] }, selected);
  const bad = captureAndRestore('null-time', single, base,
    { column: 'created_at', operator: 'null', values: [] }, invalid);

  const fullFailure = reproduceFailure(full);
  const singleFailure = reproduceFailure(single);
  // This timestamp belongs only to our synthetic fixture.
  for (const db of [full, single]) {
    assert.equal(sql(db, `UPDATE website_event SET created_at='2024-06-01 11:00:00+00'
      WHERE event_id=:'id' AND created_at IS NULL RETURNING event_id`, { vars: { id: missingTime } }), missingTime);
  }
  for (const db of [sample, full, single]) upgradeAndVerify(db);
  const groups = visitGroups(sample);
  assert.deepEqual(groups, [['/landing', '/pricing'], ['/signup'], ['/help']]);
  assert.deepEqual(groups, visitGroups(full));
  console.log(JSON.stringify({
    upstream_commit: lock.commit, migration: '05_add_visit_id', postgres: sql(full, 'SHOW server_version'),
    timezone: sql(full, 'SHOW TimeZone'), full_events: all.length,
    website_branch: good, null_time_branch: bad, selected_visit_groups_in_both: groups,
    full_failure_sqlstate: fullFailure, one_event_failure_sqlstate: singleFailure,
    failed_migrations_rolled_back: true, visit_id_not_null: true, valid_new_indexes: 2,
    repaired_fixture_migration: 'passed',
  }, null, 2));
} finally {
  try {
    for (const db of created) sql(admin, 'DROP DATABASE ' + db);
  } finally {
    rmSync(files, { recursive: true, force: true });
  }
}
