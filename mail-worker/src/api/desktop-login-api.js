import { deleteCookie, getCookie, setCookie } from 'hono/cookie';
import { sign, verify } from 'hono/jwt';
import app from '../hono/hono';
import result from '../model/result';
import BizError from '../error/biz-error';
import settingService from '../service/setting-service';
import { googleCredentials } from '../service/google-credentials';
import { isDesktopLoginProof, useDesktopLoginCode } from '../service/desktop-login-code';
import oauthService from '../service/oauth-service';
import userService from '../service/user-service';
import loginService from '../service/login-service';

export const DESKTOP_GOOGLE_STATE_PREFIX = 'ndm-desktop.';
const cookieName = '__Host-neutbo-desktop-google';
const cookieOptions = { path: '/', httpOnly: true, secure: true, sameSite: 'Lax' };
const stateLifetime = 300;
const encoder = new TextEncoder();
const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
const validPort = value => Number.isInteger(value) && value >= 1024 && value <= 65535;
const stateKey = (secret, nonce) => secret + ':desktop-google-state:v1:' + nonce;

async function desktopGoogleCredentials(c) {
	if (!c.env.jwt_secret || !c.req.url.startsWith('https://')) return null;
	const setting = await settingService.query(c);
	if (setting.googleSwitch !== 0) return null;
	try {
		await c.env.db.prepare('SELECT 1 FROM desktop_login_code WHERE 0').first();
	} catch {
		return null;
	}
	return googleCredentials(c.env, setting);
}

async function googleVerifier(secret, state) {
	const key = await crypto.subtle.importKey('raw', encoder.encode(secret + ':desktop-google-pkce:v1'),
		{ name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
	return hex(new Uint8Array(await crypto.subtle.sign('HMAC', key, encoder.encode(state))));
}

app.use('/oauth/desktop/*', async (c, next) => {
	c.header('Cache-Control', 'no-store');
	c.header('Referrer-Policy', 'no-referrer');
	await next();
});

app.get('/oauth/desktop/status', async c => {
	return c.json(result.ok({ enabled: Boolean(await desktopGoogleCredentials(c)) }));
});

app.get('/oauth/desktop/google/start', async c => {
	const { port: portText, state: appState, challenge } = c.req.query();
	const port = Number(portText);
	if (!/^\d{4,5}$/.test(portText) || !validPort(port) || !isDesktopLoginProof(appState) || !isDesktopLoginProof(challenge)) {
		return c.text('登录请求无效，请返回 Neutbo Mail 再试一次。', 400);
	}
	const credentials = await desktopGoogleCredentials(c);
	if (!credentials) return c.text('当前服务器尚未启用 Windows Google 登录。', 503);
	const origin = new URL(c.req.url).origin;
	const nonce = hex(crypto.getRandomValues(new Uint8Array(32)));
	const exp = Math.floor(Date.now() / 1000) + stateLifetime;
	const state = DESKTOP_GOOGLE_STATE_PREFIX + await sign(
		{ purpose: 'desktop-google', origin, port, appState, challenge, exp }, stateKey(c.env.jwt_secret, nonce), 'HS256');
	const verifier = await googleVerifier(c.env.jwt_secret, state);
	const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(verifier)));
	const googleChallenge = btoa(String.fromCharCode(...digest)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
	const authorize = new URL('https://accounts.google.com/o/oauth2/v2/auth');
	authorize.search = new URLSearchParams({
		client_id: credentials.id, redirect_uri: origin + '/login', response_type: 'code',
		scope: 'openid profile email', prompt: 'select_account', state,
		code_challenge_method: 'S256', code_challenge: googleChallenge,
	}).toString();
	setCookie(c, cookieName, nonce, { ...cookieOptions, maxAge: stateLifetime });
	return c.redirect(authorize.toString());
});

app.get('/oauth/desktop/google/callback', async c => {
	const origin = new URL(c.req.url).origin;
	const { state, code, error } = c.req.query();
	const nonce = getCookie(c, cookieName);
	let proof;
	try {
		if (!origin.startsWith('https://') || !c.env.jwt_secret || !isDesktopLoginProof(nonce) ||
			!state?.startsWith(DESKTOP_GOOGLE_STATE_PREFIX) || state.length > 2048) throw new Error();
		proof = await verify(state.slice(DESKTOP_GOOGLE_STATE_PREFIX.length), stateKey(c.env.jwt_secret, nonce), 'HS256');
		if (proof.purpose !== 'desktop-google' || proof.origin !== origin || !Number.isSafeInteger(proof.exp) ||
			!validPort(proof.port) || !isDesktopLoginProof(proof.appState) || !isDesktopLoginProof(proof.challenge)) {
			throw new Error();
		}
	} catch {
		return c.text('登录请求已失效，请返回 Neutbo Mail 重新登录。', 400);
	}
	deleteCookie(c, cookieName, cookieOptions);

	const local = new URL('http://127.0.0.1:' + proof.port + '/');
	local.searchParams.set('state', proof.appState);
	if (error === 'access_denied') {
		local.searchParams.set('error', 'access_denied');
	} else {
		try {
			if (!code || code.length > 2048 || error) throw new Error();
			const codeVerifier = await googleVerifier(c.env.jwt_secret, state);
			const { desktopCode } = await oauthService.googleLogin(c, {
				code, redirectUri: origin + '/login', codeVerifier,
			}, proof.challenge);
			if (desktopCode) local.searchParams.set('code', desktopCode);
			else local.searchParams.set('error', 'bind_required');
		} catch {
			local.searchParams.set('error', 'login_failed');
		}
	}
	return c.redirect(local.toString());
});

app.post('/oauth/desktop/exchange', async c => {
	if (!await desktopGoogleCredentials(c)) throw new BizError('Windows Google 登录暂不可用。', 503);
	const { code, verifier } = await c.req.json() ?? {};
	const session = await useDesktopLoginCode(c.env.db, code, verifier);
	const user = session && await userService.selectByIdIncludeDel(c, session.userId);
	if (!user) throw new BizError('登录已失效，请重新使用 Google 登录。', 401);
	const token = await loginService.login(c, { email: user.email }, true, session);
	return c.json(result.ok({ token }));
});
