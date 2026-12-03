import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { createDesktopLoginCode, useDesktopLoginCode } from '../src/service/desktop-login-code.js';
import { desktopLoginSchema } from '../src/init/login-schema.js';

const verifier = '1'.repeat(64);
const challenge = Buffer.from(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))).toString('hex');

function fixture(t) {
	const sqlite = new DatabaseSync(':memory:');
	t.after(() => sqlite.close());
	sqlite.exec('CREATE TABLE user (user_id INTEGER PRIMARY KEY); INSERT INTO user VALUES (7)');
	for (const sql of desktopLoginSchema) sqlite.exec(sql);
	return {
		prepare(sql) {
			const stmt = sqlite.prepare(sql);
			return { bind: (...args) => ({
				run: () => stmt.run(...args),
				first: () => stmt.get(...args),
			}) };
		}
	};
}

test('a desktop login code grants the verified identity exactly once', async t => {
	const db = fixture(t);
	const code = await createDesktopLoginCode(db, { userId: 7, generation: 3 }, challenge, 1000);
	assert.equal(await useDesktopLoginCode(db, code, '2'.repeat(64), 1500), null);
	assert.deepEqual(await useDesktopLoginCode(db, code, verifier, 1500), { userId: 7, generation: 3 });
	assert.equal(await useDesktopLoginCode(db, code, verifier, 1500), null);
});

test('a desktop login code expires after two minutes', async t => {
	const db = fixture(t);
	const code = await createDesktopLoginCode(db, { userId: 7, generation: 3 }, challenge, 1000);
	assert.equal(await useDesktopLoginCode(db, code, verifier, 121_000), null);
});
