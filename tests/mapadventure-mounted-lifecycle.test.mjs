import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import * as client from '../src/lib/student/mapadventure-client.js';

const require = createRequire(import.meta.url);
let jsdom;
try { jsdom = require.resolve('jsdom'); } catch {
  const cache = join(process.env.LOCALAPPDATA || 'C:/Users/Yoga 7/AppData/Local', 'npm-cache', '_npx');
  if (existsSync(cache)) for (const dir of readdirSync(cache)) {
    const candidate = join(cache, dir, 'node_modules/jsdom/lib/api.js');
    if (existsSync(candidate)) { jsdom = candidate; break; }
  }
}
assert.ok(jsdom, 'Existing jsdom required; no installs or live services.');
const { JSDOM } = await import(pathToFileURL(jsdom).href);
const dom = new JSDOM('<!doctype html><div id="root"></div>', { url: 'https://fixture.invalid/' });
for (const [name, value] of Object.entries({ window: dom.window, document: dom.window.document, sessionStorage: dom.window.sessionStorage, IS_REACT_ACT_ENVIRONMENT: true })) {
  Object.defineProperty(globalThis, name, { configurable: true, writable: true, value });
}
const React = await import('react');
const { createRoot } = await import('react-dom/client');
const { act, createElement: h, StrictMode } = React;
const { transformSync } = require('next/dist/build/swc');
let session, game, calls, revocations, hold;
const listeners = new Set();
const data = () => ({ settings: { SHOW_TIPS: '0' }, subject_code: 'math', islands: [{ id: 'island' }], nodes: [{ id: 'node', theme_id: 'island' }], session: null });
const auth = { getUser: async () => ({ data: { user: structuredClone(session?.user) } }), getSession: async () => ({ data: { session: structuredClone(session) } }), onAuthStateChange: callback => {
  listeners.add(callback); queueMicrotask(() => { if (listeners.has(callback)) callback('INITIAL_SESSION', structuredClone(session)); });
  return { data: { subscription: { unsubscribe: () => listeners.delete(callback) } } };
} };
const names = ['bootstrapMapadventure', 'settingsMapadventure', 'materialMapadventure', 'readCompleteMapadventure', 'startMapadventure', 'answerMapadventure', 'timeoutMapadventure', 'nextMapadventure', 'previousMapadventure', 'useToolMapadventure', 'buyMapadventure', 'mapadventure_complete_node', 'mapadventure_complete_island', 'mapadventure_open_gatcha'];
const actions = Object.fromEntries(names.map(name => [name, async (payload, userId) => {
  calls.push([name, payload, userId]); await hold?.(name);
  return { ok: true, userId, data: { ...data(), ...(name === 'materialMapadventure' ? { material: { nodeId: 'node', text: 'private', readToken: 'proof' } } : {}) } };
}]));
const nativeFetch = globalThis.fetch;
let redirects = [];
const portalSource = readFileSync(new URL('../src/components/portal-guard.js', import.meta.url), 'utf8');
const portalCode = transformSync(portalSource, { filename: 'portal-guard.js', jsc: { parser: { syntax: 'ecmascript', jsx: true }, transform: { react: { runtime: 'automatic' } }, target: 'es2022' }, module: { type: 'commonjs' } });
const portalModule = { exports: {} };
new Function('require', 'module', 'exports', 'window', portalCode.code)(name => {
  if (name === '@/lib/supabase') return { supabase: { auth } };
  if (name === '@/components/page-loading') return () => h('div', null, 'loading');
  if (name === '@/lib/dashboard/home-href.mjs') return { getHomeHref: () => '/home', HOME_HREF_PROFILE_COLUMNS: 'account_type' };
  return require(name);
}, portalModule, portalModule.exports, { location: { replace: path => redirects.push(path) } });
globalThis.fetch = async (_url, options) => {
  if (options.method === 'DELETE') revocations++;
  return { ok: true, status: 200, json: async () => ({ userId: session?.user.id }) };
};
const source = readFileSync(new URL('../src/components/student/mapadventure/useMapAdventure.js', import.meta.url), 'utf8');
const compiled = transformSync(source, { filename: 'useMapAdventure.js', jsc: { parser: { syntax: 'ecmascript' }, target: 'es2022' }, module: { type: 'commonjs' } });
const mod = { exports: {} };
new Function('require', 'module', 'exports', compiled.code)(name => {
  if (name === '@/lib/supabase') return { supabase: { auth,
    // Jalur RPC langsung (p_action/p_payload) menggantikan bridge; dispatcher meniru kontrak
    // fungsi public.mapadventure di database dengan memanggil action modul yang sama.
    rpc: async (_fn, params) => {
      const actionNames = { bootstrap: 'bootstrapMapadventure', settings: 'settingsMapadventure', material: 'materialMapadventure',
        read_complete: 'readCompleteMapadventure', start: 'startMapadventure', answer: 'answerMapadventure', timeout: 'timeoutMapadventure',
        next: 'nextMapadventure', previous: 'previousMapadventure', use_tool: 'useToolMapadventure', buy: 'buyMapadventure',
        complete_node: 'mapadventure_complete_node', complete_island: 'mapadventure_complete_island', gacha: 'mapadventure_open_gatcha' };
      const action = actions[actionNames[params.p_action]];
      if (!action) return { data: null, error: { message: `Unknown action ${params.p_action}` } };
      const result = await action(params.p_payload, session?.user?.id);
      return { data: result.data, error: result.ok ? null : { message: result.error || 'Gagal.' } };
    },
  } };
  if (name === '@/app/actions/mapadventure') return actions;
  if (name === '@/lib/student/mapadventure-client') return client;
  return require(name);
}, mod, mod.exports);
function Probe() { game = mod.exports.default(); return null; }
const tick = () => new Promise(done => setTimeout(done, 20));
async function emit(event, id = 'student') {
  session = id ? { user: { id }, access_token: Math.random().toString() } : null;
  await act(async () => { for (const listener of [...listeners]) listener(event, structuredClone(session)); await tick(); });
}

test('mounted actual hook: StrictMode, same-user events, explicit refresh, real identity boundary and late response', async () => {
  session = { user: { id: 'student' }, access_token: 'first' }; calls = []; revocations = 0;
  const root = createRoot(document.getElementById('root'));
  try {
    await act(async () => { root.render(h(StrictMode, null, h(Probe))); await tick(); });
    await act(tick);
    assert.equal(calls.filter(([name]) => name === 'bootstrapMapadventure').length, 1);
    await act(async () => { await game.run('material', { nodeId: 'node' }); game.setSelection({ island: 'island', node: 'node' }); });
    const state = game.state, material = game.material;
    const count = calls.length;
    for (const event of ['INITIAL_SESSION', 'SIGNED_IN', 'TOKEN_REFRESHED']) await emit(event);
    await act(async () => { window.dispatchEvent(new window.Event('blur')); window.dispatchEvent(new window.Event('focus')); document.dispatchEvent(new window.Event('visibilitychange')); await tick(); });
    assert.equal(game.state, state); assert.equal(game.material, material); assert.equal(calls.length, count); assert.equal(revocations, 0);
    await act(async () => { await game.run('bootstrap'); });
    assert.equal(calls.filter(([name]) => name === 'bootstrapMapadventure').length, 2);
    let release;
    hold = () => new Promise(resolve => { release = resolve; });
    let dismissed;
    await act(async () => { dismissed = game.run('material', { nodeId: 'node' }); await tick(); });
    await act(async () => game.closeMaterial());
    await act(async () => { release(); await dismissed; });
    assert.equal(game.material, null, 'dismissed in-flight material must not reopen');
    hold = null;
    await act(async () => { await game.run('material', { nodeId: 'different' }); });
    assert.equal(game.material, null, 'mismatched node material response must not open');
    hold = () => new Promise(resolve => { release = resolve; });
    let pending;
    await act(async () => { pending = game.run('material', { nodeId: 'node' }); await tick(); });
    await emit('SIGNED_IN', 'other');
    assert.equal(game.state, null); assert.equal(game.material, null); assert.equal(game.selection, null);
    assert.equal(sessionStorage.getItem('mapadventure-view:student:math'), null);
    await act(async () => { release(); await pending; });
    assert.equal(game.state, null); assert.equal(game.material, null); assert.ok(revocations > 0);
    hold = null;
    await emit('SIGNED_OUT', null);
    assert.equal(game.state, null);
  } finally {
    await act(async () => root.unmount());
    globalThis.fetch = nativeFetch;
  }
});

test('mounted actual PortalGuard preserves children on same-owner refresh and removes them on switch/signout', async () => {
  for (const boundary of ['SIGNED_OUT', 'SIGNED_IN']) {
    session = { user: { id: 'student' }, access_token: 'first' }; redirects = [];
    const root = createRoot(document.getElementById('root'));
    let mounts = 0;
    function Child() { React.useEffect(() => { mounts++; }, []); return h('p', { id: 'private' }, 'private'); }
    try {
      await act(async () => { root.render(h(portalModule.exports.default, null, h(Child))); await tick(); });
      const node = document.getElementById('private');
      assert.ok(node);
      for (const event of ['INITIAL_SESSION', 'SIGNED_IN', 'TOKEN_REFRESHED']) await emit(event);
      assert.equal(document.getElementById('private'), node); assert.equal(mounts, 1); assert.deepEqual(redirects, []);
      await emit(boundary, boundary === 'SIGNED_OUT' ? null : 'other');
      assert.equal(document.getElementById('private'), null); assert.deepEqual(redirects, ['/']);
    } finally { await act(async () => root.unmount()); }
  }
  dom.window.close();
});
