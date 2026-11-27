import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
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

function exec(exe, args, { input, env, failure = false, status = 0 } = {}) {
  const out = spawnSync(exe, args, {
    cwd: root, input, encoding: 'utf8', timeout: 60_000, windowsHide: true,
    env: { ...process.env, PGCLIENTENCODING: 'UTF8', ...env },
  });
  if (out.error) throw out.error;
  const description = `${exe} ${args.join(' ')}\n${out.stderr}`;
  if (failure) assert.equal(out.status, 1, description);
  else assert.equal(out.status, status, description);
  return failure ? out.stderr : out.stdout.trim();
}

function sql(db, input) {
  return exec(psqlPath, ['-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', `--dbname=${db}`], { input });
}
function cli(args, opts) {
  return exec(process.execPath, ['bin/moonbranch.mjs', ...args], opts);
}

function checkInheritance(source, target) {
  const env = { MOONBRANCH_SOURCE: source, MOONBRANCH_TARGET: target };
  const recipe = join(dir, 'inheritance-recipe.json');
  const branch = join(dir, 'inheritance-before.json');
  const rejected = join(dir, 'inheritance-rejected.json');
  for (const database of [source, target]) {
    sql(database, `CREATE SCHEMA family;
      CREATE TABLE family.parent (id integer PRIMARY KEY);
      CREATE TABLE family.child (id integer PRIMARY KEY);`);
  }
  sql(source, 'INSERT INTO family.child VALUES (42)');
  writeFileSync(recipe, JSON.stringify({
    version: 1, schema: 'family', max_rows: 1, follow: [], masks: [],
    tables: [{ name: 'child', columns: ['id'], key: ['id'], foreign_keys: [] }],
    roots: [{ table: 'child', keys: [['42']] }],
  }));
  cli(['capture', recipe, branch], { env });
  const eligibility = () => JSON.parse(cli(['catalog', 'family'], { env })).tables
    .map(({ name, eligible }) => [name, eligible]);
  for (const database of [source, target]) {
    sql(database, 'ALTER TABLE family.child INHERIT family.parent');
  }
  assert.deepEqual(eligibility(), [['child', false], ['parent', false]]);
  for (const mode of [[], ['--scan']]) {
    assert.match(cli(['capture', ...mode, recipe, rejected], { env, failure: true }), /SQLSTATE P0001/);
    assert.equal(existsSync(rejected), false);
  }
  for (const action of ['rehearse', 'restore']) {
    assert.match(cli([action, branch], { env, failure: true }), /SQLSTATE P0001/);
    assert.equal(sql(target, 'SELECT count(*) FROM family.child'), '0');
  }
  sql(source, 'ALTER TABLE family.child NO INHERIT family.parent');
  assert.deepEqual(eligibility(), [['child', true], ['parent', true]]);
  cli(['capture', recipe, rejected], { env });
  assert.deepEqual(readFileSync(rejected), readFileSync(branch));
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
  checkInheritance(source, target);
  const branch = join(dir, 'branch.json'), second = join(dir, 'second.json');
  const recipe = 'examples/shop/recipe.json';
  const env = { MOONBRANCH_SOURCE: source, MOONBRANCH_TARGET: target };
  const output = JSON.parse(cli(['capture', recipe, branch], { env }));
  assert.deepEqual(output.rows, { items: 2, orders: 1, customers: 1 });
  cli(['capture', recipe, second], { env });
  const contents = readFileSync(branch, 'utf8');
  const baselineCatalog = join(dir, 'source-catalog.json');
  const targetCatalog = join(dir, 'target-catalog.json');
  const scopeFile = join(dir, 'scope.json');
  const builtRecipe = join(dir, 'generated-recipe.json');
  const authored = JSON.parse(readFileSync(join(root, recipe), 'utf8'));
  const policy = join(dir, 'policy.json');
  const policyTables = authored.tables.map(table => ({
    name: table.name, max_rows: table.name === 'items' ? 2 : 1,
    columns: table.columns.map(name => ({
      name, handling: name === 'email' ? 'replace' : name === 'contact_note' ? 'null' : 'allow',
      reason: 'Reviewed test fixture field',
    })),
  }));
  const policyBody = { version: 1, require_classification: true, allow_root_identifiers: true, tables: policyTables };
  writeFileSync(policy, JSON.stringify(policyBody));
  assert.equal(JSON.parse(cli(['check-policy', recipe, policy])).allowed, true);
  assert.equal(JSON.parse(cli(['audit', branch, policy])).allowed, true);
  const annotatedRecipe = join(dir, 'annotated-recipe.json');
  const annotated = structuredClone(authored);
  annotated.tables[0].comment = 'local annotation';
  writeFileSync(annotatedRecipe, JSON.stringify(annotated));
  for (const mode of [[], ['--scan'], ['--policy', policy]]) {
    const destination = join(dir, 'annotated-output.json');
    assert.match(cli(['capture', ...mode, annotatedRecipe, destination], { env, failure: true }), /undeclared fields/);
    assert.equal(existsSync(destination), false);
  }
  const legacy = join(dir, 'annotated-v1.branch.json');
  for (const location of ['envelope', 'payload', 'spec', 'data']) {
    const old = JSON.parse(contents);
    const object = location === 'envelope' ? old : location === 'payload' ? old.payload : old.payload[location];
    object.comment = 'local annotation';
    old.sha256 = createHash('sha256').update(JSON.stringify(old.payload)).digest('hex');
    writeFileSync(legacy, JSON.stringify(old));
    assert.match(cli(['audit', legacy, policy], { failure: true }), /undeclared fields/);
  }
  const cleaned = join(dir, 'cleaned.branch.json');
  cli(['normalize', legacy, cleaned]);
  assert.equal(JSON.parse(cli(['audit', cleaned, policy])).allowed, true);
  const audited = join(dir, 'audited.json');
  cli(['capture', '--policy', policy, recipe, audited], { env });
  assert.equal(readFileSync(audited, 'utf8'), contents);
  policyTables[0].max_rows = 1;
  writeFileSync(policy, JSON.stringify(policyBody));
  assert.match(cli(['capture', '--policy', policy, recipe, join(dir, 'denied.json')], { env, failure: true }), /no artifact was written/);
  policyTables[0].columns[0].handling = 'deny';
  writeFileSync(policy, JSON.stringify(policyBody));
  assert.match(cli(['capture', '--policy', policy, recipe, join(dir, 'rejected.json')], { env, failure: true }), /recipe did not pass/);
  const catalog = JSON.parse(cli(['catalog', 'shop'], { env }));
  const child = catalog.tables.find(table => table.name === 'items');
  const customers = catalog.tables.find(table => table.name === 'customers');
  assert.deepEqual(customers.primary_key, ['id']);
  assert.deepEqual(child.foreign_keys[0].columns, ['tenant', 'order_id']);
  assert.deepEqual(JSON.parse(cli(['review-scope', recipe])).reachable_from_roots.sort(), ['customers', 'items', 'orders']);
  writeFileSync(baselineCatalog, JSON.stringify(catalog));
  writeFileSync(scopeFile, JSON.stringify({
    tables: authored.tables.map(({ name, columns }) => ({ name, columns })),
    roots: authored.roots, masks: authored.masks, max_rows: authored.max_rows,
    follow: authored.follow.map(edge => ({
      child: edge.child, constraint: catalog.tables.find(table => table.name === edge.child).foreign_keys[edge.foreign_key].name,
    })),
  }));
  const generated = JSON.parse(cli(['recipe', baselineCatalog, scopeFile]));
  assert.deepEqual(generated, authored);
  writeFileSync(builtRecipe, JSON.stringify(generated));
  const preflight = JSON.parse(cli(['preflight', builtRecipe, baselineCatalog]));
  assert.equal(preflight.compatible, true);
  assert.ok(preflight.findings.some(issue => issue.code === 'follow-index' && issue.table === 'items'));
  sql(failing, `ALTER TABLE shop.orders ADD COLUMN required_note text NOT NULL;`);
  writeFileSync(targetCatalog, cli(['catalog', 'shop'], { env: { ...env, MOONBRANCH_SOURCE: failing } }));
  const drift = JSON.parse(cli(['schema-diff', builtRecipe, baselineCatalog, targetCatalog], { status: 2 }));
  assert.equal(drift.compatible, false);
  assert.ok(drift.changes.some(issue => issue.code === 'required-column-omitted'));
  sql(failing, `ALTER TABLE shop.orders DROP COLUMN required_note;`);
  sql(failing, 'ALTER TABLE shop.items ALTER COLUMN sku TYPE varchar(3);');
  writeFileSync(targetCatalog, cli(['catalog', 'shop'], { env: { ...env, MOONBRANCH_SOURCE: failing } }));
  const typeGuard = JSON.parse(cli(['guard-types', branch, baselineCatalog, targetCatalog], { status: 2 }));
  assert.ok(typeGuard.findings.some(issue => issue.code === 'target-text-overflow'));
  sql(failing, 'ALTER TABLE shop.items ALTER COLUMN sku TYPE text;');
  writeFileSync(targetCatalog, cli(['catalog', 'shop'], { env: { ...env, MOONBRANCH_SOURCE: target } }));

  const suite = join(dir, 'suite.json'), firstObservation = join(dir, 'baseline-observation.json');
  const secondObservation = join(dir, 'candidate-observation.json');
  writeFileSync(suite, JSON.stringify({ version: 1, cases: [{ name: 'items_by_tenant', table: 'items',
    filters: [], group_by: ['tenant'], measure: 'count', column: '', max_groups: 8 }] }));
  const observed = cli(['observe', branch, suite], { env });
  writeFileSync(firstObservation, observed);
  writeFileSync(secondObservation, cli(['observe', branch, suite], { env: { ...env, MOONBRANCH_TARGET: failing } }));
  assert.deepEqual(JSON.parse(observed).probes.results[0].groups, [{ key: ['eu'], value: '2' }]);
  assert.equal(JSON.parse(cli(['observation-diff', recipe, firstObservation, secondObservation])).passed, true);
  assert.equal(sql(target, 'SELECT count(*) FROM shop.items;'), '0');
  const firstProbe = join(dir, 'first-probe.json'), secondProbe = join(dir, 'second-probe.json');
  writeFileSync(firstProbe, cli(['probe', recipe, suite], { env }));
  writeFileSync(secondProbe, cli(['probe', recipe, suite], { env: { ...env, MOONBRANCH_TARGET: failing } }));
  assert.equal(JSON.parse(cli(['probe-diff', recipe, firstProbe, secondProbe])).passed, true);

  const csv = join(dir, 'csv.json'), csvRestored = join(dir, 'csv-restored.json');
  cli(['export-csv', branch, csv]);
  assert.match(cli(['import-csv', annotatedRecipe, csv, csvRestored], { failure: true }), /undeclared fields/);
  assert.equal(existsSync(csvRestored), false);
  cli(['import-csv', recipe, csv, csvRestored]);
  assert.equal(readFileSync(csvRestored, 'utf8'), contents);
  const normalized = join(dir, 'normalized.json'), normalizedAgain = join(dir, 'normalized-again.json');
  cli(['normalize', branch, normalized]);
  cli(['normalize', normalized, normalizedAgain]);
  assert.equal(readFileSync(normalized, 'utf8'), readFileSync(normalizedAgain, 'utf8'));
  const projection = join(dir, 'projection.json'), projected = join(dir, 'projected.json');
  writeFileSync(projection, JSON.stringify({
    version: 1, max_rows: 8, roots: authored.roots,
    tables: [{ name: 'orders', columns: ['tenant', 'id', 'customer_id'] }, { name: 'customers', columns: ['id'] }],
  }));
  cli(['project', branch, projection, projected]);
  const projectedPayload = JSON.parse(readFileSync(projected, 'utf8')).payload;
  assert.deepEqual(Object.keys(projectedPayload.data.tables), ['orders', 'customers']);
  assert.deepEqual(Object.keys(projectedPayload.data.tables.orders[0]), ['tenant', 'id', 'customer_id']);
  assert.deepEqual(projectedPayload.spec.masks, []);
  const goalFile = join(dir, 'coverage.json'), rulesFile = join(dir, 'relationships.json');
  writeFileSync(goalFile, JSON.stringify({ version: 1, requirements: [
    { id: 'two_per_order', table: 'items', kind: 'fanout', columns: [], examples: [], minimum: 2, foreign_key: 0 },
    { id: 'missing_example', table: 'items', kind: 'examples', columns: ['sku'], examples: [['not-in-branch']], minimum: 1 },
  ] }));
  const coverage = JSON.parse(cli(['coverage', branch, goalFile], { status: 2 }));
  assert.deepEqual(coverage.measures.map(m => m.covered), [true, false]);
  writeFileSync(rulesFile, JSON.stringify({ version: 1, rules: [{ id: 'item_pair', child: 'items',
    foreign_key: 0, min_children: 2, max_children: 2, root_parents_only: true, child_matches: [], parent_matches: [] }] }));
  assert.equal(JSON.parse(cli(['relationships', branch, rulesFile])).passed, true);
  const estimate = join(dir, 'replay-limit.json');
  writeFileSync(estimate, JSON.stringify({ version: 1, max_rows: 4, max_statements: 3,
    max_statement_rows: 2, max_payload_characters: '1000' }));
  assert.equal(JSON.parse(cli(['estimate-replay', branch, targetCatalog, estimate])).permitted, true);

  const selection = join(dir, 'selection.json');
  writeFileSync(selection, JSON.stringify({ version: 1, queries: [{
    table: 'orders', all: [{ column: 'tenant', operator: 'eq', values: ['eu'] }],
    order: [{ column: 'id', direction: 'desc', nulls: 'last' }], limit: 2,
  }] }));
  const frozen = JSON.parse(cli(['select-roots', recipe, selection], { env }));
  assert.deepEqual(frozen.roots, [{ table: 'orders', keys: [['eu', '43'], ['eu', '42']] }]);
  const derived = join(dir, 'derived.json'), frozenRecipe = join(dir, 'frozen.json');
  writeFileSync(frozenRecipe, JSON.stringify(frozen));
  cli(['capture', frozenRecipe, derived], { env });
  const reduction = join(dir, 'reduction.json'), reduced = join(dir, 'reduced.json');
  writeFileSync(reduction, JSON.stringify({ version: 1, max_trials: 16, preserve: ['two_items'],
    contract: { version: 1, rules: [{ id: 'two_items', table: 'items', kind: 'rows', columns: [], values: [], min: 2 }] } }));
  cli(['reduce', derived, reduction, reduced]);
  assert.deepEqual(JSON.parse(readFileSync(reduced, 'utf8')).payload.spec.roots, [{ table: 'orders', keys: [['eu', '42']] }]);
  const groups = join(dir, 'groups.json');
  writeFileSync(groups, JSON.stringify(frozen.roots[0].keys.map((key, pos) => ({
    name: `case_${pos}`, max_rows: 8, roots: [{ table: 'orders', keys: [key] }],
  }))));
  const cases = JSON.parse(cli(['partition', derived, groups]));
  const firstCase = join(dir, 'case1.json'), secondCase = join(dir, 'case2.json'), composed = join(dir, 'composed.json');
  writeFileSync(firstCase, JSON.stringify(cases[0].artifact));
  writeFileSync(secondCase, JSON.stringify(cases[1].artifact));
  cli(['compose', '8', composed, firstCase, secondCase]);
  assert.deepEqual(JSON.parse(readFileSync(composed, 'utf8')).payload.data, JSON.parse(readFileSync(derived, 'utf8')).payload.data);

  const rekey = join(dir, 'rekey.json'), rekeyed = join(dir, 'rekeyed.json');
  writeFileSync(rekey, JSON.stringify({ version: 1, tables: [{ table: 'customers', first: 100, prefix: '' }] }));
  cli(['rekey', branch, rekey, baselineCatalog, rekeyed]);
  const rekeyData = JSON.parse(readFileSync(rekeyed, 'utf8')).payload.data.tables;
  assert.equal(rekeyData.customers[0].id, '100');
  assert.equal(rekeyData.orders[0].customer_id, '100');
  cli(['rehearse', rekeyed], { env });

  const lineage = JSON.parse(cli(['explain', branch]));
  assert.deepEqual(lineage.tables.map(t => [t.table, t.roots, t.descendants, t.dependencies]),
    [['items', 0, 2, 0], ['orders', 1, 0, 0], ['customers', 0, 0, 1]]);
  const comparison = JSON.parse(cli(['diff', branch, second]));
  assert.equal(comparison.comparable, true);
  assert.equal(comparison.tables.find(table => table.table === 'items').unchanged, 2);
  const leftBranch = join(dir, 'left.json'), rightBranch = join(dir, 'right.json');
  const overlapBranch = join(dir, 'overlap.json'), mergedBranch = join(dir, 'merged.json');
  const patch = join(dir, 'patch.json'), applied = join(dir, 'applied.json'), reverted = join(dir, 'reverted.json');
  sql(source, "UPDATE shop.items SET sku = 'left edit' WHERE id = 11");
  cli(['capture', recipe, leftBranch], { env });
  sql(source, "UPDATE shop.items SET sku = 'right overlap' WHERE id = 11");
  cli(['capture', recipe, overlapBranch], { env });
  sql(source, "UPDATE shop.items SET sku = 'Alice''s 茶' WHERE id = 11; UPDATE shop.items SET sku = 'right edit' WHERE id = 12");
  cli(['capture', recipe, rightBranch], { env });
  const changed = JSON.parse(cli(['diff', branch, rightBranch]));
  assert.deepEqual(changed.tables.find(table => table.table === 'items').columns, { sku: 1 });
  const edits = join(dir, 'edits.json'), edited = join(dir, 'edited.json');
  writeFileSync(edits, JSON.stringify({ version: 1, edits: [{
    table: 'items', action: 'update', key: ['11'], expected: { sku: "Alice's 茶" }, values: { sku: 'left edit' },
  }] }));
  cli(['edit', branch, edits, edited]);
  assert.equal(readFileSync(edited, 'utf8'), readFileSync(leftBranch, 'utf8'));
  cli(['edit', edited, edits, join(dir, 'stale.json')], { failure: true });
  const budget = join(dir, 'budget.json');
  const limits = { version: 1, allow_scope_change: false, tables: [{ table: 'items',
    max_added: 0, max_removed: 0, max_modified: 1, allowed_columns: ['sku'],
    column_budgets: [{ column: 'sku', max_changed: 1 }] }] };
  writeFileSync(budget, JSON.stringify(limits));
  assert.equal(JSON.parse(cli(['baseline', branch, rightBranch, budget])).passed, true);
  cli(['make-delta', branch, rightBranch, patch]);
  cli(['apply-delta', branch, patch, applied]);
  assert.equal(readFileSync(applied, 'utf8'), readFileSync(rightBranch, 'utf8'));
  cli(['apply-delta', applied, patch, reverted, '--reverse']);
  assert.equal(readFileSync(reverted, 'utf8'), contents);
  assert.match(cli(['apply-delta', leftBranch, patch, join(dir, 'wrong-base.json')], { failure: true }), /base artifact digest/);
  cli(['merge', branch, leftBranch, rightBranch, mergedBranch]);
  assert.deepEqual(JSON.parse(readFileSync(mergedBranch, 'utf8')).payload.data.tables.items.map(row => row.sku),
    ['left edit', 'right edit']);
  const conflict = JSON.parse(cli(['merge', branch, leftBranch, overlapBranch, join(dir, 'conflict.json')], { status: 2 }));
  assert.deepEqual(conflict.conflicts, [{ table: 'items', kind: 'concurrent-update', count: 1, columns: ['sku'] }]);
  sql(source, "UPDATE shop.items SET sku = E'multi\\nline\\\\SKU' WHERE id = 12");
  const contract = join(dir, 'contract.json');
  const rule = { id: 'item_count', table: 'items', kind: 'rows', columns: [], values: [] };
  writeFileSync(contract, JSON.stringify({ version: 1, rules: [{ ...rule, min: 2, max: 2 }] }));
  assert.equal(JSON.parse(cli(['contract', branch, contract])).passed, true);
  writeFileSync(contract, JSON.stringify({ version: 1, rules: [{ ...rule, min: 3 }] }));
  assert.equal(JSON.parse(cli(['contract', branch, contract], { status: 2 })).checks[0].observed, 2);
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

  const receipt = join(dir, 'receipt.json'), planFile = join(dir, 'plan.json');
  const replayed = JSON.parse(cli(['rehearse', branch], { env }));
  assert.equal(replayed.status, 'checked-and-rolled-back');
  writeFileSync(receipt, JSON.stringify(replayed));
  writeFileSync(planFile, JSON.stringify({ version: 1, name: 'shop_replay', contracts: [],
    maximum_depth: 1, rehearsal_required: true, budget: limits }));
  assert.equal(JSON.parse(cli(['regression', branch, planFile, '--baseline', branch, '--receipt', receipt])).passed, true);
  assert.equal(JSON.parse(cli(['regression', branch, planFile, '--baseline', branch], { status: 2 })).stages.at(-1).status, 'missing');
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

  for (const database of [source, target]) {
    sql(database, `CREATE TABLE shop.left_side (id integer PRIMARY KEY, r integer);
      CREATE TABLE shop.right_side (id integer PRIMARY KEY, l integer REFERENCES shop.left_side);
      ALTER TABLE shop.left_side ADD FOREIGN KEY (r) REFERENCES shop.right_side;`);
  }
  sql(source, `INSERT INTO shop.left_side VALUES (1, NULL);
    INSERT INTO shop.right_side VALUES (2, 1);
    INSERT INTO shop.left_side VALUES (3, 2);`);
  const orderedSpec = {
    version: 1, schema: 'shop', max_rows: 3, masks: [], follow: [],
    tables: [
      { name: 'left_side', columns: ['id', 'r'], key: ['id'],
        foreign_keys: [{ columns: ['r'], parent: 'right_side', references: ['id'] }] },
      { name: 'right_side', columns: ['id', 'l'], key: ['id'],
        foreign_keys: [{ columns: ['l'], parent: 'left_side', references: ['id'] }] },
    ],
    roots: [{ table: 'left_side', keys: [['3']] }],
  };
  const orderedRecipe = join(dir, 'ordered-recipe.json');
  const orderedArtifact = join(dir, 'ordered-branch.json');
  writeFileSync(orderedRecipe, JSON.stringify(orderedSpec));
  cli(['capture', orderedRecipe, orderedArtifact], { env });
  cli(['rehearse', orderedArtifact], { env, failure: true });
  writeFileSync(targetCatalog, cli(['catalog', 'shop'], { env: { ...env, MOONBRANCH_SOURCE: target } }));
  const plan = JSON.parse(cli(['plan-replay', orderedArtifact, targetCatalog]));
  assert.deepEqual(plan.batches, [{ table: 'left_side', size: 1 }, { table: 'right_side', size: 1 }, { table: 'left_side', size: 1 }]);
  cli(['rehearse', orderedArtifact, '--ordered'], { env });
  assert.equal(sql(target, 'SELECT count(*) FROM shop.left_side;'), '0');
  cli(['restore', orderedArtifact, '--ordered'], { env });
  assert.equal(sql(target, 'SELECT count(*) FROM shop.left_side;'), '2');

  sql(source, 'ALTER TABLE shop.orders ADD COLUMN related bigint REFERENCES shop.customers;');
  assert.match(cli(['capture', recipe, join(dir, 'drift.json')], { env, failure: true }), /PostgreSQL capture failed/);
  console.log('PostgreSQL integration passed: both capture paths, cycles, budgets, masking, rehearsal, restore, rollback, drift and tamper check.');
} finally {
  for (const database of made) sql(admin, `DROP DATABASE ${database};`);
  rmSync(dir, { recursive: true, force: true });
}
