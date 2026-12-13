import { env, SELF, fetchMock } from 'cloudflare:test';
import { afterEach, beforeEach, expect, it } from 'vitest';
import KvConst from '../src/const/kv-const';
import jwtUtils from '../src/utils/jwt-utils';
import attService from '../src/service/att-service';

const base = 'https://local.test/api';

beforeEach(async () => {
	fetchMock.activate();
	fetchMock.disableNetConnect();
	const response = await SELF.fetch(base + '/init/local-integration-tests-only');
	expect(await response.text()).toBe('success');
});
afterEach(() => fetchMock.deactivate());

async function mailbox(email, owner) {
	const userId = owner?.userId ?? await env.db.prepare(
		"INSERT INTO user (email, password, salt) VALUES (?, '', '') RETURNING user_id"
	).bind(email).first('user_id');
	const accountId = await env.db.prepare(
		'INSERT INTO account (user_id, email) VALUES (?, ?) RETURNING account_id'
	).bind(userId, email).first('account_id');
	if (owner) return { ...owner, accountId };
	const token = crypto.randomUUID();
	await env.kv.put(KvConst.AUTH_INFO + userId, JSON.stringify({
		tokens: [token], user: { userId, email }, refreshTime: new Date().toISOString(),
	}));
	const jwt = await jwtUtils.generateToken({ env }, { userId, token, generation: 0 });
	return { accountId, userId, jwt };
}

function message(box, subject = 'Receipt', type = 0) {
	return env.db.prepare(
		'INSERT INTO email (user_id, account_id, subject, type, unread) VALUES (?, ?, ?, ?, 1) RETURNING email_id'
	).bind(box.userId, box.accountId, subject, type).first('email_id');
}

function request(box, path, body) {
	const headers = new Headers();
	if (box) headers.set('Authorization', box.jwt);
	if (body === undefined) return SELF.fetch(base + path, { headers });
	headers.set('Content-Type', 'application/json');
	return SELF.fetch(base + path, { method: 'PUT', headers, body: JSON.stringify(body) });
}

function addFile(box, emailId, key) {
	return env.db.prepare(
		'INSERT INTO attachments (user_id, account_id, email_id, key, filename) VALUES (?, ?, ?, ?, ?) RETURNING att_id'
	).bind(box.userId, box.accountId, emailId, key, 'report.txt').first('att_id');
}

it('keeps attachment lists consistent with downloads after a mailbox or message is removed', async () => {
	const owner = await mailbox('reader@example.com');
	const alias = await mailbox('other-alias@example.com', owner);
	const id = await message(owner);
	const valid = await addFile(owner, id, 'attachments/report.txt');
	await addFile(alias, id, 'attachments/inconsistent.txt');
	const files = async () => (await (await request(owner, '/email/attList?emailId=' + id)).json()).data;
	expect((await files()).map(row => row.attId)).toEqual([valid]);
	await env.db.prepare('UPDATE email SET is_del = 1 WHERE email_id = ?').bind(id).run();
	expect(await files()).toEqual([]);
	await env.db.prepare('UPDATE email SET is_del = 0 WHERE email_id = ?').bind(id).run();
	await env.db.prepare('UPDATE account SET is_del = 1 WHERE account_id = ?').bind(owner.accountId).run();
	expect(await files()).toEqual([]);
});

it('includes only attachments belonging to the same message owner and alias in full pages', async () => {
	const owner = await mailbox('page@example.com');
	const alias = await mailbox('page-alias@example.com', owner);
	const other = await mailbox('other@example.com');
	const id = await message(owner);
	await env.db.prepare('INSERT INTO star (user_id, email_id) VALUES (?, ?)').bind(owner.userId, id).run();
	const valid = await addFile(owner, id, 'attachments/page.txt');
	await addFile(alias, id, 'attachments/alias.txt');
	await addFile(other, id, 'attachments/other.txt');
	for (const path of ['/star/list', '/email/list']) {
		const page = await (await request(owner, path + '?full=1&accountId=' + owner.accountId)).json();
		expect(page.code).toBe(200);
		expect(page.data.list[0].attList.map(row => row.attId)).toEqual([valid]);
	}
});

it('streams a private R2 object without inheriting the public image cache policy', async () => {
	const owner = await mailbox('bucket@example.com');
	const emailId = await message(owner);
	const key = 'attachments/bucket.txt';
	const attId = await addFile(owner, emailId, key);
	await env.testObjects.put(key, 'R2 local fixture', {
		httpMetadata: { contentType: 'image/png', cacheControl: 'public, max-age=600' },
	});
	const c = { env: { db: env.db, kv: env.kv, domain: env.domain, r2: env.testObjects } };
	const response = await attService.download(c, { emailId, attId }, owner.userId);
	expect(response.headers.get('content-type')).toBe('application/octet-stream');
	expect(response.headers.get('cache-control')).toBe('private, no-store');
	expect(await response.text()).toBe('R2 local fixture');
});

it('streams a private S3 attachment with mixed-case filenames via the configured endpoint', async () => {
	const owner = await mailbox('object@example.com');
	const id = await message(owner);
	const key = 'attachments/Report.txt';
	const attId = await addFile(owner, id, key);
	const settings = await env.kv.get(KvConst.SETTING, { type: 'json' });
	await env.kv.put(KvConst.SETTING, JSON.stringify({
		...settings, endpoint: 'https://storage.example.test', bucket: 'files', forcePathStyle: 0,
		s3AccessKey: 'local-fixture', s3SecretKey: 'local-fixture',
	}));
	fetchMock.get('https://storage.example.test')
		.intercept({ method: 'GET', path: /^\/files\/attachments\/Report\.txt(?:\?.*)?$/ })
		.reply(200, 'S3 local fixture', { headers: { 'content-type': 'text/plain' } });
	const response = await request(owner, '/email/attachment?emailId=' + id + '&attId=' + attId);
	expect(response.headers.get('cache-control')).toBe('private, no-store');
	expect(await response.text()).toBe('S3 local fixture');
	fetchMock.assertNoPendingInterceptors();
});

it('serves only the selected regular attachment of an owned message', async () => {
	const owner = await mailbox('reader@example.com');
	const other = await mailbox('other@example.com');
	const id = await message(owner);
	const key = 'attachments/mobile-file.txt';
	const attId = await env.db.prepare(
		'INSERT INTO attachments (user_id, account_id, email_id, key, filename) VALUES (?, ?, ?, ?, ?) RETURNING att_id'
	).bind(owner.userId, owner.accountId, id, key, '预算.txt').first('att_id');
	await env.kv.put(key, 'sample attachment', { metadata: { contentType: 'text/plain' } });
	const path = (emailId = id) => '/email/attachment?emailId=' + emailId + '&attId=' + attId;
	const file = await request(owner, path());
	expect(file.status).toBe(200);
	expect(file.headers.get('content-type')).toBe('application/octet-stream');
	expect(file.headers.get('content-disposition')).toContain(encodeURIComponent('预算.txt'));
	expect(file.headers.get('cache-control')).toBe('private, no-store');
	expect(file.headers.get('x-content-type-options')).toBe('nosniff');
	expect(await file.text()).toBe('sample attachment');
	for (const [box, url] of [[other, path()], [owner, path(id + 1)], [owner, path('invalid')]]) {
		const response = await request(box, url);
		expect(response.status).toBe(404);
		expect(response.headers.get('cache-control')).toContain('no-store');
	}
	await env.db.prepare('UPDATE attachments SET content_id = ? WHERE att_id = ?').bind('inline', attId).run();
	expect((await request(owner, path())).status).toBe(404);
	await env.db.prepare('UPDATE attachments SET content_id = NULL WHERE att_id = ?').bind(attId).run();
	await env.db.prepare('UPDATE email SET is_del = 1 WHERE email_id = ?').bind(id).run();
	expect((await request(owner, path())).status).toBe(404);
});

it('changes read state only for owned active mail and preserves the read endpoint', async () => {
	const owner = await mailbox('owner@example.com');
	const other = await mailbox('another@example.com');
	const own = await message(owner);
	const foreign = await message(other);
	const archived = await message(owner);
	await env.db.prepare('UPDATE email SET is_del = 1 WHERE email_id = ?').bind(archived).run();
	const readFlag = id => env.db.prepare('SELECT unread FROM email WHERE email_id = ?').bind(id).first('unread');
	const result = await request(owner, '/email/unread', { emailIds: [own, foreign, archived, own] });
	expect((await result.json()).code).toBe(200);
	expect(await readFlag(own)).toBe(0);
	expect(await readFlag(foreign)).toBe(1);
	expect(await readFlag(archived)).toBe(1);
	const read = await request(owner, '/email/read', { emailIds: [own] });
	expect((await read.json()).code).toBe(200);
	expect(await readFlag(own)).toBe(1);
});

it('rejects empty, invalid and oversize batches without a partial update', async () => {
	const box = await mailbox('batch@example.com');
	const id = await message(box);
	for (const ids of [[], [id, '4'], [id, 0], [id, 1.5], Array(51).fill(id)]) {
		const response = await request(box, '/email/unread', { emailIds: ids });
		expect((await response.json()).code).toBe(400);
	}
	expect(await env.db.prepare('SELECT unread FROM email WHERE email_id = ?').bind(id).first('unread')).toBe(1);
});

it('filters starred mail by account, keyword and cursor while keeping the combined list', async () => {
	const box = await mailbox('starred@example.com');
	const alias = await mailbox('alias@example.com', box);
	const first = await message(box, 'May receipt');
	const second = await message(alias, 'June receipt');
	const third = await message(box, 'July receipt', 1);
	for (const id of [first, second, third]) {
		await env.db.prepare('INSERT INTO star (user_id, email_id) VALUES (?, ?)').bind(box.userId, id).run();
	}
	const list = async (query = '') => {
		const response = await request(box, '/star/list?size=20&full=0' + query);
		const envelope = await response.json();
		expect(envelope.code).toBe(200);
		return envelope.data;
	};
	const ids = page => page.list.map(row => row.emailId);
	expect(ids(await list())).toEqual([third, second, first]);
	const own = '&accountId=' + box.accountId + '&allReceive=0';
	const filtered = await list(own);
	expect(filtered.scoped).toBe(true);
	expect(ids(filtered)).toEqual([third, first]);
	expect(ids(await list(own + '&emailId=' + third))).toEqual([first]);
	expect(ids(await list(own + '&searchType=subject&text=May'))).toEqual([first]);
	expect(ids(await list(own + '&searchType=subject&text=June'))).toEqual([]);
	expect(ids(await list('&allReceive=1&accountId=' + box.accountId + '&searchType=subject&text=June'))).toEqual([second]);
	await env.db.prepare('UPDATE account SET is_del = 1 WHERE account_id = ?').bind(alias.accountId).run();
	expect(ids(await list())).toEqual([third, first]);
});

it('keeps desktop full pages and 80-message read batches compatible', async () => {
	const box = await mailbox('desktop@example.com');
	const first = await message(box, 'Desktop item');
	await env.db.prepare('INSERT INTO star (user_id, email_id) VALUES (?, ?)').bind(box.userId, first).run();
	const page = await (await request(box, '/star/list?full=1&size=20&emailId=0')).json();
	expect(page.code).toBe(200);
	expect(page.data.list).toHaveLength(1);
	expect(page.data.list[0]).toMatchObject({ emailId: first, subject: 'Desktop item', isStar: 1, attList: [] });
	await request(box, '/email/unread', { emailIds: [first] });
	const emailIds = Array.from({ length: 80 }, (_, index) => first + index);
	const update = await request(box, '/email/read', { emailIds });
	expect((await update.json()).code).toBe(200);
	expect(await env.db.prepare('SELECT unread FROM email WHERE email_id = ?').bind(first).first('unread')).toBe(1);
});

it('keeps an invalid star filter from widening to a combined mailbox', async () => {
	const box = await mailbox('scope@example.com');
	for (const filter of ['accountId=abc', 'accountId=0', 'allReceive=0']) {
		const result = await (await request(box, '/star/list?size=20&' + filter)).json();
		expect(result.code).toBe(400);
		expect(result.data).toBeUndefined();
	}
});

it('requires a session for the additional mobile actions', async () => {
	const download = await request(null, '/email/attachment?emailId=1&attId=1');
	const unread = await request(null, '/email/unread', { emailIds: [1] });
	expect((await download.json()).code).toBe(401);
	expect((await unread.json()).code).toBe(401);
});

it('does not return a missing object or mail for a removed mailbox', async () => {
	const box = await mailbox('removed@example.com');
	const id = await message(box);
	const key = 'attachments/missing-mobile.pdf';
	const attId = await env.db.prepare(
		'INSERT INTO attachments (user_id, account_id, email_id, key) VALUES (?, ?, ?, ?) RETURNING att_id'
	).bind(box.userId, box.accountId, id, key).first('att_id');
	const path = '/email/attachment?emailId=' + id + '&attId=' + attId;
	expect((await request(box, path)).status).toBe(404);
	await env.kv.put(key, 'sample');
	await env.db.prepare('UPDATE account SET is_del = 1 WHERE account_id = ?').bind(box.accountId).run();
	expect((await request(box, path)).status).toBe(404);
	await request(box, '/email/unread', { emailIds: [id] });
	expect(await env.db.prepare('SELECT unread FROM email WHERE email_id = ?').bind(id).first('unread')).toBe(1);
});
