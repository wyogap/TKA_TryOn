import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DB_DIR = path.resolve(__dirname, '..', '..', 'docs', 'database');

const SQL_FILES = [
  '01-schema.sql',
  '02-functions.sql',
  '03-triggers.sql',
  '04-rls-policies.sql',
];

export function readConsolidatedSql() {
  return SQL_FILES
    .map((file) => fs.readFileSync(path.join(DB_DIR, file), 'utf8'))
    .join('\n\n');
}

export async function execConsolidatedSql(db) {
  for (const file of SQL_FILES) {
    const sql = fs.readFileSync(path.join(DB_DIR, file), 'utf8');
    await db.exec(sql);
  }
}
