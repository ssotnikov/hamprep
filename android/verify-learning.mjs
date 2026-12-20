// Run against the trusted, self-contained handbook (not the published split page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { verifyExamData } from './verify-exam-data.mjs';

const html = readFileSync(process.argv[2] ?? new URL('../html/hamprep.html', import.meta.url), 'utf8');
verifyExamData(html);
function section(start, end) {
  const from = html.indexOf(start);
  const to = html.indexOf(end, from + start.length);
  assert(from >= 0 && to > from, start);
  return html.slice(from, to);
}
const data = id => JSON.parse(section('id="' + id + '">', '</script>').split('">').slice(1).join('">'));
const questions = data('pdf-bank-data');
const api = runInNewContext([
  section('const QUESTIONS = [', 'const LETTERS ='),
  section('const PRACTICE_ANSWERS =', 'const BANK_PAGE_SIZE'),
  section('const LEGACY_EXAM_OPTIONS =', 'const NOVICE_RANGES'),
  ...['examOptionOrder','shuffleArray','migrateLegacyBankAnswers','readQuestionAnswers','getExamCounts','monoPcm16Wave','createMorsePracticeAudio']
    .map(name => section('function ' + name + '(', '\n    }') + '\n}'),
  section('const MORSE_PRACTICE_ALPHABET', 'function createMorsePracticeAudio'),
  '({examOptionOrder, STUDY_BANK, LEGACY_EXAM_OPTIONS, migrateLegacyBankAnswers, readQuestionAnswers, getExamCounts, createMorsePracticeAudio})'
].join('\n'), { Blob, ALL_PDF_QUESTIONS: questions });

const bank = [...questions, ...api.STUDY_BANK];
assert.equal(new Set(bank.map(q => q.id)).size, bank.length);
const permutations = ids => ids.length ? ids.flatMap(id =>
  permutations(ids.filter(other => other !== id)).map(rest => [id, ...rest])) : [[]];
const orders = permutations([0,1,2,3]);
assert.equal(orders.length, 24);
// Exercise the current storage and scoring contract using every possible display order.
for (const q of [...bank, {id:'duplicate',options:['A','A','B','B'],correct:0}]) {
  assert.equal(q.options.length, 4, q.id);
  assert([0,1,2,3].includes(q.correct), q.id);
  assert.deepEqual([...api.examOptionOrder(q)], [0,1,2,3]);
  assert.deepEqual([...api.examOptionOrder(q,[1,1,0,3])], [0,1,2,3]);
  for (const order of orders) {
    assert.deepEqual([...api.examOptionOrder(q, order)], order, q.id);
    for (let position = 0; position < order.length; position++) {
      const restored = JSON.parse(JSON.stringify({ order, answers: { [q.id]: order[position] } }));
      const saved = restored.answers;
      assert.equal(restored.order.indexOf(saved[q.id]), position);
      const answers = api.readQuestionAnswers(saved, [q]);
      assert.equal(answers[q.id], order[position]);
      const result = api.getExamCounts({questions:[q],answers});
      assert.equal(result.answered, 1);
      assert.equal(result.score, Number(position === order.indexOf(q.correct)), q.id);
    }
  }
}
for (const [id,map] of Object.entries(api.LEGACY_EXAM_OPTIONS)) {
  assert(questions.some(q => q.id === id));
  assert.equal(map.length,4);
  map.forEach((value,i) => assert.equal(api.migrateLegacyBankAnswers({[id]:i})[id], value ?? undefined));
}
console.log('Questions, legacy mappings:', bank.length, Object.keys(api.LEGACY_EXAM_OPTIONS).length);
for (const q of bank) {
  if (q.options.some(text => /из перечисленных|вышеуказан|вышеперечисл|все ответ|все вариант|(?:вариант|ответ)[аы]? [а-гa-d](?![а-яa-z])/i.test(text)))
    console.log('Review order:',q.id);
}
assert.match(section('bindCallsignInput(answer,', '}, 64);'), /value/);
for (const n of [10,250]) {
  const audio = api.createMorsePracticeAudio('PARIS'.repeat(n / 5));
  const wav = new DataView(await audio.arrayBuffer());
  assert.equal(wav.getUint32(24,true),16000);
  // 50 units per PARIS, omit the last word gap, add 3 units at both ends.
  assert.equal(wav.byteLength,44 + (10*n-1)*1600*2);
  console.log(n, 'characters:', (wav.byteLength-44)/32000, 'seconds');
}
const catalog = data('voice-exchange-data');
const assets = new Set();
for (const entry of catalog) {
  for (const lang of ['ru','en']) {
    const {asset} = entry.variants[lang];
    assert(!assets.has(asset),asset);
    assets.add(asset);
    assert(html.includes('id="' + asset + '">ZkxhQ'),asset);
  }
}
console.log('Dialogues, practice only, FLAC:',catalog.filter(e=>!e.practiceOnly).length,
  catalog.filter(e=>e.practiceOnly).length,assets.size);

const qReference = runInNewContext(section('const Q_CODE_SOURCES =', 'let appState =') +
  '\n({rows: Q_CODES, sources: Q_CODE_SOURCES, examples: Q_CODE_EXAMPLES})');
const codes = new Map(qReference.rows.map(row => [row.code, row]));
assert.equal(codes.size, 74);
assert.equal(codes.size, qReference.rows.length);
for (const row of codes.values()) {
  assert.match(row.code, /^(?:Q[A-Z]{2}|QOD8)$/);
  assert(row.title && row.answer, row.code);
  if (row.source === 'extra') assert(!row.common);
  else assert(qReference.sources[row.source], row.code);
}
const common = qReference.rows.filter(row => row.common);
assert.equal(common.length, 25);
assert.equal(new Set(common.map(row => row.question)).size, common.length);
assert(common.every(row => row.question && row.source === 'itu'));
for (const code of ['QRG', 'QSK', 'QSY']) assert(codes.get(code).common);
for (const [code, example] of Object.entries(qReference.examples)) {
  assert(codes.has(code));
  const sample = catalog.find(entry => entry.id === example.dialog);
  assert(sample.variants.ru.lines[example.line].text.includes(example.excerpt), code);
}
console.log('Q-codes, practice, dialogue links:', codes.size, common.length, Object.keys(qReference.examples).length);
