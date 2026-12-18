// Peta: test file -> referensi berkas docs/database + penanda assertion literal SQL.
import { readdirSync, readFileSync } from "node:fs";
const dir = "tests";
const out = [];
for (const f of readdirSync(dir).filter((n) => n.endsWith(".test.mjs"))) {
  const c = readFileSync(`${dir}/${f}`, "utf8");
  const refs = [...new Set([...c.matchAll(/(?:docs\/database\/)?['"`]?(migration-[\w-]+|batch-generate-[\w-]+|audit-[\w-]+|maintenance-[\w-]+|diagnostic-[\w-]+|inspect-[\w-]+|seed-subject[\w-]*|0[1-4]-[\w-]+)\.sql/g)].map((m) => m[1] + ".sql"))];
  const usesConsolidated = /readConsolidatedSql|execConsolidatedSql/.test(c);
  // assertion literal: regex/fragment terhadap teks SQL
  const literal = (c.match(/assert\.(match|doesNotMatch|ok)\(\s*sql/g) || []).length;
  const dbTest = /createPglite|new PGlite/.test(c);
  if (refs.length || usesConsolidated || literal) out.push({ f, refs, usesConsolidated, literal, dbTest });
}
for (const r of out) console.log(`${r.f} | consolidated=${r.usesConsolidated} | db=${r.dbTest} | literalAsserts=${r.literal} | refs=[${r.refs.join(", ")}]`);
