import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

// Disposable PostgreSQL WASM only: no app env, credentials, network DB or skip.
let engine = process.env.ADMIN_MASTER_PGLITE_MODULE;
if (!engine) {
  try { engine = import.meta.resolve('@electric-sql/pglite'); } catch { /* use supplied cache */ }
}
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
if (!engine && existsSync(cached)) engine = cached;
if (!engine) throw new Error('PGlite wajib tersedia; set ADMIN_MASTER_PGLITE_MODULE ke modul lokal.');
const { PGlite } = await import(engine.startsWith('file:') ? engine : pathToFileURL(engine).href);
const read = name => readFileSync(new URL(`../docs/database/${name}`, import.meta.url), 'utf8');
const migration = read('migration-admin-settings-topics-security.sql');
const denied = error => error.code === '42501';

// Contract for a future client upgrade (the current client is NOT changed here):
// canonical lowercase allowlist tags; a[href]; img[src,alt,width,height]. URLs
// accept only the SQL ASCII alphabet and http(s)/single-root-relative forms;
// reject ALL %, &, @, backslashes, controls, spaces, non-ASCII and other schemes.
// Width/height: integers 1..9999, no leading zero. Missing/unsafe src drops img;
// unsafe href unwraps only the destination, leaving <a>text</a>. Alt/text retain
// six canonical entities; other entity syntax is escaped, never decoded.
const tags = ['p', 'br', 'b', 'strong', 'i', 'em', 'u', 'ul', 'ol', 'li',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'div', 'table', 'thead',
  'tbody', 'tfoot', 'tr', 'th', 'td', 'a', 'img'];

function assertVocabulary(html) {
  // Independent output-shape assertion, NOT an input sanitizer.
  const token = /<[^>]*>/g;
  for (const [markup] of html.matchAll(token)) {
    assert.match(markup, /^<\/?[a-z0-9]+(?: [a-z]+="[^"<>]*")*>$/);
    const name = markup.match(/^<\/?([a-z0-9]+)/)[1];
    assert.ok(tags.includes(name), markup);
    for (const [, attr, value] of markup.matchAll(/ ([a-z]+)="([^"]*)"/g)) {
      assert.ok(name === 'a' && attr === 'href' || name === 'img' && ['src', 'alt', 'width', 'height'].includes(attr), markup);
      if (attr === 'href' || attr === 'src') {
        assert.match(value, /^(?:https?:\/\/|\/(?!\/))/i);
        assert.doesNotMatch(value, /[%&@\\\s\u0000-\u001f\u007f-\u009f]/);
      }
    }
  }
  assert.doesNotMatch(html.replace(token, ''), /[<>]/);
}

test('PGlite: actual rich-text security migration and master RPC', async t => {
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
      SELECT nullif(current_setting('test.uid',true),'')::uuid $$;
    CREATE FUNCTION private.is_super_admin() RETURNS boolean LANGUAGE sql STABLE AS $$
      SELECT coalesce(current_setting('test.admin',true),'false')='true' $$;
    GRANT USAGE ON SCHEMA public,auth TO authenticated,anon;`);
  await db.exec(read('migration-create-settings-table.sql'));
  await db.exec(read('migration-create-subject-topics.sql'));
  // Legacy rows must not be rewritten just by deploying/redeploying the guard.
  await db.exec(`ALTER TABLE subject_topics ADD COLUMN learning_material text;
    INSERT INTO subject_topics(subject_code,theme,topic,learning_material)
    VALUES ('MTK','Legacy','Untouched','<p style="color:red">legacy</p>');`);
  await db.exec(migration);
  await db.exec(read('migration-admin-master-data.sql'));
  const sanitize = async input => (await db.query('SELECT private.sanitize_learning_material($1) value', [input])).rows[0].value;
  const save = async (id, data) => (await db.query("SELECT public.admin_master_save('subject_topics',$1,$2) value", [id, data])).rows[0].value;
  const check = async (input, expected) => {
    const actual = await sanitize(input);
    assert.equal(actual, expected, JSON.stringify(input));
    assertVocabulary(actual);
    assert.equal(await sanitize(actual), actual, `idempotence: ${JSON.stringify(input)}`);
  };

  await t.test('all requested formatting tags, tables and canonical reconstruction', async () => {
    for (const tag of tags.filter(tag => !['img', 'br'].includes(tag))) {
      await check(`<${tag.toUpperCase()} style="color:red" onclick="bad()">Isi</${tag.toUpperCase()}>`, `<${tag}>Isi</${tag}>`);
    }
    await check('<BR/><br ></br><DIV />', '<br><br><div></div>');
    await check('<table><thead><tr><th>Judul</th></tr></thead><tbody><tr><td>A</td></tr></tbody><tfoot><tr><td>B</td></tr></tfoot></table>',
      '<table><thead><tr><th>Judul</th></tr></thead><tbody><tr><td>A</td></tr></tbody><tfoot><tr><td>B</td></tr></tfoot></table>');
    await check('<unknown>tetap <b>tebal</b></unknown>', 'tetap <b>tebal</b>');
    await check(null, '');
    await check('teks biasa Bahasa Indonesia', 'teks biasa Bahasa Indonesia');
    await check('<p>中文 dan é</p>', '<p>中文 dan é</p>');
  });

  await t.test('image and link attributes are quoted, escaped, scoped and deterministically ordered', async () => {
    await check('<IMG HEIGHT=80 ALT=diagram WIDTH="120" SRC="https://cdn.example.test/a.png" onerror="bad()" style="x" loading="lazy">',
      '<img src="https://cdn.example.test/a.png" alt="diagram" width="120" height="80">');
    await check('<img src=/materi/a.png alt=diagram>', '<img src="/materi/a.png" alt="diagram">');
    await check("<img src='/a.png' alt='A > B & C \"D\" &quot;E&quot; &#x3c;svg&#x3e;'>",
      "<img src=\"/a.png\" alt=\"A &gt; B &amp; C &quot;D&quot; &quot;E&quot; &amp;#x3c;svg&amp;#x3e;\">");
    await check('<a target="_blank" href="HTTPS://example.test:443/x?q=1#part" rel="opener">link</a>',
      '<a href="HTTPS://example.test:443/x?q=1#part">link</a>');
    await check('<img href="/bad" src="/" width="9999" height="01" alt=""><p src="/x" alt="x">x</p>',
      '<img src="/" alt="" width="9999"><p>x</p>');
    for (const size of ['0', '-1', '10000', '1.5', '1px', ' 10', '1e3', '&#49;']) {
      await check(`<img src="/a" width="${size}" height="${size}">`, '<img src="/a">');
    }
    await check('<img alt="no source"><img src="relative.png">', '');
  });

  await t.test('URL rejection includes encoded, nested, entity, credential and parser-normalization attacks', async () => {
    const urls = [
      'javascript:alert(1)', 'JaVaScRiPt:alert(1)', 'data:image/png;base64,AAAA',
      'file:///etc/passwd', 'blob:https://example.test/x', 'mailto:a@example.test',
      '//evil.test/x', '///evil.test', '\\evil.test', '/\\evil.test',
      'https:\\evil.test/x', 'https:///evil.test', 'https://', 'https://user:pass@example.test/x',
      'https://example.test@evil.test/x', '/path@evil.test',
      'java&#x73;cript:alert(1)', 'javascript&colon;alert(1)', '&#47;&#47;evil.test',
      '/&#92;evil.test', '/&bsol;evil.test', 'https://example.test/?a=1&b=2',
      'https://example.test/?a=1\u0026amp;b=2',
      '/a?x=1&y=2', '/%00x', '/%09x', '/%0Ax', '/%0dx', '/%1fx', '/%7Fx', '/%5cx',
      '/%2f%2fevil.test', '/%255c', '/%25255c', '/%u005c', '/bad%escape', '/a%20b.png',
      'https://example.test/%5c@evil.test', '/a\tb', '/a\nb', '/a\rb', '/a\fb',
      '/a\u0001b', '/a\u007fb', '/a\u0085b', ' https://example.test/x',
      'https://example.test/x ', '/a b', 'https://éxample.test/x', '/gambar-ä.png',
    ];
    for (const url of urls) {
      await check(`<img src="${url}" onerror="bad()"><a href="${url}">link</a>`, '<a>link</a>');
    }
    for (const url of ['/', '/materi/gambar.png', '/x?a=1#b', 'http://localhost:8080/a', 'https://cdn.example.test/x-y_2.png', 'https://127.0.0.1/a']) {
      await check(`<img src="${url}"><a href="${url}">link</a>`, `<img src="${url}"><a href="${url}">link</a>`);
    }
  });

  await t.test('comments and raw script/style/foreign content are dropped, not exposed as text or markup', async () => {
    for (const tag of ['script', 'style', 'svg', 'math', 'iframe', 'object', 'template', 'textarea', 'title', 'xmp', 'noembed', 'noframes', 'noscript', 'plaintext']) {
      await check(`<p>before</p><${tag} data-x=">">secret<img src="/evil"><b>hidden</b></${tag}><p>after</p>`, '<p>before</p><p>after</p>');
      await check(`<p>before</p><${tag}/>secret<img src="/evil">`, '<p>before</p>');
    }
    await check('<svg><svg><img src="/evil"></svg>secret</svg><p>safe</p>', '<p>safe</p>');
    await check('a<!-- <img src="/evil"> -->b', 'ab');
    await check('a<!--><img src="/evil">', 'a');
    await check('a<!-- unclosed', 'a');
    await check('<script/bad>secret</script><p>safe</p>', '<p>safe</p>');
    await check('<!DOCTYPE html><?bad?><p>safe</p>', '<p>safe</p>');
  });

  await t.test('malformed quotes, duplicates, missing delimiters and controls fail closed', async () => {
    for (const input of [
      '<img src="/ok"alt="x">', '<img src="/ok" SRC="/other">',
      '<img src="/ok" alt="x"alt="y">', '<img src="/ok" / bad>',
      '<img src="/ok" alt=`bad`>', '<img src="/ok" alt=x=y>', '<img src="/ok" <b>',
    ]) await check(`${input}<p>safe</p>`, '<p>safe</p>');
    for (const input of ['<img src="/ok', '<img src="/ok" alt=\'unterminated>', '<img src="/ok" alt="x\\" onerror="unterminated>']) {
      await check(`prefix${input}<p>hidden</p>`, 'prefix');
    }
    await check('prefix<b', 'prefix');
    await check('prefix<', 'prefix');
    await check('prefix<b<p>hidden</p>', 'prefixhidden</p>');
    // A backslash never escapes a closing HTML quote; following event is discarded.
    await check('<img src="/ok" alt="x\\" onerror="bad()"><b>safe</b>', '<img src="/ok" alt="x\\"><b>safe</b>');
    await check('<img src="/ok" disabled alt="ok">', '<img src="/ok" alt="ok">');
    await check('<img src="/ok" alt="a\u0001b\u007fc\u0085d">', '<img src="/ok" alt="abcd">');
    await check("A & B > \"C\" 'D' &lt;b&gt; &#60;img&#62; &unknown; &amp;lt;\u0001",
      "A &amp; B &gt; &quot;C&quot; &#39;D&#39; &lt;b&gt; &amp;#60;img&amp;#62; &amp;unknown; &amp;lt;");
  });

  await t.test('actual authenticated RPC: image insert/update/list/reload and untouched legacy material', async () => {
    await db.exec("SET ROLE authenticated; SELECT set_config('test.uid','00000000-0000-0000-0000-000000000001',false); SELECT set_config('test.admin','true',false)");
    const html = "<h1>Materi</h1><p>Gambar &amp; tabel</p><img src=\"https://cdn.example.test/diagram.png\" alt=\"A &gt; B\" width=\"640\" height=\"480\"><a href=\"/materi/bab-1\">Baca</a><table><tbody><tr><td>1</td></tr></tbody></table>";
    let row = await save(null, { subject_code: 'MTK', theme: 'Tema', topic: 'Gambar', icon: 'https://cdn.example.test/icon.png', learning_material: html, learning_material_url: '' });
    assert.equal(row.learning_material, html);
    row = await save(row.id, { topic: 'Gambar baru' });
    assert.equal(row.learning_material, html);
    assert.equal(row.icon, 'https://cdn.example.test/icon.png');
    const list = (await db.query("SELECT public.admin_master_list('subject_topics') value")).rows[0].value.rows;
    assert.equal(list.find(item => item.id === row.id).learning_material, html);
    const legacy = list.find(item => item.topic === 'Untouched');
    assert.equal((await save(legacy.id, { topic: 'Still untouched' })).learning_material, '<p style="color:red">legacy</p>');
    assert.equal((await save(row.id, { learning_material: '<img src="javascript:alert(1)"><script>secret</script><img src="/safe.png" onerror="bad()">' })).learning_material, '<img src="/safe.png">');
    for (const url of ['/a%0ab', '/%255c', '/%2f%2fevil.test', '/&#92;evil.test', '//evil.test', 'https://user:pass@example.test/x']) {
      const saved = await save(row.id, { learning_material: `<img src="${url}"><a href="${url}">link</a><img src="/safe.png">` });
      assert.equal(saved.learning_material, '<a>link</a><img src="/safe.png">');
      const stored = (await db.query("SELECT public.admin_master_list('subject_topics') value")).rows[0].value.rows.find(item => item.id === row.id);
      assert.equal(stored.learning_material, saved.learning_material);
    }
    const boundary = await save(row.id, { learning_material: 'a'.repeat(262144) });
    assert.equal(boundary.learning_material.length, 262144);
    await save(row.id, { learning_material: '<img src="/safe.png">' });
    await assert.rejects(save(row.id, { learning_material: 'a'.repeat(262145) }), error => error.code === '22023');
    await assert.rejects(save(row.id, { learning_material: 'é'.repeat(131073) }), error => error.code === '22023');
    assert.equal((await db.query("SELECT public.admin_master_list('subject_topics') value")).rows[0].value.rows.find(item => item.id === row.id).learning_material, '<img src="/safe.png">');
    await db.exec('RESET ROLE');
    await db.exec(migration);
    assert.equal((await db.query('SELECT learning_material FROM subject_topics WHERE id=$1', [legacy.id])).rows[0].learning_material, '<p style="color:red">legacy</p>');
    assert.equal((await db.query('SELECT learning_material FROM subject_topics WHERE id=$1', [row.id])).rows[0].learning_material, '<img src="/safe.png">');
  });

  await t.test('actual admin RPC formula insert/edit/list/reload and malicious attribute stripping', async () => {
    await db.exec("SET ROLE authenticated; SELECT set_config('test.admin','true',false)");
    const formula = source => `<p><span data-math="${source}" data-display="display"></span><sup>2</sup><sub>n</sub></p>`;
    let row = await save(null, { subject_code: 'MTK', theme: 'Math', topic: 'Formula', learning_material: formula('\\frac{1}{2}') });
    assert.equal(row.learning_material, formula('\\frac{1}{2}'));
    row = await save(row.id, { learning_material: formula('x^{2} + \\sqrt{x} + α') });
    assert.equal(row.learning_material, formula('x^{2} + \\sqrt{x} + α'));
    const list = (await db.query("SELECT public.admin_master_list('subject_topics') value")).rows[0].value.rows;
    assert.equal(list.find(item => item.id === row.id).learning_material, row.learning_material);
    row = await save(row.id, { learning_material: '<span data-math="x^{2}" data-display="inline" onclick="evil()" style="color:red" tabindex="0"><svg>bad</svg></span>' });
    assert.equal(row.learning_material, '<span data-math="x^{2}" data-display="inline"></span>');
    row = await save(row.id, { learning_material: '<span data-math="\\href{javascript:evil}{x}" data-display="inline"></span>' });
    assert.equal(row.learning_material, '<span></span>');
    await db.exec('RESET ROLE');
  });
  await t.test('settings protections, helper ACL and non-admin RPC denial survive upgrade', async () => {
    const helpers = ['sanitize_learning_material', 'escape_learning_material_html', 'learning_material_url_is_safe', 'learning_material_math_is_safe'];
    for (const role of ['anon', 'authenticated']) {
      for (const helper of helpers) {
        const acl = (await db.query('SELECT has_function_privilege($1,$2,\'EXECUTE\') allowed', [role, `private.${helper}(text)`])).rows[0].allowed;
        assert.equal(acl, false);
      }
      await db.exec(`SET ROLE ${role}`);
      await assert.rejects(db.query('SELECT * FROM settings'), denied);
      if (role === 'authenticated') {
        await db.exec("SELECT set_config('test.admin','false',false)");
        await assert.rejects(save(null, { subject_code: 'X', theme: 'X', topic: 'X' }), denied);
        await assert.rejects(db.query("SELECT public.get_setting('SECRET')"), denied);
        await db.query("SELECT public.get_setting('TRIAL_TRYOUT_COUNTER')");
      }
      await db.exec('RESET ROLE');
    }
    await assert.rejects(db.query(`INSERT INTO settings("group",name,type,value,options,description) VALUES ('SYSTEM','BAD','BOOL','true','','')`), error => error.code === '22023');
    await assert.rejects(db.query(`INSERT INTO settings("group",name,type,value,options,description) VALUES ('SYSTEM','BAD','JSON','','','')`), error => error.code === '22023');
  });

  await t.test('deterministic adversarial combinations remain within vocabulary and idempotent', async () => {
    const pieces = ['<p>', '</p>', '<img src="/x" alt="<x>">', '<!--', '-->', '<svg>', '</svg>',
      '<script>', '</script>', '<img src="/%5c">', '<a href="/ok">', '</a>', '<', '>', '"', "'", '&', '&#x3c;',
      '<b onclick="x">', '<table><tr><td>', '</td></tr></table>', '<img src="/x"alt="bad">', '\\', '\u0001'];
    let seed = 42;
    for (let sample = 0; sample < 150; sample++) {
      let input = '';
      for (let part = 0; part < 12; part++) {
        seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
        input += pieces[seed % pieces.length];
      }
      const output = await sanitize(input);
      assertVocabulary(output);
      assert.equal(await sanitize(output), output, JSON.stringify(input));
    }
  });
});
