import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = name => readFileSync(new URL(`../docs/database/${name}`, import.meta.url), 'utf8');
const create = read('migration-create-competency-tables.sql');
const init = read('migration-initialize-student-competency.sql');
const recalc = read('migration-recalc-competency.sql');
const upgrade = read('migration-fix-competency-no-scores.sql');
const managed = read('migration-managed-submit-competency.sql');
const definition = (sql, name) => {
  const start = sql.indexOf(`CREATE OR REPLACE FUNCTION ${name}(`);
  assert.ok(start >= 0, name);
  return sql.slice(start, sql.indexOf('\n$$;', start) + 4);
};

// Source-contract regressions; these do not execute PostgreSQL.
for (const [name, sql] of [['create', create], ['initialize', init], ['recalc', recalc], ['upgrade', upgrade]]) {
  test(`${name}: student score and classifier preserve NULL for no answers`, () => {
    const cases = [...sql.matchAll(/CASE WHEN (?:COALESCE\(stats\.answered, 0\)|stats\.answered) > 0\s+THEN stats\.correct::numeric \* 100 \/ stats\.answered\s+ELSE (NULL|0)\s+END/g)];
    assert.ok(cases.length >= 2);
    for (const match of cases) assert.equal(match[1], 'NULL');
    assert.match(sql, /aa\.answered_at IS NOT NULL/);
  });
}

for (const [name, sql, alias] of [['generator', create, 's'], ['recalc', recalc, 'sc'], ['upgrade', upgrade, 's'], ['managed generator', managed, 's'], ['managed recalc', managed, 'sc']]) {
  test(`${name}: school includes real zero, excludes NULL, and classifies nullable average`, () => {
    assert.ok(sql.includes(`FILTER (WHERE ${alias}.score IS NOT NULL)`));
    assert.ok(sql.includes(`avg(${alias}.score) FILTER (WHERE ${alias}.score IS NOT NULL)`));
    assert.doesNotMatch(sql, /FILTER \(WHERE (?:s|sc)\.score > 0\)/);
    assert.match(sql, /public\.get_competency_level\(stats\.average_score\)/);
    assert.doesNotMatch(sql, /get_competency_level\(COALESCE\(stats\.average_score/);
  });
}

test('classifier keeps zero KURANG and NULL NA in both definitions', () => {
  for (const sql of [create, read('migration-update-competency-level.sql')]) {
    assert.match(sql, /WHEN p_score >= 80 THEN 'KUAT'\s+WHEN p_score >= 60 THEN 'CUKUP'\s+WHEN p_score >= 0 THEN 'KURANG'\s+ELSE 'NA'/);
  }
});

test('upgrade definitions match canonical generator/recalc without duplicating recalc_school_competency', () => {
  for (const [sql, name] of [[init, 'private.generate_student_competency'], [create, 'public.generate_school_competency'], [recalc, 'public.recalc_student_competency']]) {
    assert.equal(definition(upgrade, name), definition(sql, name));
  }
  assert.doesNotMatch(upgrade, /CREATE OR REPLACE FUNCTION public\.(generate_student_competency|get_competency_level|recalc_school_competency)/);
  assert.match(managed, /CREATE OR REPLACE FUNCTION public\.recalc_school_competency\(/);
  assert.match(managed, /p\.is_managed IS TRUE/);
  assert.match(upgrade, /REVOKE ALL ON FUNCTION private\.generate_student_competency\(uuid, text\) FROM PUBLIC, anon, authenticated, service_role/);
  assert.ok(upgrade.includes('BEGIN;') && upgrade.trimEnd().endsWith('COMMIT;'));
  assert.match(recalc, /\/ NULLIF\(student_competency\.no_of_questions \+ EXCLUDED\.no_of_questions, 0\)/);
});

test('batches delegate to corrected generators instead of maintaining another classifier', () => {
  for (const kind of ['student', 'school']) {
    const sql = read(`batch-generate-${kind}-competency.sql`);
    assert.ok(sql.includes(`PERFORM public.generate_${kind}_competency(`));
    assert.doesNotMatch(sql, /get_competency_level|avg\(|INSERT INTO public\.(student|school)_competency/i);
  }
});
