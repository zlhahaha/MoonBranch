#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { linkSync, readFileSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const engineFile = fileURLToPath(new URL('../_build/js/release/build/cmd/main/main.js', import.meta.url));
const limit = 64 * 1024 * 1024;
const usage = `MoonBranch — portable PostgreSQL test data

  moonbranch capture <recipe.json> <branch.json>   MOONBRANCH_SOURCE=<dbname or conninfo>
  moonbranch capture --scan <recipe.json> <branch.json>   use the bounded reference scanner
  moonbranch verify <branch.json>
  moonbranch restore <branch.json>                 MOONBRANCH_TARGET=moonbranch_<name>
  moonbranch rehearse <branch.json>                exercise restore checks, then roll back
  moonbranch restore|rehearse <branch.json> --ordered
  moonbranch plan-replay <branch.json> <target-catalog.json>
  moonbranch catalog <schema>                      inspect MOONBRANCH_SOURCE metadata
  moonbranch recipe <catalog.json> <scope.json>    build a recipe without widening scope
  moonbranch select-roots <recipe.json> <selection.json>
  moonbranch preflight <recipe.json> <catalog.json> [--target]
  moonbranch review-scope <recipe.json>
  moonbranch normalize-recipe <recipe.json>
  moonbranch normalize <branch.json> <normalized.json>
  moonbranch schema-diff <recipe.json> <baseline-catalog.json> <candidate-catalog.json>
  moonbranch diff <baseline.json> <candidate.json>
  moonbranch baseline <baseline.json> <candidate.json> <budget.json>
  moonbranch regression <branch.json> <plan.json> [--baseline file] [--catalog file] [--receipt file]
  moonbranch make-delta <baseline.json> <candidate.json> <delta.json>
  moonbranch apply-delta <base.json> <delta.json> <result.json> [--reverse]
  moonbranch merge <base.json> <left.json> <right.json> <result.json>
  moonbranch edit <base.json> <edits.json> <result.json>
  moonbranch rekey <base.json> <rules.json> <catalog.json> <result.json>
  moonbranch partition <base.json> <groups.json>
  moonbranch project <base.json> <projection.json> <result.json>
  moonbranch compose <max-rows> <result.json> <branch.json> [more branches...]
  moonbranch export-csv <branch.json> <csv-bundle.json>
  moonbranch import-csv <recipe.json> <csv-bundle.json> <branch.json>
  moonbranch coverage <branch.json> <goal.json>
  moonbranch relationships <branch.json> <rules.json>
  moonbranch estimate-replay <branch.json> <target-catalog.json> <limits.json>
  moonbranch guard-types <branch.json> <source-catalog.json> <target-catalog.json>
  moonbranch reduce <branch.json> <goal.json> <reduced.json>
  moonbranch observe <branch.json> <suite.json>   rehearse and probe in one transaction
  moonbranch observation-diff <recipe.json> <baseline.json> <candidate.json>
  moonbranch probe <recipe.json> <suite.json>      MOONBRANCH_TARGET=moonbranch_<name>
  moonbranch probe-diff <recipe.json> <baseline.json> <candidate.json>
  moonbranch explain <branch.json>                 summarize why rows were included
  moonbranch contract <branch.json> <contract.json>
  moonbranch check-policy <recipe.json> <policy.json>
  moonbranch audit <branch.json> <policy.json>
  moonbranch capture --policy <policy.json> <recipe.json> <branch.json>

Run with: node bin/moonbranch.mjs <command> ...
Build first: moon build --target js --release cmd/main`;

function execute(command, args, input, label, diagnostic = 'none') {
  const result = spawnSync(command, args, {
    input, encoding: 'utf8', maxBuffer: limit, timeout: 180_000, windowsHide: true,
    env: { ...process.env, PGCLIENTENCODING: 'UTF8', PGCONNECT_TIMEOUT: '5' },
  });
  if (result.error) throw Error(`${label}: ${result.error.code ?? 'process error'}`);
  if (result.status !== 0) {
    const state = result.stderr.match(/^ERROR:\s+([A-Z0-9]{5})\s*$/m)?.[1];
    const detail = diagnostic === 'engine'
      ? `: ${result.stderr.trim() || 'engine did not return details'}`
      : diagnostic === 'sqlstate' && state ? `; SQLSTATE ${state}` : '';
    throw Error(`${label} failed (exit ${result.status ?? result.signal})${detail}`);
  }
  return result.stdout.trim();
}

function engine(action, payload) {
  return execute(process.execPath, [engineFile, action], JSON.stringify(payload), 'MoonBit engine', 'engine');
}

function psql(database, sql, label) {
  const executable = process.env.MOONBRANCH_PSQL || 'psql';
  return execute(executable, ['-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1',
    '-v', 'VERBOSITY=sqlstate', `--dbname=${database}`], sql, label, 'sqlstate');
}

function readJson(path, label) {
  if (statSync(path).size > limit) throw Error(`${label} exceeds 64 MiB`);
  try { return JSON.parse(readFileSync(path, 'utf8')); }
  catch (error) {
    if (error instanceof SyntaxError) throw Error(`${label} is not valid JSON`);
    throw error;
  }
}

function sha256(payload) {
  return createHash('sha256').update(JSON.stringify(payload), 'utf8').digest('hex');
}

function writeNew(path, content) {
  if (Buffer.byteLength(content) > limit) throw Error('branch exceeds 64 MiB');
  const dest = resolve(path);
  const temp = join(dirname(dest), `.moonbranch-${randomUUID()}.tmp`);
  writeFileSync(temp, content, { flag: 'wx', mode: 0o600 });
  try { linkSync(temp, dest); }
  finally { unlinkSync(temp); }
}

function loadBranch(path, { audit = false } = {}) {
  const artifact = readJson(path, 'branch');
  if (artifact?.format !== 'moonbranch/v1' || !artifact.payload ||
      artifact.sha256 !== sha256(artifact.payload)) {
    throw Error('invalid branch format or SHA-256 mismatch');
  }
  if (audit && (Object.keys(artifact).some(key => !['format', 'sha256', 'payload'].includes(key)) ||
      Object.keys(artifact.payload).some(key => !['spec', 'data'].includes(key)) ||
      Object.keys(artifact.payload.data ?? {}).some(key => key !== 'tables'))) {
    throw Error('branch contains undeclared fields');
  }
  engine('verify', artifact.payload);
  return artifact;
}

function saveBranch(path, payload) {
  const artifact = { format: 'moonbranch/v1', sha256: sha256(payload), payload };
  writeNew(path, `${JSON.stringify(artifact)}\n`);
  show(artifact);
}

function show(artifact) {
  const rows = {};
  for (const [table, values] of Object.entries(artifact.payload.data.tables)) {
    Object.defineProperty(rows, table, { value: values.length, enumerable: true });
  }
  console.log(JSON.stringify({ sha256: artifact.sha256, rows }));
}

function main([command, ...args]) {
  if (command === '--help' || (command === undefined && args.length === 0)) {
    console.log(usage);
    return;
  }
  if (command === 'catalog' && args.length === 1) {
    const database = process.env.MOONBRANCH_SOURCE;
    if (!database) throw Error('set MOONBRANCH_SOURCE to a database or connection string');
    const sql = engine('catalog-sql', { schema: args[0] });
    console.log(JSON.stringify(JSON.parse(psql(database, sql, 'PostgreSQL catalog')), null, 2));
    return;
  }
  if (command === 'recipe' && args.length === 2) {
    const result = engine('recipe', { catalog: readJson(args[0], 'catalog'), scope: readJson(args[1], 'scope') });
    console.log(JSON.stringify(JSON.parse(result), null, 2));
    return;
  }
  if (command === 'select-roots' && args.length === 2) {
    const database = process.env.MOONBRANCH_SOURCE;
    if (!database) throw Error('set MOONBRANCH_SOURCE to a database or connection string');
    const spec = readJson(args[0], 'recipe');
    const selection = readJson(args[1], 'root selection');
    const query = engine('select-roots-sql', { spec, selection });
    const roots = JSON.parse(psql(database, query, 'PostgreSQL root selection'));
    console.log(JSON.stringify(JSON.parse(engine('freeze-roots', { spec, roots })), null, 2));
    return;
  }
  if (command === 'preflight' && (args.length === 2 || args.length === 3 && args[2] === '--target')) {
    const report = JSON.parse(engine('preflight', {
      spec: readJson(args[0], 'recipe'), catalog: readJson(args[1], 'catalog'), target: args.length === 3,
    }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.compatible) process.exitCode = 2;
    return;
  }
  if ((command === 'review-scope' || command === 'normalize-recipe') && args.length === 1) {
    const report = engine(command, { spec: readJson(args[0], 'recipe') });
    console.log(JSON.stringify(JSON.parse(report), null, 2));
    return;
  }
  if (command === 'normalize' && args.length === 2) {
    const payload = JSON.parse(engine(command, loadBranch(args[0]).payload));
    saveBranch(args[1], payload);
    return;
  }
  if (command === 'diff' && args.length === 2) {
    const report = JSON.parse(engine('diff', { ...loadBranch(args[0]).payload, candidate: loadBranch(args[1]).payload }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.comparable) process.exitCode = 2;
    return;
  }
  if (command === 'baseline' && args.length === 3) {
    const report = JSON.parse(engine(command, { ...loadBranch(args[0]).payload,
      candidate: loadBranch(args[1]).payload, budget: readJson(args[2], 'budget') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.passed) process.exitCode = 2;
    return;
  }
  if (command === 'regression' && args.length >= 2) {
    const branch = loadBranch(args[0]);
    const input = { ...branch.payload, digest: branch.sha256, plan: readJson(args[1], 'regression plan') };
    for (let i = 2; i < args.length; i += 2) {
      const kind = args[i].slice(2);
      if (!['baseline', 'catalog', 'receipt'].includes(kind) || !args[i].startsWith('--') || !args[i + 1] || Object.hasOwn(input, kind)) {
        throw Error('invalid or repeated regression evidence argument');
      }
      input[kind] = kind === 'baseline' ? loadBranch(args[i + 1]).payload : readJson(args[i + 1], kind);
    }
    const report = JSON.parse(engine(command, input));
    console.log(JSON.stringify(report, null, 2));
    if (!report.passed) process.exitCode = 2;
    return;
  }
  if (command === 'make-delta' && args.length === 3) {
    const before = loadBranch(args[0]), after = loadBranch(args[1]);
    const delta = JSON.parse(engine(command, { ...before.payload, candidate: after.payload }));
    const payload = { before: before.sha256, after: after.sha256, recipes: [before.payload.spec, after.payload.spec], delta };
    writeNew(args[2], `${JSON.stringify({ format: 'moonbranch/delta-v1', sha256: sha256(payload), payload })}\n`);
    console.log(JSON.stringify({ changed_tables: delta.tables.length }));
    return;
  }
  if (command === 'apply-delta' && (args.length === 3 || args.length === 4 && args[3] === '--reverse')) {
    const base = loadBranch(args[0]), patch = readJson(args[1], 'delta');
    if (patch?.format !== 'moonbranch/delta-v1' || !patch.payload || patch.sha256 !== sha256(patch.payload)) {
      throw Error('invalid delta or SHA-256 mismatch');
    }
    const reverse = args.length === 4;
    const expected = reverse ? patch.payload.after : patch.payload.before;
    const desired = reverse ? patch.payload.before : patch.payload.after;
    if (base.sha256 !== expected) throw Error('delta does not match base artifact digest');
    const result = JSON.parse(engine(command, { ...base.payload, delta: patch.payload.delta, reverse }));
    result.spec = patch.payload.recipes?.[reverse ? 0 : 1];
    if (sha256(result) !== desired) throw Error('delta result does not match expected digest');
    saveBranch(args[2], result);
    return;
  }
  if (command === 'merge' && args.length === 4) {
    const [base, left, right] = args.slice(0, 3).map(loadBranch);
    if ([left, right].some(input => sha256(input.payload.spec) !== sha256(base.payload.spec))) {
      throw Error('merge requires identical recipes');
    }
    const result = JSON.parse(engine(command, { ...base.payload, left: left.payload.data, right: right.payload.data }));
    if (!result.merged) {
      console.log(JSON.stringify({ merged: false, conflicts: result.conflicts }, null, 2));
      process.exitCode = 2;
    } else {
      saveBranch(args[3], { spec: base.payload.spec, data: result.data });
    }
    return;
  }
  if (command === 'edit' && args.length === 3) {
    const { payload } = loadBranch(args[0]);
    const data = JSON.parse(engine(command, { ...payload, edits: readJson(args[1], 'fixture edits') }));
    saveBranch(args[2], { spec: payload.spec, data });
    return;
  }
  if (command === 'rekey' && args.length === 4) {
    const { payload } = loadBranch(args[0]);
    const result = engine(command, { ...payload, rekey: readJson(args[1], 'rekey rules'), catalog: readJson(args[2], 'catalog') });
    saveBranch(args[3], JSON.parse(result));
    return;
  }
  if (command === 'partition' && args.length === 2) {
    const { payload } = loadBranch(args[0]);
    const cases = JSON.parse(engine(command, { ...payload, groups: readJson(args[1], 'case groups') }));
    console.log(JSON.stringify(cases.map(({ name, spec, data }) => {
      const entry = { spec, data };
      return { name, artifact: { format: 'moonbranch/v1', sha256: sha256(entry), payload: entry } };
    })));
    return;
  }
  if (command === 'project' && args.length === 3) {
    const result = engine(command, { ...loadBranch(args[0]).payload, projection: readJson(args[1], 'projection') });
    saveBranch(args[2], JSON.parse(result));
    return;
  }
  if (command === 'compose' && args.length >= 3) {
    if (!/^\d+$/.test(args[0]) || Number(args[0]) > 2147483647) throw Error('invalid max-rows argument');
    const inputs = args.slice(2).map(path => loadBranch(path).payload);
    saveBranch(args[1], JSON.parse(engine(command, { ...inputs[0], branches: inputs.slice(1), limit: Number(args[0]) })));
    return;
  }
  if (command === 'export-csv' && args.length === 2) {
    const files = engine(command, loadBranch(args[0]).payload);
    writeNew(args[1], `${files}\n`);
    return;
  }
  if (command === 'import-csv' && args.length === 3) {
    const spec = readJson(args[0], 'recipe');
    const data = JSON.parse(engine(command, { spec, files: readJson(args[1], 'CSV bundle') }));
    saveBranch(args[2], { spec, data });
    return;
  }
  if (command === 'coverage' && args.length === 2) {
    const report = JSON.parse(engine(command, { ...loadBranch(args[0]).payload, goal: readJson(args[1], 'coverage goal') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.covered) process.exitCode = 2;
    return;
  }
  if (command === 'relationships' && args.length === 2) {
    const report = JSON.parse(engine(command, { ...loadBranch(args[0]).payload, rules: readJson(args[1], 'relationship rules') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.passed) process.exitCode = 2;
    return;
  }
  if (command === 'estimate-replay' && args.length === 3) {
    const report = JSON.parse(engine(command, { ...loadBranch(args[0]).payload,
      catalog: readJson(args[1], 'target catalog'), limits: readJson(args[2], 'replay limits') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.permitted) process.exitCode = 2;
    return;
  }
  if (command === 'guard-types' && args.length === 3) {
    const report = JSON.parse(engine(command, { ...loadBranch(args[0]).payload,
      source: readJson(args[1], 'source catalog'), target: readJson(args[2], 'target catalog') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.compatible) process.exitCode = 2;
    return;
  }
  if (command === 'reduce' && args.length === 3) {
    const branch = loadBranch(args[0]);
    const { spec, data, ...summary } = JSON.parse(engine(command, {
      ...branch.payload, goal: readJson(args[1], 'reduction goal'),
    }));
    saveBranch(args[2], { spec, data });
    console.error(JSON.stringify(summary));
    return;
  }
  if (command === 'observe' && args.length === 2) {
    const db = process.env.MOONBRANCH_TARGET;
    if (!/^moonbranch_[a-z0-9_]+$/.test(db ?? '')) throw Error('set MOONBRANCH_TARGET to a disposable database');
    const branch = loadBranch(args[0]);
    const { spec } = branch.payload;
    const suite = readJson(args[1], 'probe suite');
    const catalog = JSON.parse(psql(db, engine('catalog-sql', { schema: spec.schema }), 'PostgreSQL target catalog'));
    const sql = engine('observe-sql', { ...branch.payload, catalog, suite });
    const observed = JSON.parse(psql(db, sql, 'PostgreSQL observed rehearsal'));
    if (observed.database !== db) throw Error('observed unexpected database');
    console.log(JSON.stringify({
      version: 1, artifact_digest: branch.sha256, catalog,
      rehearsal: { version: 1, sha256: branch.sha256, status: 'checked-and-rolled-back',
        server_version: observed.server_version, database: observed.database },
      probes: { version: 1, suite_digest: sha256(suite), results: observed.results },
    }, null, 2));
    return;
  }
  if (command === 'observation-diff' && args.length === 3) {
    const report = JSON.parse(engine(command, { spec: readJson(args[0], 'recipe'),
      before: readJson(args[1], 'baseline observation'), after: readJson(args[2], 'candidate observation') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.passed) process.exitCode = 2;
    return;
  }
  if (command === 'probe' && args.length === 2) {
    const db = process.env.MOONBRANCH_TARGET;
    if (!/^moonbranch_[a-z0-9_]+$/.test(db ?? '')) throw Error('set MOONBRANCH_TARGET to a disposable database');
    const spec = readJson(args[0], 'recipe'), suite = readJson(args[1], 'probe suite');
    const sql = engine('probe-sql', { spec, suite });
    console.log(JSON.stringify({ suite_digest: sha256({ spec: suite, schema: spec.schema }),
      results: JSON.parse(psql(db, sql, 'PostgreSQL probe')) }, null, 2));
    return;
  }
  if (command === 'probe-diff' && args.length === 3) {
    const before = readJson(args[1], 'baseline observations'), after = readJson(args[2], 'candidate observations');
    if (!before?.suite_digest || before.suite_digest !== after?.suite_digest) throw Error('probe suite digests differ');
    const report = JSON.parse(engine(command, { spec: readJson(args[0], 'recipe'), before: before.results, after: after.results }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.passed) process.exitCode = 2;
    return;
  }
  if (command === 'schema-diff' && args.length === 3) {
    const report = JSON.parse(engine('schema-diff', {
      spec: readJson(args[0], 'recipe'), baseline: readJson(args[1], 'baseline catalog'),
      catalog: readJson(args[2], 'candidate catalog'),
    }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.compatible) process.exitCode = 2;
    return;
  }
  if (command === 'explain' && args.length === 1) {
    console.log(JSON.stringify(JSON.parse(engine('explain', loadBranch(args[0]).payload)), null, 2));
    return;
  }
  if (command === 'plan-replay' && args.length === 2) {
    const input = { ...loadBranch(args[0]).payload, catalog: readJson(args[1], 'target catalog') };
    console.log(JSON.stringify(JSON.parse(engine('plan-replay', input)), null, 2));
    return;
  }
  if (command === 'contract' && args.length === 2) {
    const report = JSON.parse(engine('contract', { ...loadBranch(args[0]).payload, contract: readJson(args[1], 'contract') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.passed) process.exitCode = 2;
    return;
  }
  if ((command === 'check-policy' || command === 'audit') && args.length === 2) {
    const input = command === 'audit' ? loadBranch(args[0], { audit: true }).payload : { spec: readJson(args[0], 'recipe') };
    const report = JSON.parse(engine(command, { ...input, policy: readJson(args[1], 'policy') }));
    console.log(JSON.stringify(report, null, 2));
    if (!report.allowed) process.exitCode = 2;
    return;
  }
  const scan = command === 'capture' && args[0] === '--scan';
  if (scan) args.shift();
  let policy;
  if (command === 'capture' && args[0] === '--policy' && args.length === 4) {
    args.shift();
    policy = readJson(args.shift(), 'policy');
    if (!policy || typeof policy !== 'object' || Array.isArray(policy)) throw Error('policy must be an object');
  }
  if (command === 'capture' && args.length === 2) {
    const database = process.env.MOONBRANCH_SOURCE;
    if (!database) throw Error('set MOONBRANCH_SOURCE to a source database or connection string');
    const spec = readJson(args[0], 'recipe');
    if (policy && !JSON.parse(engine('check-policy', { spec, policy })).allowed) {
      throw Error('recipe did not pass export policy; run check-policy for details');
    }
    const sql = engine(scan ? 'capture-sql' : 'indexed-capture-sql', { spec });
    const snapshot = JSON.parse(psql(database, sql, 'PostgreSQL capture'));
    if (snapshot.overflow === true) throw Error('slice exceeds max_rows');
    const data = JSON.parse(engine(scan ? 'slice-scanned' : 'slice', { spec, data: snapshot }));
    const payload = { spec, data };
    if (policy && !JSON.parse(engine('audit', { ...payload, policy })).allowed) {
      throw Error('branch did not pass export policy; no artifact was written');
    }
    saveBranch(args[1], payload);
    return;
  }
  if (command === 'verify' && args.length === 1) {
    show(loadBranch(args[0]));
    return;
  }
  if ((command === 'restore' || command === 'rehearse') &&
      (args.length === 1 || args.length === 2 && args[1] === '--ordered')) {
    const database = process.env.MOONBRANCH_TARGET;
    if (!/^moonbranch_[a-z0-9_]+$/.test(database ?? '')) {
      throw Error('set MOONBRANCH_TARGET to a disposable database name starting with moonbranch_');
    }
    const artifact = loadBranch(args[0]);
    let query;
    if (args.length === 2) {
      const sql = engine('catalog-sql', { schema: artifact.payload.spec.schema });
      const catalog = JSON.parse(psql(database, sql, 'PostgreSQL target catalog'));
      query = engine(`ordered-${command}-sql`, { ...artifact.payload, catalog });
    } else {
      query = engine(`${command}-sql`, artifact.payload);
    }
    psql(database, query, `PostgreSQL ${command}`);
    if (command === 'rehearse') {
      const version = psql(database, 'SHOW server_version;', 'PostgreSQL server version');
      console.log(JSON.stringify({ version: 1, sha256: artifact.sha256, status: 'checked-and-rolled-back',
        server_version: version, database }));
      return;
    }
    show(artifact);
    return;
  }
  throw Error(`invalid arguments\n${usage}`);
}

try { main(process.argv.slice(2)); }
catch (error) { console.error(`moonbranch: ${error.message}`); process.exitCode = 1; }
