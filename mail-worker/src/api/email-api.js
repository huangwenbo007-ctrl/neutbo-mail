import app from '../hono/hono';
import emailService from '../service/email-service';
import result from '../model/result';
import userContext from '../security/user-context';
import attService from '../service/att-service';

app.get('/email/list', async (c) => {
	const data = await emailService.list(c, c.req.query(), userContext.getUserId(c));
	return c.json(result.ok(data));
});

app.get('/email/latest', async (c) => {
	const list = await emailService.latest(c, c.req.query(), userContext.getUserId(c));
	return c.json(result.ok(list));
});

app.delete('/email/delete', async (c) => {
	await emailService.delete(c, c.req.query(), userContext.getUserId(c));
	return c.json(result.ok());
});

app.get('/email/attList', async (c) => {
	const attList = await attService.list(c, c.req.query(), userContext.getUserId(c));
	return c.json(result.ok(attList));
});

app.get('/email/attachment', c => attService.download(c, c.req.query(), userContext.getUserId(c)));

app.post('/email/send', async (c) => {
	const email = await emailService.send(c, await c.req.json(), userContext.getUserId(c));
	return c.json(result.ok(email));
});

app.put('/email/read', async (c) => {
	const { emailIds } = await c.req.json();
	await emailService.setReadState(c, emailIds, userContext.getUserId(c), true);
	return c.json(result.ok());
});

app.put('/email/unread', async c => {
	const { emailIds } = await c.req.json().catch(() => null) ?? {};
	if (!Array.isArray(emailIds) || emailIds.length === 0 || emailIds.length > 50 ||
		!emailIds.every(id => Number.isSafeInteger(id) && id > 0)) {
		return c.json(result.fail('请提供有效的邮件编号。', 400));
	}
	await emailService.setReadState(c, [...new Set(emailIds)], userContext.getUserId(c), false);
	return c.json(result.ok());
});

