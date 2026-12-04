import app from './hono/webs';
import { email } from './email/email';
import userService from './service/user-service';
import verifyRecordService from './service/verify-record-service';
import emailService from './service/email-service';
import r2Service from './service/r2-service';
import oauthService from './service/oauth-service';
import analysisService from './service/analysis-service';
import registrationEmailService from './service/registration-email-service';
import { clearPasswordLoginRate } from './service/password-login-rate';
import { DESKTOP_GOOGLE_STATE_PREFIX } from './api/desktop-login-api';
import { androidDownloadPath, serveAndroidDownload } from './downloads/android.mjs';
export default {
	 async fetch(req, env, ctx) {

		const url = new URL(req.url)
		if (url.pathname === androidDownloadPath) {
			return serveAndroidDownload(req);
		}

		if (req.method === 'GET' && url.pathname === '/login' &&
			url.searchParams.get('state')?.startsWith(DESKTOP_GOOGLE_STATE_PREFIX)) {
			url.pathname = '/oauth/desktop/google/callback';
			return app.fetch(new Request(url.toString(), req), env, ctx);
		}

		// The public landing page is the website homepage; the mailbox remains at /login.
		if (url.pathname === '/' && (req.method === 'GET' || req.method === 'HEAD')) {
			url.pathname = '/about';
			return env.assets.fetch(new Request(url.toString(), req));
		}

		if (url.pathname.startsWith('/api/')) {
			url.pathname = url.pathname.replace('/api', '')
			req = new Request(url.toString(), req)
			return app.fetch(req, env, ctx);
		}

		if (url.pathname.startsWith('/oss/')) {
			const key = url.pathname.slice('/oss/'.length);
			const resp = await r2Service.toObjResp({ env }, key);
			return resp || new Response('Not Found', { status: 404 });
		}

		 if (['/static/','/attachments/'].some(p => url.pathname.startsWith(p))) {
			 const resp = await r2Service.toObjResp({ env }, url.pathname.substring(1));
			 return resp || new Response('Not Found', { status: 404 });
		 }

		return env.assets.fetch(req);
	},
	email: email,
	async scheduled(c, env, ctx) {
		ctx.waitUntil(clearPasswordLoginRate(env));
		if (c.cron === '*/30 * * * *') {
			await analysisService.refreshEchartsCache({ env })
			return;
		}

		await verifyRecordService.clearRecord({ env })
		await registrationEmailService.cleanup({ env })
		await userService.resetDaySendCount({ env })
		await emailService.completeReceiveAll({ env })
		await emailService.autoClean({ env })
		await analysisService.refreshEchartsCache({ env })
		await oauthService.clearNoBindOathUser({ env })
	},
};
