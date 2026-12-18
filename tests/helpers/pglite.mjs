import { existsSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

// Resolusi engine PGlite dari cache npx / env, lalu pasang extension pgcrypto
// (dipakai 01-schema.sql: crypt()/gen_salt()). Helper tunggal agar semua test
// in-memory konsisten tanpa bergantung pada node_modules proyek.
async function resolveBase() {
  const env = process.env.PGLITE_MODULE;
  if (env) return new URL(pathToFileURL(env).href);
  const cache = join(process.env.LOCALAPPDATA || 'C:/Users/Yoga 7/AppData/Local', 'npm-cache', '_npx');
  if (existsSync(cache)) {
    for (const directory of readdirSync(cache)) {
      const index = join(cache, directory, 'node_modules', '@electric-sql', 'pglite', 'dist', 'index.js');
      if (existsSync(index)) return new URL(pathToFileURL(index).href);
    }
  }
  try {
    return new URL(import.meta.resolve('@electric-sql/pglite'));
  } catch {
    throw new Error('PGlite tidak tersedia; set PGLITE_MODULE ke dist/index.js lokal.');
  }
}

let cached = null;
async function load() {
  if (cached) return cached;
  const base = await resolveBase();
  const { PGlite } = await import(base.href);
  const { pgcrypto } = await import(new URL('./contrib/pgcrypto.js', base).href);
  cached = { PGlite, pgcrypto };
  return cached;
}

export async function createPglite(options = {}) {
  const { PGlite, pgcrypto } = await load();
  return new PGlite({ ...options, extensions: { pgcrypto, ...(options.extensions || {}) } });
}
