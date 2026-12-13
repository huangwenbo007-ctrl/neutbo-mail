import orm from '../entity/orm';
import { star } from '../entity/star';
import emailService from './email-service';
import BizError from '../error/biz-error';
import { and, desc, eq, sql, inArray } from 'drizzle-orm';
import email from '../entity/email';
import account from '../entity/account';
import { emailListColumns, emailBriefColumns } from '../lib/email-list-columns';
import attService from "./att-service";
import { t } from '../i18n/i18n'
const starService = {

	async add(c, params, userId) {
		const { emailId } = params;
		const email = await emailService.selectById(c, emailId);
		if (!email) {
			throw new BizError(t('starNotExistEmail'));
		}
		if (email.userId !== userId) {
			throw new BizError(t('starNotExistEmail'));
		}
		const exist = await orm(c).select().from(star).where(
			and(
				eq(star.userId, userId),
				eq(star.emailId, emailId)))
			.get()

		if (exist) {
			return
		}

		await orm(c).insert(star).values({ userId, emailId }).run();
	},

	async cancel(c, params, userId) {
		const { emailId } = params;
		await orm(c).delete(star).where(
			and(
				eq(star.userId, userId),
				eq(star.emailId, emailId)))
			.run();
	},

	async list(c, params, userId) {
		const emailId = Number(params.emailId) || 0;
		const size = Math.min(50, Math.max(1, Math.trunc(Number(params.size)) || 20));
		const full = Number(params.full) === 1;
		const accountId = params.accountId == null ? null : Number(params.accountId);
		if ((accountId != null && (!Number.isSafeInteger(accountId) || accountId <= 0)) ||
			(accountId == null && params.allReceive === '0')) {
			throw new BizError(t('emptyAccountId'), 400);
		}
		const text = params.text?.trim();
		const filters = emailService.emailListFilters({
			userId, emailId, accountId, text, searchType: params.searchType || 'subject',
			allReceive: accountId == null || params.allReceive === '1',
		});
		const columns = full ? emailListColumns : emailBriefColumns;

		const list = await orm(c).select({
			isStar: sql`1`.as('isStar'),
			starId: star.starId,
			...columns
		}).from(star)
			.innerJoin(email, eq(email.emailId, star.emailId))
			.innerJoin(account, and(eq(email.accountId, account.accountId), eq(account.userId, userId)))
			.where(and(eq(star.userId, userId), ...filters))
			.orderBy(desc(star.emailId))
			.limit(size)
			.all();

		if (full) {
			const emailIds = list.map(item => item.emailId);
			const attsList = await attService.selectByEmailIds(c, emailIds);
			list.forEach(emailRow => {
				emailRow.attList = attsList.filter(attsRow => attsRow.emailId === emailRow.emailId);
			});
		} else {
			list.forEach(emailRow => {
				emailRow.listText = emailService.toListText(emailRow);
				delete emailRow.text;
				delete emailRow.content;
			});
		}

		return { list, scoped: Boolean(accountId || text) };
	},
	async removeByEmailIds(c, emailIds) {
		await orm(c).delete(star).where(inArray(star.emailId, emailIds)).run();
	},

	async removeByUserIds(c, userIds) {
		await orm(c).delete(star).where(inArray(star.userId, userIds)).run();
	}
};

export default starService;
