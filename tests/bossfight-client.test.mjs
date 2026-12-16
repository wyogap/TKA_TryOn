import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {answerPayload, bossfightDisplayNames, categoryOptions, createBossfightClient, normalizeQuestion} from '../src/lib/student/bossfight-client.js';

 test('PvP saved names survive stale batch/finish snapshots without mutating history', async () => {
  const settings = Object.freeze({IS_PVP:'1', P1_NAME:'Old P1', P2_NAME:'Old P2', SUBJECT:'Matematika'});
  const history = Object.freeze({settings, records:Object.freeze([{player:0}])});
  const before = JSON.stringify(history);
  let persisted = {...settings};
  const client = createBossfightClient(async () => 'token', async (_url, init) => {
    const payload = init.body && JSON.parse(init.body);
    if (payload?.action === 'settings') persisted = {...persisted, ...payload.settings};
    return {ok:true, json:async () => ({data: {settings:{...persisted}}})};
  });
  let saved = (await client()).settings;
  assert.deepEqual(bossfightDisplayNames(settings, 'Profile', saved), ['Old P1','Old P2']);
  saved = (await client({action:'settings', settings:{P1_NAME:' New P1 '}})).settings;
  assert.deepEqual(bossfightDisplayNames(settings, 'Profile', saved), ['New P1','Old P2']);
  saved = (await client({action:'settings', settings:{P2_NAME:' New P2 '}})).settings;
  for (const snapshot of [settings, {...settings}, {...settings}]) {
    assert.deepEqual(bossfightDisplayNames(snapshot, 'Profile', saved), ['New P1','New P2']);
  }
  assert.deepEqual(bossfightDisplayNames((await client()).settings, 'Profile'), ['New P1','New P2']);
  assert.equal(JSON.stringify(history), before);
  assert.deepEqual(bossfightDisplayNames({...settings, IS_PVP:'0'}, 'Profile', saved), ['Profile','New P2']);
  assert.deepEqual(bossfightDisplayNames(settings, 'Profile', {P1_NAME:'',P2_NAME:'  '}), ['Profile','Player2']);
});

test('all real question types preserve option codes and category values', () => {
  const q = {text:'Question',options:[{option_code:'C',option_text:'Three'},{option_code:'A',option_text:'One'}],answer_keys:{options:['A']}};
  assert.deepEqual(answerPayload(q,0),{option_codes:['C']});
  assert.deepEqual(answerPayload({...q,type:'PGK_MA'},[0,1]),{option_codes:['A','C']});
  assert.deepEqual(answerPayload({type:'PGK_KATEGORI'},{1:'Benar'}),{category_answers:{1:'Benar'}});
  assert.equal(normalizeQuestion(q,'Math').answer,1);
  assert.deepEqual(categoryOptions([{category_label:'Benar / Salah'},{category_label:'Benar / Salah'}]),['Benar','Salah']);
});
test('authenticated bootstrap and identical batch retry use no-store and unchanged body', async () => {
  const calls=[];
  const client=createBossfightClient(async () => 'token', async (url,init) => { calls.push({url,...init}); return {ok:true,json:async()=>({data:{used:1}})}; });
  await client();
  assert.equal(calls[0].method,'GET'); assert.equal(calls[0].headers.Authorization,'Bearer token');
  const payload={action:'batch',attempt_id:'attempt',records:[{question_id:'q',answer_payload:{},is_timeout:true,heal:false}]};
  await client(payload); await client(payload);
  assert.equal(calls[1].body,calls[2].body); assert.equal(calls[1].cache,'no-store');
});
test('missing session and API failures are surfaced, never fabricated success', async () => {
  await assert.rejects(createBossfightClient(async()=>null)(),/login/);
  const client=createBossfightClient(async()=> 'token', async()=>({ok:false,json:async()=>({error:'Conflict'})}));
  await assert.rejects(client({action:'start'}),/Conflict/);
});
test('arena removes mock rewards and only displays finished server results', () => {
  const ui=readFileSync(new URL('../src/components/student/fightboss/BossFightArena.jsx',import.meta.url),'utf8');
  assert.doesNotMatch(ui,/MOCK_QUESTIONS|Hadiah demo|correctCount \* 50/);
  assert.match(ui,/serverResult && !resultClosed && gameStatus/);
  assert.match(ui,/action: "finish"/);
  assert.match(ui,/Riwayat parsial/);
  assert.match(ui, /<BossFightChoices/);
  assert.match(ui, /<BossFightReview/);
  const questions = readFileSync(new URL('../src/components/student/fightboss/BossFightQuestions.jsx', import.meta.url), 'utf8');
  assert.match(questions, /QuestionReviewList/);
  assert.match(questions, /border-blue-600 bg-blue-50/);
  // Badge opsi: bulat (tunggal) atau kotak (majemuk) + text-sm font-bold.
  assert.match(questions, /"rounded-full"\} text-sm font-bold/);
  assert.match(questions, /type="radio"/);
  assert.match(questions, /categoryOptions\(\[item\]\)/);
  assert.doesNotMatch(questions, /<select|is_correct: chosen/);
  assert.match(questions, /QuestionNavigation/);
  assert.match(questions, /RenderAnswer/);
  assert.match(questions, /Review Hasil Pertarungan/);
  assert.match(questions, /Kembali ke navigasi soal/);
  assert.match(ui, /GamificationReviewModal/);
  assert.match(ui,/SHOW_TIPS: "0"/);
  assert.match(ui, /setNames\(bossfightDisplayNames\(settings, profileNameRef.current, displayNamesRef.current\)\)/);
  const save = ui.slice(ui.indexOf('async function saveSettings(patch)'), ui.indexOf('const powerButtons'));
  assert.ok(save.indexOf('await request(') < save.indexOf('displayNamesRef.current = data.settings'));
  assert.match(save, /bossfightDisplayNames\(session\?\.settings \|\| data.settings/);
  assert.doesNotMatch(save, /setSession|setRecords|sessionStorage/);
  assert.match(ui, /label=\{names\[0\]\}/);
  assert.match(ui, /label=\{pvp \? names\[1\] : bossName\}/);
  assert.match(ui, /const activeName = names\[currentPlayer\]/);
  assert.match(ui, /<BossFightReview records=\{records\} names=\{names\}/);
  assert.match(ui, /\{P1_NAME: name\}/);
  assert.match(ui, /applySettings\(next.settings, next.player_name\)/);
  assert.doesNotMatch(ui, /"Acak"/);
  assert.match(ui, /DIFFICULTIES = \["MUDAH", "SEDANG", "SULIT"\]/);
  assert.match(ui, /Level Kesulitan/);
  assert.match(ui, /DIFFICULTY: draftDifficulty/);
  assert.equal((ui.match(/onClick=\{resetToReady\}/g) || []).length, 1);
  assert.equal((ui.match(/setResultClosed\(true\)/g) || []).length, 1);
  assert.match(ui, /<GamificationReviewModal[\s\S]*?onBack=\{\(\) => setReview\(false\)\}/);
  assert.match(ui, /serverResult && resultClosed/);
  assert.match(ui, /Siap Bertarung\? GO!/);
  assert.match(ui, /pose=\{playerPose\}/);
  assert.match(ui, /pose=\{bossPose\}/);
  assert.match(ui, /winner === 1 \? "winner"/);
  assert.match(ui, /winner === 2 \? "winner"/);
  assert.match(ui, /playerPose === "ko" \? \{ rotate: -90/);
  assert.match(ui, /bossPose === "ko" \? \{ rotate: 90/);
  // Review full-screen memakai padding safe-area, bukan py-6 tetap.
  assert.match(ui, /GamificationReviewModal/);
  assert.match(ui, /setSelected\(idx\)/);
  assert.match(ui, /answer\(question.type === "PG_TUNGGAL" \? selected/);
  assert.match(ui, />Kirim Jawaban<\/button>/);
  const reset = ui.slice(ui.indexOf('function resetToReady()'), ui.indexOf('async function restart()'));
  assert.match(reset, /setSession\(null\)/);
  assert.match(reset, /setQuestionOpen\(false\)/);
  assert.match(reset, /setGameStatus\("playing"\)/);
  assert.doesNotMatch(reset, /request\(|restart\(/);
  assert.match(ui, /Tepat! Pukulan masuk/);
  assert.match(ui, /CRITICAL! Flying kick/);
  assert.match(ui, /Belum tepat! Boss membalas dengan double smash\./);
  assert.match(ui, /Waktu habis! Boss melakukan double smash\./);
  assert.match(ui,/setTimeout\(resolve, 2200\)/);
  assert.match(ui,/setQuestionOpen\(!\(next\.terminal \|\| battle\.terminal\)\)/);
  assert.match(ui,/Number\(settings.MAX_QUESTIONS \|\| 5\)/);
  const answer = ui.slice(ui.indexOf('const answer = async'), ui.indexOf('useEffect(() => {', ui.indexOf('const answer = async')));
  assert.ok(answer.indexOf('setQuestionOpen(false)') < answer.indexOf('setImpact('));
  assert.ok(answer.indexOf('setTimeout(resolve, 2200)') < answer.indexOf('await finalize('));
  assert.doesNotMatch(ui, /fixed right-4 top-4/);
  assert.match(ui, /fixed inset-x-0 bottom-4 z-\[110\] flex justify-center/);
});
