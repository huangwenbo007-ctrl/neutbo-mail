const TTL_MS = 120_000;
const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
const digest = async text => hex(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))));

export function isDesktopLoginProof(value) {
	return typeof value === 'string' && /^[0-9a-f]{64}$/.test(value);
}

export async function createDesktopLoginCode(db, session, challenge, now = Date.now()) {
	if (!isDesktopLoginProof(challenge)) throw new TypeError('Invalid desktop login challenge');
	const code = hex(crypto.getRandomValues(new Uint8Array(32)));
	await db.prepare('DELETE FROM desktop_login_code WHERE expires_at <= ?').bind(now).run();
	await db.prepare(`
		INSERT INTO desktop_login_code (code_hash, user_id, generation, challenge, expires_at)
		VALUES (?, ?, ?, ?, ?)
	`).bind(await digest(code), session.userId, session.generation, challenge, now + TTL_MS).run();
	return code;
}

export async function useDesktopLoginCode(db, code, verifier, now = Date.now()) {
	if (!isDesktopLoginProof(code) || !isDesktopLoginProof(verifier)) return null;
	const [codeHash, challenge] = await Promise.all([digest(code), digest(verifier)]);
	const row = await db.prepare(`
		DELETE FROM desktop_login_code WHERE code_hash = ? AND challenge = ? AND expires_at > ?
		RETURNING user_id AS userId, generation
	`).bind(codeHash, challenge, now).first();
	return row ? { userId: row.userId, generation: row.generation } : null;
}
