import { readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const read = path => readFileSync(new URL(path, import.meta.url), 'utf8');
const page = read('../src/app/school/assignments/page.js');
const dialog = read('../src/components/school/assignment-student-dialog.js');
const sql = readConsolidatedSql();

test('recipient table contains only assigned students, independent of search', () => {
  assert.match(page, /data\.students\s*\.filter\(\(s\) => s.assigned\)\s*\.map/);
  for (const label of ['#', 'Nama Siswa', 'NISN', 'Status pengerjaan', 'Belum ada siswa penerima.']) assert.ok(page.includes(label));
  assert.doesNotMatch(page, /studentSearch|Belum ditugaskan|<ul/);
  assert.match(page, /s.progress \|\| "Belum Dikerjakan"/);
});

test('existing immediate persistence and backend school scope remain intact', () => {
  assert.match(page, /rpc\("school_assignments_mutate"/);
  assert.match(page, /await load\(action === "ARCHIVE" \? null : view.id\)/);
  assert.match(sql, /WHERE p.school_id=s AND upper\(p.account_type\)='STUDENT'/);
  assert.doesNotMatch(dialog, /rpc\(|supabase|setData/);
  assert.match(page, /action === "ADD" &&\s*data.students.some/);
  assert.match(dialog, /disabled=\{busy \|\| student.assigned\}/);
  assert.match(dialog, /if \(!busy && !student.assigned\) onAdd\(student.id\)/);
});

test('search is explicit and never changes recipients; closing resets search', () => {
  assert.match(dialog, /\[searched, setSearched\] = useState\(null\)/);
  assert.match(dialog, /onSubmit=\{event => \{ event.preventDefault\(\); setSearched/);
  assert.match(dialog, /setQuery\(event.target.value\); setSearched\(null\)/);
  assert.match(dialog, /results === null \? <p role="status">Tekan Cari/);
  assert.match(dialog, /student.full_name.*student.nisn/);
  assert.match(dialog, /Tidak ada siswa yang cocok/);
  assert.match(page, /setFindingStudents\(false\)/);
  assert.match(page, /findingStudents && \(\s*<AssignmentStudentDialog\s+key=\{view.id\}/);
});

test('expired assignments are read-only and modal has accessible keyboard lifecycle', () => {
  assert.match(page, /\["DRAFT", "ACTIVE"\].includes\(selected.effective_status\)/);
  assert.match(page, /!editable \|\|/);
  assert.match(page, /editable && \(\s*<td/);
  assert.match(page, /editable &&\s*findingStudents/);
  for (const fragment of ['element.showModal()', 'element.close()', 'previous?.focus()', 'onCancel=', 'aria-labelledby=', 'aria-describedby=', 'role="alert"', 'role="status"', 'aria-busy={busy}']) assert.ok(dialog.includes(fragment), fragment);
  assert.equal((dialog.match(/<form /g) || []).length, 1);
  assert.ok(page.indexOf('<AssignmentStudentDialog') > page.indexOf('</form>'));
});
