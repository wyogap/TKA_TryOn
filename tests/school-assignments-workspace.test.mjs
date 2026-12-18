import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const sql = readFileSync(new URL('../docs/database/migration-school-assignments.sql', import.meta.url), 'utf8');
const ui = readFileSync(new URL('../src/app/school/assignments/page.js', import.meta.url), 'utf8');
test('assignment workspace uses canonical tables and count mapping', () => {
 assert.doesNotMatch(sql, /(?:FROM|JOIN|INTO|UPDATE) public\.school_assignment/);
 for (const table of ['assignments','assignment_question_config','assignment_question_set','assignment_recipients']) assert.ok(sql.includes(`public.${table}`));
 assert.match(sql, /total_questions AS question_count/);
 assert.match(sql, /aa\.school_id=s AND aa\.status<>'ARCHIVED'/);
});
test('mutations authorize and serialize before database deadline checks', () => {
 const body = sql.slice(sql.indexOf('CREATE OR REPLACE FUNCTION public.school_assignments_mutate'));
 assert.ok(body.indexOf('FOR UPDATE') < body.indexOf('clock_timestamp()'));
 assert.match(body, /private\.assignment_school\(a.school_id\)/);
 assert.match(body, /p_confirm IS DISTINCT FROM true/);
 assert.match(body, /a.status='ARCHIVED'/);
 assert.match(body, /school_id=s AND upper\(account_type\)='STUDENT' FOR SHARE/);
 assert.match(body, /ON CONFLICT\(assignment_id,user_id\) DO NOTHING/);
});
test('creation pins published current question version and validates totals', () => {
 assert.match(sql, /question_id=q.id AND is_current AND version_status='PUBLISHED' FOR SHARE/);
 assert.match(sql, /total<1 OR total>n/);
 assert.match(sql, /no_of_questions BETWEEN 1 AND 100/);
 assert.match(sql, /FROM PUBLIC,anon/);
 assert.match(sql, /SET search_path=pg_catalog/);
});
test('page has standard shell, requested labels, exclusive modes and confirmation', () => {
 for (const label of ['Tugas Sekolah','Buat dan bagikan tugas sekolah untuk siswa.','Judul Tugas','Mata Pelajaran','Jumlah Pertanyaan','Batas Waktu','Penugasan','Buat Tugas Baru']) assert.ok(ui.includes(label));
 assert.match(ui, /DashboardBreadcrumb/);
 assert.match(ui, /PortalHeader/);
 assert.match(ui, /form.type === "RANDOM" \?/);
 assert.match(ui, /Ya, Arsipkan Permanen/);
 assert.doesNotMatch(ui, /dangerouslySetInnerHTML/);
});
