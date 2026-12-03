import BizError from '../error/biz-error';
import userService from './user-service';
import emailUtils from '../utils/email-utils';
import { isDel, settingConst, userConst } from '../const/entity-const';
import JwtUtils from '../utils/jwt-utils';
import { v4 as uuidv4 } from 'uuid';
import KvConst from '../const/kv-const';
import constant from '../const/constant';
import userContext from '../security/user-context';
import verifyUtils from '../utils/verify-utils';
import accountService from './account-service';
import settingService from './setting-service';
import saltHashUtils from '../utils/crypto-utils';
import cryptoUtils from '../utils/crypto-utils';
import turnstileService from './turnstile-service';
import roleService from './role-service';
import regKeyService from './reg-key-service';
import dayjs from 'dayjs';
import { toUtc } from '../utils/date-uitil';
import { t } from '../i18n/i18n.js';
import verifyRecordService from './verify-record-service';
import registrationEmailService from './registration-email-service';
import { checkPasswordLogin } from './password-login-rate';

const loginService = {

	async register(c, params, oauthBinding = null) {

		const { email, password, token, code } = params;

		let { regKey, register, registerVerify, regVerifyCount, minEmailPrefix, emailPrefixFilter } = await settingService.query(c)

		if (register === settingConst.register.CLOSE) {
			throw new BizError(t('regDisabled'));
		}

		if (!verifyUtils.isEmail(email)) {
			throw new BizError(t('notEmail'));
		}

		if (emailUtils.getName(email).length < minEmailPrefix) {
			throw new BizError(t('minEmailPrefix', { msg: minEmailPrefix } ));
		}

		if (emailPrefixFilter.some(content => emailUtils.getName(email).includes(content)))  {
			throw new BizError(t('banEmailPrefix'));
		}

		if (emailUtils.getName(email).length > 64) {
			throw new BizError(t('emailLengthLimit'));
		}

		if (password.length > 30) {
			throw new BizError(t('pwdLengthLimit'));
		}

		if (password.length < 6) {
			throw new BizError(t('pwdMinLength'));
		}

		if (!c.env.domain.includes(emailUtils.getDomain(email))) {
			throw new BizError(t('notEmailDomain'));
		}

		let type = null;
		let regKeyId = 0

		if (regKey === settingConst.regKey.OPEN) {
			const result = await this.handleOpenRegKey(c, regKey, code)
			type = result?.type
			regKeyId = result?.regKeyId
		}

		if (regKey === settingConst.regKey.OPTIONAL) {
			const result = await this.handleOpenOptional(c, regKey, code)
			type = result?.type
			regKeyId = result?.regKeyId
		}

		const accountRow = await accountService.selectByEmailIncludeDel(c, email);

		if (accountRow && accountRow.isDel === isDel.DELETE) {
			throw new BizError(t('isDelUser'));
		}

		if (accountRow) {
			throw new BizError(t('isRegAccount'));
		}

		let defType = null

		if (!type) {
			const roleRow = await roleService.selectDefaultRole(c);
			defType = roleRow.roleId
		}


		const roleRow = await roleService.selectById(c, type || defType);

		if(!roleService.hasAvailDomainPerm(roleRow.availDomain, email)) {

			if (type) {
				throw new BizError(t('noDomainPermRegKey'),403)
			}

			if (defType) {
				throw new BizError(t('noDomainPermReg'),403)
			}

		}

		let regVerifyOpen = false

		if (registerVerify === settingConst.registerVerify.OPEN) {
			regVerifyOpen = true
			await turnstileService.verify(c,token)
		}

		if (registerVerify === settingConst.registerVerify.COUNT) {
			regVerifyOpen = await verifyRecordService.isOpenRegVerify(c, regVerifyCount);
			if (regVerifyOpen) {
				await turnstileService.verify(c,token)
			}
		}

		const { salt, hash } = await saltHashUtils.hashPassword(password);
		// Only a server-verified Google binding proof can supply this internal field.
		if (!(oauthBinding?.platform === 'google' && oauthBinding.verifiedGoogleEmail)) {
			await registrationEmailService.consume(c, params);
		}

		let consumedCode = null
		const usingRegKey = regKey !== settingConst.regKey.CLOSE && type

		if (!oauthBinding && usingRegKey && !await regKeyService.consumeCount(c, code)) {
			if (regKey === settingConst.regKey.OPEN) {
				throw new BizError(t('noRegKeyCount'))
			}
			type = null
			regKeyId = 0
			defType = await this.useDefaultRole(c, email)
		}

		if (!oauthBinding && usingRegKey && type) {
			consumedCode = code
		}

		let userId
		let creationCommitted = false

		try {
			if (oauthBinding) {
				// Creating the user, mailbox, and OAuth link is one D1 transaction. If
				// the Worker stops, the identity is either unbound or fully linked.
				const createAndBind = async (withKey) => c.env.db.batch([
					c.env.db.prepare(`INSERT INTO user (email, reg_key_id, password, salt, type)
						SELECT ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM oauth WHERE oauth_id = ? AND platform = ? AND user_id = 0)
						AND NOT EXISTS (SELECT 1 FROM user WHERE email = ? COLLATE NOCASE)
						AND NOT EXISTS (SELECT 1 FROM account WHERE email = ? COLLATE NOCASE)
						${withKey ? 'AND EXISTS (SELECT 1 FROM reg_key WHERE rege_key_id = ? AND count > 0 AND datetime(expire_time) > CURRENT_TIMESTAMP)' : ''}`)
						.bind(...[email, withKey ? regKeyId : 0, hash, salt, withKey ? type : defType, oauthBinding.oauthId, oauthBinding.platform, email, email, ...(withKey ? [regKeyId] : [])]),
					c.env.db.prepare(`INSERT INTO account (user_id, email, name)
						SELECT user_id, ?, ? FROM user WHERE email = ? COLLATE NOCASE AND changes() = 1`)
						.bind(email, emailUtils.getName(email), email),
					c.env.db.prepare(`UPDATE oauth SET user_id = (SELECT user_id FROM user WHERE email = ? COLLATE NOCASE)
						WHERE oauth_id = ? AND platform = ? AND user_id = 0 AND changes() = 1`)
						.bind(email, oauthBinding.oauthId, oauthBinding.platform),
					...(withKey ? [c.env.db.prepare('UPDATE reg_key SET count = count - 1 WHERE rege_key_id = ? AND count > 0 AND changes() = 1').bind(regKeyId)] : []),
				]);
				let results = await createAndBind(Boolean(usingRegKey));
				if (usingRegKey && results[0].meta.changes === 0 && regKey === settingConst.regKey.OPTIONAL) {
					const keyStillAvailable = await c.env.db.prepare('SELECT 1 AS available FROM reg_key WHERE rege_key_id = ? AND count > 0 AND datetime(expire_time) > CURRENT_TIMESTAMP').bind(regKeyId).first();
					if (!keyStillAvailable) {
						defType = await this.useDefaultRole(c, email);
						results = await createAndBind(false);
					}
				}
				if (results.some(result => result.meta.changes !== 1)) throw new BizError('邮箱已注册或第三方账号已绑定，请重新登录');
				creationCommitted = true;
				const userRow = await userService.selectByEmail(c, email);
				if (!userRow) throw new BizError('邮箱创建后无法完成登录，请联系管理员');
				userId = userRow.userId;
			} else {
				userId = await userService.insert(c, { email, regKeyId, password: hash, salt, type: type || defType });
				await accountService.insert(c, { userId: userId, email, name: emailUtils.getName(email) });
			}
		} catch (error) {
			if (consumedCode && !creationCommitted) {
				await regKeyService.restoreCount(c, consumedCode)
			}
			throw error
		}

		await userService.updateUserInfo(c, userId, true);

		if (registerVerify === settingConst.registerVerify.COUNT && !regVerifyOpen) {
			const row = await verifyRecordService.increaseRegCount(c);
			return {regVerifyOpen: row.count >= regVerifyCount}
		}

		return {regVerifyOpen}

	},

	async registerVerify() {

	},

	async handleOpenRegKey(c, regKey, code) {

		if (!code) {
			throw new BizError(t('emptyRegKey'));
		}

		const regKeyRow = await regKeyService.selectByCode(c, code);

		if (!regKeyRow) {
			throw new BizError(t('notExistRegKey'));
		}

		if (regKeyRow.count <= 0) {
			throw new BizError(t('noRegKeyCount'));
		}

		if (!toUtc(regKeyRow.expireTime).isAfter(toUtc())) {
			throw new BizError(t('regKeyExpire'));
		}

		return { type: regKeyRow.roleId, regKeyId: regKeyRow.regKeyId };
	},

	async useDefaultRole(c, email) {
		const defaultRole = await roleService.selectDefaultRole(c)
		if (!roleService.hasAvailDomainPerm(defaultRole.availDomain, email)) {
			throw new BizError(t('noDomainPermReg'), 403)
		}
		return defaultRole.roleId
	},

	async handleOpenOptional(c, regKey, code) {

		if (!code) {
			return null
		}

		const regKeyRow = await regKeyService.selectByCode(c, code);

		if (!regKeyRow) {
			return null
		}

		if (regKeyRow.count <= 0 || !toUtc(regKeyRow.expireTime).isAfter(toUtc())) {
			return null
		}

		return { type: regKeyRow.roleId, regKeyId: regKeyRow.regKeyId };
	},

	async login(c, params, noVerifyPwd = false, expectedSession = null) {


		const { email, password, turnstileToken } = params;
		if (!noVerifyPwd) {
			if (typeof email !== 'string' || !email || typeof password !== 'string' || !password) {
				throw new BizError(t('emailAndPwdEmpty'));
			}
			await checkPasswordLogin(c, email, turnstileToken);
		}

		const userRow = await userService.selectForLogin(c, email);

		if (!userRow) {
			throw new BizError(t('notExistUser'));
		}

		if(userRow.isDel === isDel.DELETE) {
			throw new BizError(t('isDelUser'));
		}

		if(userRow.status === userConst.status.BAN) {
			throw new BizError(t('isBanUser'));
		}

		if (expectedSession && (userRow.userId !== expectedSession.userId || userRow.generation !== expectedSession.generation)) {
			throw new BizError('登录已失效，请重新使用 Google 登录。', 401);
		}

		if (!noVerifyPwd && !await cryptoUtils.verifyPassword(password, userRow.salt, userRow.password)) {
			throw new BizError(t('IncorrectPwd'));
		}

		const uuid = uuidv4();
		const jwt = await JwtUtils.generateToken(c, {
			userId: userRow.userId, token: uuid, generation: userRow.generation,
		});

		let authInfo = await c.env.kv.get(KvConst.AUTH_INFO + userRow.userId, { type: 'json' });

		if (authInfo && (authInfo.user.email === userRow.email)) {

			if (authInfo.tokens.length > 10) {
				authInfo.tokens.shift();
			}

			authInfo.tokens.push(uuid);

		} else {

			authInfo = {
				tokens: [],
				user: userRow,
				refreshTime: dayjs().toISOString()
			};

			authInfo.tokens.push(uuid);

		}

		await userService.updateUserInfo(c, userRow.userId);

		await c.env.kv.put(KvConst.AUTH_INFO + userRow.userId, JSON.stringify(authInfo), { expirationTtl: constant.TOKEN_EXPIRE });
		return jwt;
	},

	async logout(c, userId) {
		const token = await userContext.getToken(c);
		const authInfo = await c.env.kv.get(KvConst.AUTH_INFO + userId, { type: 'json' });
		const index = authInfo.tokens.findIndex(item => item === token);
		authInfo.tokens.splice(index, 1);
		await c.env.kv.put(KvConst.AUTH_INFO + userId, JSON.stringify(authInfo), { expirationTtl: constant.TOKEN_EXPIRE });
	}

};

export default loginService;
