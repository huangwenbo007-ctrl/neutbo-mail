import BizError from '../error/biz-error';
import { t } from '../i18n/i18n';
import settingService from './setting-service';
import turnstileService from './turnstile-service';

const WINDOW_SECONDS = 60;
const IP_LIMIT = 60;
const CHALLENGE_AFTER = 5;
const ACCOUNT_IP_LIMIT = 15;
const TURNSTILE_ACTION = 'password_login';
const encoder = new TextEncoder();

function countAttempt(c, bucket, limit) {
	return c.env.db.prepare(`
		INSERT INTO password_login_rate (bucket, window_start, attempts)
		VALUES (?, unixepoch(), 1)
		ON CONFLICT(bucket) DO UPDATE SET
			attempts = CASE WHEN window_start <= unixepoch() - ? THEN 1 ELSE attempts + 1 END,
			window_start = CASE WHEN window_start <= unixepoch() - ? THEN unixepoch() ELSE window_start END
		WHERE window_start <= unixepoch() - ? OR attempts < ?
		RETURNING attempts
	`).bind(bucket, WINDOW_SECONDS, WINDOW_SECONDS, WINDOW_SECONDS, limit).first();
}

export async function checkPasswordLogin(c, email, turnstileToken) {
	const ip = c.req.header('CF-Connecting-IP') || 'unknown';
	const key = await crypto.subtle.importKey('raw', encoder.encode(c.env.jwt_secret),
		{ name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
	const scopedHash = async (...parts) => {
		const digest = await crypto.subtle.sign('HMAC', key,
			encoder.encode(JSON.stringify(['password-login', ...parts])));
		return btoa(String.fromCharCode(...new Uint8Array(digest)));
	};

	if (!await countAttempt(c, await scopedHash(ip), IP_LIMIT)) {
		throw new BizError(t('passwordLoginLimited'), 429);
	}
	const attempt = await countAttempt(c, await scopedHash(ip, email.toLowerCase()), ACCOUNT_IP_LIMIT);
	if (!attempt) throw new BizError(t('passwordLoginLimited'), 429);
	if (attempt.attempts <= CHALLENGE_AFTER) return;

	const { siteKey, secretKey } = await settingService.query(c);
	if (!siteKey || !secretKey) throw new BizError(t('passwordLoginLimited'), 429);
	try {
		await turnstileService.verify(c, turnstileToken, TURNSTILE_ACTION);
	} catch (error) {
		if (!(error instanceof BizError)) throw error;
		throw new BizError(t('passwordLoginVerify'), 428);
	}
}

export function clearPasswordLoginRate(env) {
	return env.db.prepare('DELETE FROM password_login_rate WHERE window_start < unixepoch() - ?')
		.bind(WINDOW_SECONDS).run();
}
