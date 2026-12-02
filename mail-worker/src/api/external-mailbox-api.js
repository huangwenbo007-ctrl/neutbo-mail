import app from '../hono/hono';
import BizError from '../error/biz-error';
import result from '../model/result';
import userContext from '../security/user-context';

const domains = new Map([
	['qq', ['qq.com', 'foxmail.com']],
	['netease', ['163.com']],
	['gmail', ['gmail.com', 'googlemail.com']],
	['outlook', ['outlook.com', 'hotmail.com', 'live.com', 'msn.com']],
]);
const path = '/my/external-mailboxes';
const idPattern = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

async function readConfig(c) {
	const input = await c.req.json().catch(() => null);
	if (!input || typeof input !== 'object' || Object.keys(input).length !== 3 ||
		typeof input.provider !== 'string' || typeof input.email !== 'string' || typeof input.name !== 'string') {
		throw new BizError('请只填写邮箱服务、邮箱地址和显示名称。', 400);
	}
	const { provider } = input;
	const email = input.email.trim().toLowerCase();
	const name = input.name.trim();
	const address = /^([a-z0-9!#$%&'*+/=?^`{|}~_-]+(?:\.[a-z0-9!#$%&'*+/=?^`{|}~_-]+)*)@([a-z0-9.]+)$/.exec(email);
	if (!address || address[1].length > 64 || !domains.get(provider)?.includes(address[2]) ||
		name.length > 64 || /[\r\n\0]/.test(name)) {
		throw new BizError('请输入与所选邮箱服务相符的完整地址，显示名称最多 64 个字符。', 400);
	}
	return { provider, email, name };
}

app.use(path, async (c, next) => {
	c.header('Cache-Control', 'no-store');
	await next();
});

app.get(path, async c => {
	const { results } = await c.env.db.prepare(
		'SELECT id, provider, email, name FROM external_mailbox_config WHERE user_id = ? ORDER BY email'
	).bind(userContext.getUserId(c)).all();
	return c.json(result.ok(results));
});

app.put(path, async c => {
	const { provider, email, name } = await readConfig(c);
	const row = await c.env.db.prepare(`
		INSERT INTO external_mailbox_config (id, user_id, provider, email, name) VALUES (?, ?, ?, ?, ?)
		ON CONFLICT(user_id, email) DO UPDATE SET name = excluded.name
		RETURNING id, provider, email, name
	`).bind(crypto.randomUUID(), userContext.getUserId(c), provider, email, name).first();
	return c.json(result.ok(row));
});

app.delete(path + '/:id', async c => {
	const id = c.req.param('id');
	if (!idPattern.test(id)) throw new BizError('邮箱配置编号无效。', 400);
	await c.env.db.prepare('DELETE FROM external_mailbox_config WHERE user_id = ? AND id = ?')
		.bind(userContext.getUserId(c), id).run();
	c.header('Cache-Control', 'no-store');
	return c.json(result.ok());
});
