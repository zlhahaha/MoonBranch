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
  moonbranch verify <branch.json>
  moonbranch restore <branch.json>                 MOONBRANCH_TARGET=moonbranch_<name>

Run with: node bin/moonbranch.mjs <command> ...
Build first: moon build --target js --release cmd/main`;

function execute(command, args, input, label, diagnostic = false) {
  const result = spawnSync(command, args, {
    input, encoding: 'utf8', maxBuffer: limit, timeout: 180_000, windowsHide: true,
    env: { ...process.env, PGCLIENTENCODING: 'UTF8', PGCONNECT_TIMEOUT: '5' },
  });
  if (result.error) throw Error(`${label}: ${result.error.code ?? 'process error'}`);
  if (result.status !== 0) {
    const detail = diagnostic ? `: ${result.stderr.trim() || 'engine did not return details'}` : '';
    throw Error(`${label} failed (exit ${result.status ?? result.signal})${detail}`);
  }
  return result.stdout.trim();
}

function engine(action, payload) {
  return execute(process.execPath, [engineFile, action], JSON.stringify(payload), 'MoonBit engine', true);
}

function psql(database, sql, label) {
  const executable = process.env.MOONBRANCH_PSQL || 'psql';
  return execute(executable, ['-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', `--dbname=${database}`], sql, label);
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

function loadBranch(path) {
  const artifact = readJson(path, 'branch');
  if (artifact?.format !== 'moonbranch/v1' || !artifact.payload ||
      artifact.sha256 !== sha256(artifact.payload)) {
    throw Error('invalid branch format or SHA-256 mismatch');
  }
  engine('verify', artifact.payload);
  return artifact;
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
  if (command === 'capture' && args.length === 2) {
    const database = process.env.MOONBRANCH_SOURCE;
    if (!database) throw Error('set MOONBRANCH_SOURCE to a source database or connection string');
    const spec = readJson(args[0], 'recipe');
    const sql = engine('capture-sql', { spec });
    const snapshot = JSON.parse(psql(database, sql, 'PostgreSQL capture'));
    const data = JSON.parse(engine('slice', { spec, data: snapshot }));
    const payload = { spec, data };
    const artifact = { format: 'moonbranch/v1', sha256: sha256(payload), payload };
    writeNew(args[1], `${JSON.stringify(artifact)}\n`);
    show(artifact);
    return;
  }
  if (command === 'verify' && args.length === 1) {
    show(loadBranch(args[0]));
    return;
  }
  if (command === 'restore' && args.length === 1) {
    const database = process.env.MOONBRANCH_TARGET;
    if (!/^moonbranch_[a-z0-9_]+$/.test(database ?? '')) {
      throw Error('set MOONBRANCH_TARGET to a disposable database name starting with moonbranch_');
    }
    const artifact = loadBranch(args[0]);
    psql(database, engine('restore-sql', artifact.payload), 'PostgreSQL restore');
    show(artifact);
    return;
  }
  throw Error(`invalid arguments\n${usage}`);
}

try { main(process.argv.slice(2)); }
catch (error) { console.error(`moonbranch: ${error.message}`); process.exitCode = 1; }
