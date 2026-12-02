import { env, SELF } from 'cloudflare:test';
import { beforeEach, expect, it } from 'vitest';
import KvConst from '../src/const/kv-const';
import jwtUtils from '../src/utils/jwt-utils';

const base = 'https://local.test/api/my/external-mailboxes';
const mailbox = { provider: 'gmail', email: 'example@gmail.com', name: 'Personal' };

beforeEach(async () => {
	const response = await SELF.fetch('https://local.test/api/init/local-integration-tests-only');
	expect(await response.text()).toBe('success');
});

async function session(email) {
	const { userId } = await env.db.prepare(
		"INSERT INTO user (email, password, salt) VALUES (?, '', '') RETURNING user_id AS userId"
	).bind(email).first();
	const token = crypto.randomUUID();
	await env.kv.put(KvConst.AUTH_INFO + userId, JSON.stringify({
		tokens: [token], user: { userId, email }, refreshTime: new Date().toISOString(),
	}));
	return jwtUtils.generateToken({ env }, { userId, token, generation: 0 });
}

async function request(jwt, method = 'GET', body, id) {
	const headers = new Headers({ 'Content-Type': 'application/json' });
	if (jwt) headers.set('Authorization', jwt);
	return SELF.fetch(id === undefined ? base : base + '/' + id, { method, headers, body });
}

async function data(response) {
	return (await response.json()).data;
}

async function upsert(jwt, config) {
	const response = await request(jwt, 'PUT', JSON.stringify(config));
	expect(response.status).toBe(200);
	const envelope = await response.json();
	return envelope.data ?? envelope;
}

it('requires an authenticated session for list, upsert, and delete', async () => {
	expect((await (await request()).json()).code).toBe(401);
	expect((await upsert(undefined, mailbox)).code).toBe(401);
	expect((await (await request(undefined, 'DELETE', undefined, crypto.randomUUID())).json()).code).toBe(401);
});

it('accepts all four providers and their supported domains', async () => {
	const owner = await session('owner@example.com');
	expect(await data(await request(owner))).toEqual([]);
	const domains = {
		qq: ['qq.com', 'foxmail.com'],
		netease: ['163.com'],
		gmail: ['gmail.com', 'googlemail.com'],
		outlook: ['outlook.com', 'hotmail.com', 'live.com', 'msn.com'],
	};
	const configs = [];
	for (const [provider, allowedDomains] of Object.entries(domains)) {
		for (const domain of allowedDomains) {
			const config = { provider, email: 'mailbox@' + domain, name: provider };
			const saved = await upsert(owner, config);
			expect(saved).toEqual({ ...config, id: expect.stringMatching(/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/) });
			configs.push(saved);
		}
	}
	const listed = await data(await request(owner));
	expect(listed).toHaveLength(configs.length);
	expect(listed).toEqual(expect.arrayContaining(configs));
});

it('preserves the UUID on concurrent upserts and scopes list, upsert, and delete to the owner', async () => {
	const owner = await session('owner@example.com');
	const other = await session('other@example.com');
	const [original, concurrent] = await Promise.all([
		upsert(owner, mailbox),
		upsert(owner, { ...mailbox, email: '  Example@GMAIL.COM  ' }),
	]);
	expect(concurrent).toEqual(original);
	const updated = await upsert(owner, { ...mailbox, name: 'Updated' });
	expect(updated).toEqual({ ...mailbox, id: original.id, name: 'Updated' });
	expect(await data(await request(other))).toEqual([]);
	const otherConfig = await upsert(other, mailbox);
	expect(otherConfig.id).not.toBe(original.id);

	expect((await (await request(other, 'DELETE', undefined, original.id)).json()).code).toBe(200);
	expect(await data(await request(owner))).toEqual([updated]);
	expect((await (await request(owner, 'DELETE', undefined, original.id)).json()).code).toBe(200);
	expect(await data(await request(owner))).toEqual([]);
	expect(await data(await request(other))).toEqual([otherConfig]);
});

it('rejects credentials, extra fields, and invalid mailbox input without saving or echoing it', async () => {
	const owner = await session('owner@example.com');
	const saved = await upsert(owner, mailbox);
	const secret = 'test-secret-value';
	const invalidBodies = [
		...['password', 'appPassword', 'authorizationCode', 'accessToken', 'userId', 'id', 'unknown'].map(
			key => JSON.stringify({ ...mailbox, name: 'Should not be saved', [key]: secret })
		),
		JSON.stringify({ ...mailbox, provider: 'imap' }),
		JSON.stringify({ ...mailbox, provider: 'qq' }),
		JSON.stringify({ ...mailbox, email: 'example@gmail.com.example' }),
		JSON.stringify({ ...mailbox, email: 'example@@gmail.com' }),
		JSON.stringify({ ...mailbox, name: { password: secret } }),
		JSON.stringify({ provider: 'gmail', email: mailbox.email }),
		'null',
		'{',
	];
	for (const body of invalidBodies) {
		const response = await (await request(owner, 'PUT', body)).text();
		expect(JSON.parse(response).code).toBe(400);
		expect(response).not.toContain(secret);
	}
	expect(await data(await request(owner))).toEqual([saved]);
});

it('removes saved configurations when the owner is permanently deleted', async () => {
	const owner = await session('owner@example.com');
	const row = await upsert(owner, mailbox);
	await env.db.prepare('DELETE FROM user WHERE email = ?').bind('owner@example.com').run();
	expect(await env.db.prepare('SELECT id FROM external_mailbox_config WHERE id = ?').bind(row.id).first()).toBeNull();
	expect((await (await request(owner)).json()).code).toBe(401);
});
