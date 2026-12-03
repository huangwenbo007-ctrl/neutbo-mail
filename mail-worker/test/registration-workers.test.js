import { SELF, env, fetchMock } from 'cloudflare:test';
import { beforeEach, afterEach, expect, it, vi } from 'vitest';
import settingService from '../src/service/setting-service';
import { sign } from 'hono/jwt';
import worker from '../src/index';
import s3Service from '../src/service/s3-service';
import jwtUtils from '../src/utils/jwt-utils';

beforeEach(async () => {
  fetchMock.activate();
  fetchMock.disableNetConnect();
  const response = await SELF.fetch('https://local.test/api/init/local-integration-tests-only');
  expect(await response.text()).toBe('success');
  await env.db.prepare('UPDATE setting SET register=0, reg_key=1, register_verify=1, resend_tokens=?')
    .bind(JSON.stringify({'example.com':'test-resend-token'})).run();
  await refresh();
});
afterEach(() => { fetchMock.assertNoPendingInterceptors(); fetchMock.deactivate(); });

async function refresh() { await settingService.refresh({env, set() {}}); }
async function post(path, body, ip = '192.0.2.20') {
  const response = await SELF.fetch('https://local.test/api' + path, {
    method:'POST', headers:{'Content-Type':'application/json', 'CF-Connecting-IP':ip}, body:JSON.stringify(body),
  });
  return response.json();
}
async function proof(address = 'receiver@external.test') {
  let sentCode;
  fetchMock.get('https://api.resend.com').intercept({path:'/emails', method:'POST'}).reply(200, (options) => {
    const mail = JSON.parse(options.body);
    expect(mail.from).toContain('no-reply@example.com');
    expect(mail.to).toEqual([address]);
    sentCode = mail.text.match(/\b\d{6}\b/)[0];
    return JSON.stringify({id:'mock-email-id'});
  });
  const result = await post('/register/email-code', {externalEmail:address});
  expect(result.code).toBe(200);
  return {externalEmail:address, emailChallenge:result.data.challenge, emailVerificationCode:sentCode};
}

it('serves the public home at root and preserves mailbox and other methods', async () => {
  const requests = [];
  const assets = { fetch: async request => {
    requests.push({path: new URL(request.url).pathname, method: request.method});
    return new Response('asset');
  }};
  await worker.fetch(new Request('https://local.test/'), {assets}, {});
  await worker.fetch(new Request('https://local.test/', {method:'HEAD'}), {assets}, {});
  await worker.fetch(new Request('https://local.test/login'), {assets}, {});
  await worker.fetch(new Request('https://local.test/', {method:'POST'}), {assets}, {});
  expect(requests).toEqual([
    {path:'/about', method:'GET'},
    {path:'/about', method:'HEAD'},
    {path:'/login', method:'GET'},
    {path:'/', method:'POST'},
  ]);
});

it('initializes the verification schema and rejects registration without email proof', async () => {
  const response = await SELF.fetch('https://local.test/api/register', {
    method: 'POST', headers: {'Content-Type':'application/json', 'CF-Connecting-IP':'192.0.2.20'},
    body: JSON.stringify({ email:'new@example.com', password:'test-password' }),
  });
  const result = await response.json();
  expect(result.code).not.toBe(200);
  const row = await env.db.prepare("SELECT count(*) AS n FROM user WHERE email='new@example.com'").first();
  expect(row.n).toBe(0);
});

it('registers and logs in with an emailed code, then rejects replay', async () => {
  const verified = await proof();
  expect((await post('/register', {email:'verified@example.com', password:'test-password', ...verified})).code).toBe(200);
  const login = await post('/login', {email:'verified@example.com', password:'test-password'});
  expect(login.code).toBe(200);
  expect(typeof login.data.token).toBe('string');
  expect((await post('/register', {email:'replay@example.com', password:'test-password', ...verified})).code).not.toBe(200);
});

async function registerPasswordUser(email, externalEmail) {
  const credentials = { email, password: 'test-password' };
  const verified = await proof(externalEmail);
  expect((await post('/register', {...credentials, ...verified})).code).toBe(200);
  return credentials;
}

it('serves attachment bytes only for the authenticated mailbox and selected message', async () => {
  const account = await registerPasswordUser('attachment-owner@example.com');
  const token = (await post('/login', account)).data.token;
  const mailbox = await env.db.prepare('SELECT user_id, account_id FROM account WHERE email = ?')
    .bind(account.email).first();
  const { email_id } = await env.db.prepare(
    'INSERT INTO email (user_id, account_id, subject) VALUES (?, ?, ?) RETURNING email_id'
  ).bind(mailbox.user_id, mailbox.account_id, 'Attachment fixture').first();
  const key = 'attachments/private-download-fixture.txt';
  const { att_id } = await env.db.prepare(
    'INSERT INTO attachments (user_id, account_id, email_id, key, filename) VALUES (?, ?, ?, ?, ?) RETURNING att_id'
  ).bind(mailbox.user_id, mailbox.account_id, email_id, key, 'fixture.txt').first();
  await env.kv.put(key, 'sample attachment', {metadata: {contentType: 'text/plain'}});

  const url = (id) => 'https://local.test/api/email/attachment?emailId=' + id + '&attId=' + att_id;
  const request = (id, authorization) => SELF.fetch(url(id), {headers: {Authorization: authorization}});
  const allowed = await request(email_id, token);
  expect(allowed.status).toBe(200);
  expect(allowed.headers.get('content-type')).toBe('application/octet-stream');
  expect(allowed.headers.get('cache-control')).toBe('private, no-store');
  expect(await allowed.text()).toBe('sample attachment');
  expect((await request(email_id + 1, token)).status).toBe(404);

  const another = await registerPasswordUser('other-reader@example.com', 'another-reader@external.test');
  const otherToken = (await post('/login', another)).data.token;
  expect((await request(email_id, otherToken)).status).toBe(404);
});

it('updates the unread flag for an owned mail and keeps the existing read route', async () => {
  const account = await registerPasswordUser('unread-fixture@example.com');
  const token = (await post('/login', account)).data.token;
  const mailbox = await env.db.prepare('SELECT user_id, account_id FROM account WHERE email = ?')
    .bind(account.email).first();
  const { email_id } = await env.db.prepare(
    'INSERT INTO email (user_id, account_id, unread) VALUES (?, ?, 0) RETURNING email_id'
  ).bind(mailbox.user_id, mailbox.account_id).first();
  const setRead = async (path) => {
    const response = await SELF.fetch('https://local.test/api/email/' + path, {
      method: 'PUT',
      headers: { Authorization: token, 'Content-Type': 'application/json' },
      body: JSON.stringify({ emailIds: [email_id] }),
    });
    expect((await response.json()).code).toBe(200);
    return await env.db.prepare('SELECT unread FROM email WHERE email_id = ?')
      .bind(email_id).first('unread');
  };
  expect(await setRead('read')).toBe(1);
  expect(await setRead('unread')).toBe(0);
});

it('filters starred mail by mailbox and search while keeping the legacy combined view', async () => {
  const credentials = await registerPasswordUser('starred-fixture@example.com');
  const token = (await post('/login', credentials)).data.token;
  const mailbox = await env.db.prepare('SELECT user_id, account_id FROM account WHERE email = ?')
    .bind(credentials.email).first();
  const alias = await env.db.prepare(
    'INSERT INTO account (user_id, email) VALUES (?, ?) RETURNING account_id'
  ).bind(mailbox.user_id, 'alias@example.com').first('account_id');
  for (const [id, subject] of [[mailbox.account_id, 'First subject'], [alias, 'Second subject']]) {
    const emailId = await env.db.prepare(
      'INSERT INTO email (user_id, account_id, subject) VALUES (?, ?, ?) RETURNING email_id'
    ).bind(mailbox.user_id, id, subject).first('email_id');
    await env.db.prepare('INSERT INTO star (user_id, email_id) VALUES (?, ?)')
      .bind(mailbox.user_id, emailId).run();
  }
  const list = async (query) => (await SELF.fetch(
    'https://local.test/api/star/list?size=20&full=0' + query,
    {headers: {Authorization: token}},
  )).json();
  const combined = await list('');
  expect(combined.data.list).toHaveLength(2);
  const separate = await list('&accountId=' + mailbox.account_id + '&allReceive=0&searchType=subject&text=First');
  expect(separate.data.scoped).toBe(true);
  expect(separate.data.list.map(row => row.subject)).toEqual(['First subject']);
});

it('enforces the concurrent password limit across email case and resets after a minute', async () => {
  const credentials = await registerPasswordUser('limited@example.com');
  const results = await Promise.all(Array.from({length: 8}, (_, i) => post('/login', {
    email: i % 2 ? credentials.email.toUpperCase() : credentials.email,
    password: 'wrong-password',
  })));
  expect(results.filter(r => r.code === 429)).toHaveLength(3);
  expect(results.filter(r => r.code === 501)).toHaveLength(5);
  expect((await post('/login', credentials)).code).toBe(429);
  expect((await post('/login', credentials, '192.0.2.21')).code).toBe(200);
  await env.db.prepare('UPDATE password_login_rate SET window_start = unixepoch() - 60').run();
  expect((await post('/login', credentials)).code).toBe(200);
});

it('limits password attempts from one IP across different addresses', async () => {
  const results = await Promise.all(Array.from({length: 61}, (_, i) => post('/login', {
    email: `unknown-${i}@example.com`,
    password: 'test-password',
  })));
  expect(results.filter(r => r.code === 429)).toHaveLength(1);
  expect(results.filter(r => r.code === 501)).toHaveLength(60);
});

it('requires a valid hostname and action from Turnstile and still caps verified password attempts', async () => {
  const credentials = await registerPasswordUser('challenge@example.com');
  await env.db.prepare("UPDATE setting SET site_key='test-site', secret_key='test-secret'").run();
  await refresh();
  const attempt = token => post('/login', {...credentials, turnstileToken: token});
  const siteverify = (hostname, action) => {
    fetchMock.get('https://challenges.cloudflare.com')
      .intercept({path:'/turnstile/v0/siteverify',method:'POST'})
      .reply(200, JSON.stringify({success: true, hostname, action}));
  };
  for (let i = 0; i < 5; i++) {
    expect((await post('/login', {...credentials, password: 'wrong-password'})).code).toBe(501);
  }
  expect((await attempt()).code).toBe(428);
  siteverify('local.test', 'register');
  expect((await attempt('wrong-action')).code).toBe(428);
  siteverify('other.test', 'password_login');
  expect((await attempt('wrong-host')).code).toBe(428);
  siteverify('local.test', 'password_login');
  expect((await attempt('valid')).code).toBe(200);
  for (let i = 0; i < 6; i++) expect((await attempt()).code).toBe(428);
  expect((await attempt('after-limit')).code).toBe(429);
});

it('rotates a password once under a concurrent reset and preserves only the replacement session', async () => {
  const credentials = await registerPasswordUser('sessions@example.com');
  const first = (await post('/login', credentials)).data.token;
  const second = (await post('/login', credentials, '192.0.2.21')).data.token;
  const {userId, token} = await jwtUtils.verifyToken({env}, first);
  const legacy = await jwtUtils.generateToken({env}, {userId, token});
  const request = async (path, jwt, options = {}) => (await SELF.fetch('https://local.test/api/my/' + path, {
    ...options, headers:{Authorization:jwt, 'Content-Type':'application/json'},
  })).json();
  const userInfo = jwt => request('loginUserInfo', jwt);
  const reset = password => request('resetPassword', legacy, {method:'PUT',body:JSON.stringify({password})});
  expect((await userInfo(legacy)).code).toBe(200);
  expect((await userInfo(second)).code).toBe(200);

  const passwords = ['replacement-one', 'replacement-two'];
  const changes = await Promise.all(passwords.map(reset));
  expect(changes.map(r => r.code).sort()).toEqual([200, 401]);
  const successful = changes.findIndex(r => r.code === 200);
  const updatedToken = changes[successful].data.token;
  expect((await userInfo(updatedToken)).code).toBe(200);
  for (const oldToken of [legacy, first, second]) expect((await userInfo(oldToken)).code).toBe(401);
  expect((await post('/login', credentials)).code).toBe(501);
  expect((await post('/login', {...credentials, password: passwords[successful]})).code).toBe(200);
});

it('downloads older KV attachments safely and preserves empty files and names', async () => {
  await env.kv.put('attachments/old', 'Attachment fixture', {
    metadata:{contentType:'text/html; charset=UTF-8', contentDisposition:'inline; filename="历史附件.html"'},
  });
  const response = await SELF.fetch('https://local.test/attachments/old');
  expect(response.status).toBe(200);
  expect(response.headers.get('Content-Type')).toBe('application/octet-stream');
  expect(response.headers.get('Content-Disposition')).toMatch(/^attachment; .*filename\*=UTF-8''%E5%8E%86/);
  expect(response.headers.get('X-Content-Type-Options')).toBe('nosniff');
  expect(response.headers.get('Content-Security-Policy')).toBe('sandbox');
  expect(response.headers.get('Cache-Control')).toBe('no-store');
  expect(await response.text()).toBe('Attachment fixture');

  await env.kv.put('attachments/empty', new ArrayBuffer(0));
  const empty = await SELF.fetch('https://local.test/oss/attachments/empty');
  expect(empty.status).toBe(200);
  expect((await empty.arrayBuffer()).byteLength).toBe(0);
  const missing = await SELF.fetch('https://local.test/attachments/missing');
  expect(missing.status).toBe(404);
  await missing.text();
});

it('keeps raster previews in R2 and applies the same attachment policy to S3 downloads', async () => {
  const storageEnv = {db:env.db, kv:env.kv, domain:env.domain};
  const raster = await worker.fetch(new Request('https://local.test/static/background'), {
    ...storageEnv, r2:{get:async () => ({
      body: new Uint8Array([137, 80, 78, 71]),
      httpMetadata:{contentType:'image/png', contentDisposition:'inline; filename=background.png', cacheControl:'public, max-age=600'},
    })},
  }, {});
  expect(raster.headers.get('Content-Type')).toBe('image/png');
  expect(raster.headers.get('Content-Disposition')).toMatch(/^inline; .*filename="background.png"/);
  expect(raster.headers.get('Cache-Control')).toBe('public, max-age=600');
  await raster.arrayBuffer();

  await env.db.prepare("UPDATE setting SET bucket='fixture', endpoint='s3.example.test', s3_access_key='test-key', s3_secret_key='test-secret'").run();
  await refresh();
  const client = vi.spyOn(s3Service, 'client').mockResolvedValue({send:async () => ({
    Body:'Attachment fixture', ContentType:'image/svg+xml',
    ContentDisposition:"inline; filename*=UTF-8''%E5%AE%89%E5%85%A8.svg",
  })});
  try {
    const response = await worker.fetch(new Request('https://local.test/oss/attachments/svg'), storageEnv, {});
    expect(response.headers.get('Content-Type')).toBe('application/octet-stream');
    expect(response.headers.get('Content-Disposition')).toMatch(/^attachment; .*filename\*=UTF-8''%E5%AE%89%E5%85%A8.svg$/);
    expect(await response.text()).toBe('Attachment fixture');
  } finally {
    client.mockRestore();
  }
});

it('keeps invitation and Turnstile checks before email code consumption', async () => {
  const verified = await proof();
  await env.db.prepare('UPDATE setting SET reg_key=0, register_verify=0').run();
  await refresh();
  const params = {email:'protected@example.com', password:'test-password', ...verified};
  expect((await post('/register', params)).code).not.toBe(200);
  const role = await env.db.prepare('SELECT role_id FROM role LIMIT 1').first();
  await env.db.prepare("INSERT INTO reg_key (code,count,role_id,expire_time) VALUES ('test-invite',1,?,'2099-01-01 00:00:00')").bind(role.role_id).run();
  expect((await post('/register', {...params, code:'test-invite'})).code).toBe(400);
  fetchMock.get('https://challenges.cloudflare.com').intercept({path:'/turnstile/v0/siteverify',method:'POST'}).reply(200,JSON.stringify({success:true}));
  expect((await post('/register', {...params, code:'test-invite',token:'test-turnstile'})).code).toBe(200);
  expect((await env.db.prepare("SELECT count FROM reg_key WHERE code='test-invite'").first()).count).toBe(0);
});

it('rejects mail provider errors without returning a usable challenge', async () => {
  fetchMock.get('https://api.resend.com').intercept({path:'/emails',method:'POST'}).reply(403,JSON.stringify({name:'validation_error',message:'test failure'}));
  const result = await post('/register/email-code',{externalEmail:'receiver@external.test'});
  expect(result.code).not.toBe(200);
  expect(result.data).toBeUndefined();
});

it.each([
  [401, 'API key is invalid: re_private_test_value', 'Resend 密钥无效或未启用'],
  [403, 'The example.com domain is not verified. Please, add and verify your domain.', '发信域名尚未通过 Resend 验证'],
])('reports a safe diagnosis for provider status %s', async (status, message, expected) => {
  fetchMock.get('https://api.resend.com').intercept({path:'/emails',method:'POST'}).reply(status,JSON.stringify({name:'validation_error',message}));
  const result = await post('/register/email-code',{externalEmail:'receiver@external.test'});
  expect(result.code).not.toBe(200);
  expect(result.message).toContain(expected);
  expect(result.message).not.toContain('re_private_test_value');
  expect(result.data).toBeUndefined();
});

async function googleLogin(subject = 'google-test-user', overrides = {}) {
  fetchMock.get('https://oauth2.googleapis.com').intercept({path:'/token', method:'POST'}).reply(200, options => {
    expect(new URLSearchParams(options.body).get('code_verifier')).toBe('a'.repeat(64));
    return JSON.stringify({access_token:'mock-google-access-token'});
  });
  fetchMock.get('https://openidconnect.googleapis.com').intercept({path:'/v1/userinfo', method:'GET'}).reply(200, JSON.stringify({sub:subject, email:'person@gmail.com', email_verified:true, name:'Test', ...overrides}));
  return post('/oauth/google/login', {code:'mock-auth-code',redirectUri:'https://local.test/login',codeVerifier:'a'.repeat(64)});
}

it('accepts a verified Google email without an extra code and supports subsequent login', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const oauth = await googleLogin();
  expect(oauth.code).toBe(200);
  expect(oauth.data.token).toBeNull();
  expect(typeof oauth.data.bindToken).toBe('string');
  expect(oauth.data.verifiedGoogleEmail).toBe('person@gmail.com');
  const params = {email:'oauth@example.com', oauthUserId:'google-test-user'};
  const bind = async (body) => {
    const response = await SELF.fetch('https://local.test/api/oauth/bindUser', {
      method:'PUT', headers:{'Content-Type':'application/json','CF-Connecting-IP':'192.0.2.20'}, body:JSON.stringify(body),
    });
    return response.json();
  };
  expect((await bind(params)).code).not.toBe(200);
  expect((await bind({...params, bindToken:'fake'})).code).not.toBe(200);
  const expired = await sign({purpose:'oauth-registration',oauthId:oauth.data.userInfo.oauthId,platform:'google',exp:Math.floor(Date.now()/1000)-1},env.jwt_secret+':oauth-registration:v1','HS256');
  expect((await bind({...params,bindToken:expired})).code).not.toBe(200);
  const legacy = await sign({purpose:'oauth-registration',oauthId:oauth.data.userInfo.oauthId,platform:'google',exp:Math.floor(Date.now()/1000)+300},env.jwt_secret+':oauth-registration:v1','HS256');
  expect((await bind({...params, bindToken:legacy, verifiedGoogleEmail:'forged@gmail.com'})).code).not.toBe(200);
  expect((await env.db.prepare("SELECT count(*) AS n FROM user WHERE email='oauth@example.com'").first()).n).toBe(0);
  const bound = await bind({...params,bindToken:oauth.data.bindToken,externalEmail:'forged@other.test'});
  expect(bound.code).toBe(200);
  expect(typeof bound.data.token).toBe('string');
  expect((await env.db.prepare("SELECT username FROM oauth WHERE oauth_user_id='google-test-user'").first()).username).toBe('person@gmail.com');
  expect((await bind({...params,bindToken:oauth.data.bindToken})).code).not.toBe(200);
  await env.db.prepare('UPDATE setting SET register=1').run();
  await refresh();
  const later = await googleLogin();
  expect(later.code).toBe(200);
  expect(typeof later.data.token).toBe('string');
});

it.each([
  { email_verified: false },
  { email_verified: 'true' },
  { email: '' },
  { email: 'person@example.com' },
])('rejects unverified or non-external Google email: %j', async overrides => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const result = await googleLogin('invalid-google', overrides);
  expect(result.code).not.toBe(200);
  expect(result.data?.bindToken).toBeUndefined();
  expect((await env.db.prepare("SELECT count(*) AS n FROM user WHERE email='invalid@example.com'").first()).n).toBe(0);
});

it('rejects Google code exchange without PKCE and does not confuse provider identities', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await env.db.prepare("INSERT INTO oauth (oauth_user_id,platform,user_id) VALUES ('same-id','github',42)").run();
  await refresh();
  expect((await post('/oauth/google/login',{code:'mock-auth-code',redirectUri:'https://local.test/login'})).code).not.toBe(200);
  const result = await googleLogin('same-id');
  expect(result.code).toBe(200);
  expect(result.data.token).toBeNull();
  expect(result.data.userInfo.platform).toBe('google');
});

it('does not bypass a closed registration setting for Google binding', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const oauth = await googleLogin('google-closed');
  const verified = await proof();
  await env.db.prepare('UPDATE setting SET register=1').run();
  await refresh();
  const response = await SELF.fetch('https://local.test/api/oauth/bindUser',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify({email:'closed@example.com',bindToken:oauth.data.bindToken,...verified})});
  expect((await response.json()).code).not.toBe(200);
  expect((await env.db.prepare("SELECT count(*) AS n FROM user WHERE email='closed@example.com'").first()).n).toBe(0);
  expect((await env.db.prepare("SELECT user_id FROM oauth WHERE oauth_user_id='google-closed'").first()).user_id).toBe(0);
});

it('allows only one account to bind the same Google identity concurrently', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const oauth = await googleLogin('google-race');
  const proofA = await proof('race-a@external.test');
  const proofB = await proof('race-b@external.test');
  const bind = async body => (await SELF.fetch('https://local.test/api/oauth/bindUser',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)})).json();
  const responses = await Promise.all([
    bind({email:'race-a@example.com',bindToken:oauth.data.bindToken,...proofA}),
    bind({email:'race-b@example.com',bindToken:oauth.data.bindToken,...proofB}),
  ]);
  expect(responses.filter(r => r.code === 200)).toHaveLength(1);
  const users = await env.db.prepare("SELECT count(*) AS n FROM user WHERE email IN ('race-a@example.com','race-b@example.com')").first();
  expect(users.n).toBe(1);
});

it('rolls back a failed mailbox insert so the Google identity can be retried', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const oauth = await googleLogin('google-interrupted');
  const verified = await proof('first@external.test');
  await env.db.prepare('UPDATE setting SET reg_key=0').run();
  const role = await env.db.prepare('SELECT role_id FROM role LIMIT 1').first();
  await env.db.prepare("INSERT INTO reg_key (code,count,role_id,expire_time) VALUES ('recovery-invite',1,?,'2099-01-01 00:00:00')").bind(role.role_id).run();
  await refresh();
  await env.db.prepare("CREATE TRIGGER simulate_account_failure BEFORE INSERT ON account BEGIN SELECT RAISE(ABORT, 'simulated failure'); END").run();
  const bind = async body => (await SELF.fetch('https://local.test/api/oauth/bindUser',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)})).json();
  expect((await bind({email:'recovery@example.com',bindToken:oauth.data.bindToken,code:'recovery-invite',...verified})).code).not.toBe(200);
  expect((await env.db.prepare("SELECT count(*) AS n FROM user WHERE email='recovery@example.com'").first()).n).toBe(0);
  expect((await env.db.prepare("SELECT user_id FROM oauth WHERE oauth_user_id='google-interrupted'").first()).user_id).toBe(0);
  expect((await env.db.prepare("SELECT count FROM reg_key WHERE code='recovery-invite'").first()).count).toBe(1);
  await env.db.prepare('DROP TRIGGER simulate_account_failure').run();
  const retryProof = await proof('retry@external.test');
  expect((await bind({email:'recovery@example.com',bindToken:oauth.data.bindToken,code:'recovery-invite',...retryProof})).code).toBe(200);
  expect((await env.db.prepare("SELECT count FROM reg_key WHERE code='recovery-invite'").first()).count).toBe(0);
});

it('uses a single remaining invitation only once across concurrent Google registrations', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const a = await googleLogin('invite-race-a');
  const b = await googleLogin('invite-race-b');
  const proofA = await proof('invite-a@external.test');
  const proofB = await proof('invite-b@external.test');
  await env.db.prepare('UPDATE setting SET reg_key=0').run();
  const role = await env.db.prepare('SELECT role_id FROM role LIMIT 1').first();
  await env.db.prepare("INSERT INTO reg_key (code,count,role_id,expire_time) VALUES ('last-invite',1,?,'2099-01-01 00:00:00')").bind(role.role_id).run();
  await refresh();
  const bind = async body => (await SELF.fetch('https://local.test/api/oauth/bindUser',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)})).json();
  const responses = await Promise.all([
    bind({email:'invite-a@example.com',bindToken:a.data.bindToken,code:'last-invite',...proofA}),
    bind({email:'invite-b@example.com',bindToken:b.data.bindToken,code:'last-invite',...proofB}),
  ]);
  expect(responses.filter(r => r.code === 200)).toHaveLength(1);
  expect((await env.db.prepare("SELECT count FROM reg_key WHERE code='last-invite'").first()).count).toBe(0);
  expect((await env.db.prepare("SELECT count(*) AS n FROM user WHERE email IN ('invite-a@example.com','invite-b@example.com')").first()).n).toBe(1);
});

it('falls back to the default role if an optional invitation is used concurrently', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const a = await googleLogin('optional-race-a');
  const b = await googleLogin('optional-race-b');
  const proofA = await proof('optional-a@external.test');
  const proofB = await proof('optional-b@external.test');
  await env.db.prepare('UPDATE setting SET reg_key=2').run();
  const role = await env.db.prepare('SELECT role_id FROM role LIMIT 1').first();
  await env.db.prepare("INSERT INTO reg_key (code,count,role_id,expire_time) VALUES ('optional-invite',1,?,'2099-01-01 00:00:00')").bind(role.role_id).run();
  await refresh();
  const bind = async body => (await SELF.fetch('https://local.test/api/oauth/bindUser',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)})).json();
  const responses = await Promise.all([
    bind({email:'optional-a@example.com',bindToken:a.data.bindToken,code:'optional-invite',...proofA}),
    bind({email:'optional-b@example.com',bindToken:b.data.bindToken,code:'optional-invite',...proofB}),
  ]);
  expect(responses.filter(r => r.code === 200)).toHaveLength(2);
  expect((await env.db.prepare("SELECT count FROM reg_key WHERE code='optional-invite'").first()).count).toBe(0);
  expect((await env.db.prepare("SELECT count(*) AS n FROM user WHERE email IN ('optional-a@example.com','optional-b@example.com')").first()).n).toBe(2);
});

it('enforces invitation and Turnstile for Google registration', async () => {
  await env.db.prepare("UPDATE setting SET google_switch=0, google_client_id='test-client', google_client_secret='test-secret'").run();
  await refresh();
  const oauth = await googleLogin('google-protected');
  const verified = await proof();
  await env.db.prepare('UPDATE setting SET reg_key=0, register_verify=0').run();
  await refresh();
  const params = {email:'google-protected@example.com',bindToken:oauth.data.bindToken,...verified};
  const bind = async body => (await SELF.fetch('https://local.test/api/oauth/bindUser', {method:'PUT',headers:{'Content-Type':'application/json','CF-Connecting-IP':'192.0.2.20'},body:JSON.stringify(body)})).json();
  expect((await bind(params)).code).not.toBe(200);
  const role = await env.db.prepare('SELECT role_id FROM role LIMIT 1').first();
  await env.db.prepare("INSERT INTO reg_key (code,count,role_id,expire_time) VALUES ('oauth-invite',1,?,'2099-01-01 00:00:00')").bind(role.role_id).run();
  expect((await bind({...params,code:'oauth-invite'})).code).toBe(400);
  fetchMock.get('https://challenges.cloudflare.com').intercept({path:'/turnstile/v0/siteverify',method:'POST'}).reply(200,JSON.stringify({success:true}));
  expect((await bind({...params,code:'oauth-invite',token:'test-turnstile'})).code).toBe(200);
  expect((await env.db.prepare("SELECT count FROM reg_key WHERE code='oauth-invite'").first()).count).toBe(0);
});
