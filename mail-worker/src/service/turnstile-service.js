import BizError from '../error/biz-error';
import settingService from './setting-service';
import { t } from '../i18n/i18n'

const turnstileService = {

	async verify(c, token, expectedAction) {

		if (typeof token !== 'string' || !token || token.length > 2048) {
			throw new BizError(t('emptyBotToken'),400);
		}

		const settingRow = await settingService.query(c)

		const res = await fetch('https://challenges.cloudflare.com/turnstile/v0/siteverify', {
			method: 'POST',
			headers: {
				'Content-Type': 'application/x-www-form-urlencoded'
			},
			body: new URLSearchParams({
				secret: settingRow.secretKey,
				response: token,
				remoteip: c.req.header('cf-connecting-ip')
			})
		});

		const result = await res.json();

		if (!result.success || (expectedAction &&
			(result.action !== expectedAction || result.hostname !== new URL(c.req.url).hostname))) {
			throw new BizError(t('botVerifyFail'),400)
		}
	}
};

export default turnstileService;
