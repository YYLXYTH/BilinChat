#!/usr/bin/env node
/**
 * Schema-aware D1 migration runner for BilinChat.
 *
 * Usage:
 *   node scripts/migrate-d1.mjs --local
 *   node scripts/migrate-d1.mjs --remote
 *
 * Why not `wrangler d1 migrations apply` directly? The repository already shipped
 * legacy migration files that contain non-idempotent `ALTER TABLE ADD COLUMN`
 * statements and no d1_migrations history. This runner records applied files in
 * `app_schema_migrations`, skips columns that already exist, and never ignores a
 * real SQL failure.
 */
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const rootDir = resolve(scriptDir, '..');
const dbName = process.env.BILINCHAT_D1_DATABASE_NAME || 'bilinchat-db';
const args = process.argv.slice(2);
const isRemote = args.includes('--remote');
const targetFlag = isRemote ? '--remote' : '--local';

const wranglerBin = join(rootDir, 'node_modules', 'wrangler', 'bin', 'wrangler.js');
if (!existsSync(wranglerBin)) {
  console.error('Wrangler is not installed. Run `npm install` first.');
  process.exit(1);
}

function runWrangler(extraArgs) {
  const output = execFileSync(
    process.execPath,
    [wranglerBin, 'd1', 'execute', dbName, targetFlag, ...extraArgs],
    {
      cwd: rootDir,
      encoding: 'utf8',
      maxBuffer: 16 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'pipe']
    }
  );
  return output;
}

function parseWranglerJson(output) {
  const start = output.indexOf('[');
  if (start === -1) {
    throw new Error(`Unexpected wrangler output:\n${output}`);
  }
  return JSON.parse(output.slice(start));
}

function query(sql) {
  const output = runWrangler(['--json', '--command', sql]);
  const parsed = parseWranglerJson(output);
  return Array.isArray(parsed?.[0]?.results) ? parsed[0].results : [];
}

function execute(sql) {
  if (!sql.trim()) {
    return;
  }
  const output = runWrangler(['--json', '--command', sql]);
  try {
    const parsed = parseWranglerJson(output);
    if (Array.isArray(parsed) && parsed.length > 0 && parsed.every((item) => item?.success !== false)) {
      return;
    }
  } catch {
    // Fall back to legacy plain-text success message below.
  }
  if (/executed successfully/i.test(output) && !/\[ERROR\]|"success"\s*:\s*false/.test(output)) {
    return;
  }
  throw new Error(`Unexpected wrangler response:\n${output}`);
}

function splitStatements(sql) {
  const statements = [];
  let current = '';
  let inString = false;
  let i = 0;
  while (i < sql.length) {
    const ch = sql[i];
    const next = sql[i + 1];
    if (!inString && ch === '-' && next === '-') {
      while (i < sql.length && sql[i] !== '\n') i += 1;
      continue;
    }
    if (ch === "'") {
      if (inString && next === "'") {
        current += "''";
        i += 2;
        continue;
      }
      inString = !inString;
      current += ch;
      i += 1;
      continue;
    }
    if (ch === ';' && !inString) {
      if (current.trim()) {
        statements.push(current.trim());
      }
      current = '';
      i += 1;
      continue;
    }
    current += ch;
    i += 1;
  }
  if (current.trim()) {
    statements.push(current.trim());
  }
  return statements;
}

function getTableColumns(table) {
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(table)) {
    throw new Error(`Unsafe table identifier: ${table}`);
  }
  const rows = query(`PRAGMA table_info(${table})`);
  return new Set(rows.map((row) => String(row.name)));
}

function escapeSqlString(value) {
  return String(value).replace(/'/g, "''");
}

const migrationsDir = join(rootDir, 'worker', 'migrations');
const migrationFiles = readdirSync(migrationsDir)
  .filter((name) => name.endsWith('.sql'))
  .sort();
const schemaPath = join(rootDir, 'worker', 'schema.sql');

execute(`CREATE TABLE IF NOT EXISTS app_schema_migrations (
  name TEXT PRIMARY KEY,
  applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
)`);

const tableRows = query(
  "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'users'"
);
const isFreshDatabase = tableRows.length === 0;

if (isFreshDatabase) {
  console.log(`[migrate] Fresh database (${targetFlag}): applying worker/schema.sql`);
  execute(readFileSync(schemaPath, 'utf8'));
  for (const file of migrationFiles) {
    execute(
      `INSERT OR IGNORE INTO app_schema_migrations (name) VALUES ('${escapeSqlString(file)}')`
    );
  }
  console.log(`[migrate] Fresh schema applied and ${migrationFiles.length} migrations recorded.`);
  process.exit(0);
}

const appliedRows = query('SELECT name FROM app_schema_migrations');
const applied = new Set(appliedRows.map((row) => String(row.name)));

for (const file of migrationFiles) {
  if (applied.has(file)) {
    console.log(`[migrate] skip (already applied): ${file}`);
    continue;
  }

  const raw = readFileSync(join(migrationsDir, file), 'utf8');
  const statements = splitStatements(raw);
  const columnCache = new Map();
  const kept = [];

  // Legacy private-groups migration rebuilds `channels` and adds `channel_members.role`.
  if (file === '2026-04-05-private-groups.sql') {
    const memberColumns = getTableColumns('channel_members');
    if (memberColumns.has('role') && memberColumns.has('invited_by')) {
      console.log(`[migrate] baseline legacy schema detected, marking applied: ${file}`);
      execute(
        `INSERT OR IGNORE INTO app_schema_migrations (name) VALUES ('${escapeSqlString(file)}')`
      );
      continue;
    }
  }

  for (const statement of statements) {
    if (/^PRAGMA\s+foreign_keys\s*=/i.test(statement)) {
      continue;
    }
    const addColumnMatch = statement.match(
      /^ALTER\s+TABLE\s+["`]?([A-Za-z_][A-Za-z0-9_]*)["`]?\s+ADD\s+COLUMN\s+["`]?([A-Za-z_][A-Za-z0-9_]*)["`]?/i
    );
    if (addColumnMatch) {
      const [, table, column] = addColumnMatch;
      if (!columnCache.has(table)) {
        columnCache.set(table, getTableColumns(table));
      }
      if (columnCache.get(table).has(column)) {
        console.log(`[migrate]   ${file}: column ${table}.${column} already exists, skipping`);
        continue;
      }
    }
    kept.push(`${statement};`);
  }

  if (kept.length) {
    console.log(`[migrate] applying ${file} (${kept.length} statements)`);
    execute(kept.join('\n'));
  } else {
    console.log(`[migrate] ${file}: nothing left to execute`);
  }
  execute(
    `INSERT OR IGNORE INTO app_schema_migrations (name) VALUES ('${escapeSqlString(file)}')`
  );
}

console.log('[migrate] All migrations are up to date.');
