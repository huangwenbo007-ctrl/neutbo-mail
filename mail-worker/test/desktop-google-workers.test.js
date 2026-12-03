import { env, fetchMock, SELF } from 'cloudflare:test';
import { afterEach, beforeEach, expect, it } from 'vitest';
import settingService from '../src/service/setting-service';

const site = 'https://local.test';
const api = site + '/api/oauth/desktop';
const email = 'desktop@example.com';
const subject = 'desktop-google-fixture';
const state = 'a'.repeat(64);
const verifier = 'b'.repeat(64);
const hash = async value => new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value)));

beforeEach(async () => {
  fetchMock.activate();
  fetchMock.disableNetConnect();
  const init = await SELF.fetch(site + '/api/init/local-integration-tests-only');
  expect(await init.text()).toBe('success');
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='fixture-client', google_client_secret='fixture-secret'").run();
  await settingService.refresh({ env, set() {} });
  const user = await env.db.prepare("INSERT INTO user (email, password, salt) VALUES (?, 'unused', 'unused') RETURNING user_id")
    .bind(email).first();
  await env.db.batch([
    env.db.prepare("INSERT INTO account (user_id, email, name) VALUES (?, ?, 'Desktop Reader')").bind(user.user_id, email),
    env.db.prepare("INSERT INTO oauth (user_id, oauth_user_id, platform) VALUES (?, ?, 'google')").bind(user.user_id, subject),
  ]);
});

afterEach(() => {
  fetchMock.assertNoPendingInterceptors();
  fetchMock.deactivate();
});

async function begin() {
  const challenge = Array.from(await hash(verifier), b => b.toString(16).padStart(2, '0')).join('');
  const start = await SELF.fetch(api + '/google/start?' + new URLSearchParams({ port: '49252', state, challenge }),
    { redirect: 'manual' });
  expect(start.status).toBe(302);
  expect(start.headers.get('Cache-Control')).toBe('no-store');
  const cookieHeader = start.headers.get('Set-Cookie');
  expect(cookieHeader).toMatch(/HttpOnly/i);
  expect(cookieHeader).toMatch(/Secure/i);
  const cookie = cookieHeader.split(';')[0];
  const auth = new URL(start.headers.get('Location'));
  expect(auth.origin).toBe('https://accounts.google.com');
  expect(auth.searchParams.get('redirect_uri')).toBe(site + '/login');
  expect(auth.searchParams.get('scope')).toBe('openid profile email');
  expect(auth.searchParams.get('code_challenge_method')).toBe('S256');
  const callback = site + '/login?' + new URLSearchParams({
    code: 'fixture-google-code', state: auth.searchParams.get('state'),
  });
  return { auth, callback, cookie };
}

function mockGoogle(auth, googleSubject = subject) {
  let googleVerifier;
  fetchMock.get('https://oauth2.googleapis.com').intercept({ path: '/token', method: 'POST' }).reply(200, options => {
    const form = new URLSearchParams(options.body);
    expect(form.get('code')).toBe('fixture-google-code');
    expect(form.get('redirect_uri')).toBe(site + '/login');
    googleVerifier = form.get('code_verifier');
    return JSON.stringify({ access_token: 'fixture-google-access' });
  });
  fetchMock.get('https://openidconnect.googleapis.com').intercept({
    path: '/v1/userinfo', method: 'GET', headers: { Authorization: 'Bearer fixture-google-access' },
  }).reply(200, JSON.stringify({ sub: googleSubject, email: 'desktop@gmail.com', email_verified: true }));
  return async () => {
    expect(googleVerifier).toMatch(/^[0-9a-f]{64}$/);
    const challenge = btoa(String.fromCharCode(...await hash(googleVerifier)))
      .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    expect(challenge).toBe(auth.searchParams.get('code_challenge'));
  };
}

async function finish({ callback, cookie }) {
  const response = await SELF.fetch(callback, { redirect: 'manual', headers: { Cookie: cookie } });
  expect(response.status).toBe(302);
  expect(response.headers.get('Cache-Control')).toBe('no-store');
  const local = new URL(response.headers.get('Location'));
  expect(local.origin).toBe('http://127.0.0.1:49252');
  expect(local.searchParams.get('state')).toBe(state);
  return local.searchParams;
}

async function exchange(code, proof = verifier) {
  return (await SELF.fetch(api + '/exchange', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ code, verifier: proof }),
  })).json();
}

it('signs in a bound Google account with a one-time code and the desktop verifier', async () => {
  const status = await (await SELF.fetch(api + '/status')).json();
  expect(status.data.enabled).toBe(true);
  const started = await begin();
  expect((await SELF.fetch(started.callback, { redirect: 'manual' })).status).toBe(400);
  const checkPkce = mockGoogle(started.auth);
  const local = await finish(started);
  await checkPkce();
  expect([...local.keys()].sort()).toEqual(['code', 'state']);
  const code = local.get('code');
  expect(code).toMatch(/^[0-9a-f]{64}$/);
  expect((await exchange(code, 'c'.repeat(64))).code).toBe(401);
  const session = await exchange(code);
  expect(session.code).toBe(200);
  const profile = await (await SELF.fetch(site + '/api/my/loginUserInfo',
    { headers: { Authorization: session.data.token } })).json();
  expect(profile.data.account.email).toBe(email);
  expect((await exchange(code)).code).toBe(401);
});

it('returns to the desktop with instructions to bind an unknown Google account', async () => {
  const started = await begin();
  const checkPkce = mockGoogle(started.auth, 'unbound-google-fixture');
  const local = await finish(started);
  await checkPkce();
  expect(local.get('error')).toBe('bind_required');
  expect(local.has('code')).toBe(false);
  expect((await env.db.prepare('SELECT count(*) AS n FROM desktop_login_code').first()).n).toBe(0);
});

it('detects the missing desktop login table before opening Google', async () => {
  await env.db.prepare('DROP TABLE desktop_login_code').run();
  const status = await (await SELF.fetch(api + '/status')).json();
  expect(status.data.enabled).toBe(false);
});

it('rejects a previously issued code when the account session generation changes', async () => {
  const started = await begin();
  const checkPkce = mockGoogle(started.auth);
  const local = await finish(started);
  await checkPkce();
  await env.db.prepare('INSERT INTO account_session_generation (user_id, generation) SELECT user_id, 1 FROM user WHERE email = ?')
    .bind(email).run();
  expect((await exchange(local.get('code'))).code).toBe(401);
});
