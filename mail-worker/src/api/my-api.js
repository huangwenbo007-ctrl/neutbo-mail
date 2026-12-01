import app from '../hono/hono';
import userService from '../service/user-service';
import result from '../model/result';
import userContext from '../security/user-context';
import jwtUtils from '../utils/jwt-utils';

app.get('/my/loginUserInfo', async (c) => {
	const user = await userService.loginUserInfo(c, userContext.getUserId(c));
	return c.json(result.ok(user));
});

app.put('/my/resetPassword', async (c) => {
	const userId = userContext.getUserId(c);
	const session = c.get('authSession');
	const generation = await userService.resetPassword(c, await c.req.json(), userId, session.generation);
	const token = await jwtUtils.generateToken(c, { userId, token: session.token, generation });
	return c.json(result.ok({ token }));
});

app.delete('/my/delete', async (c) => {
	await userService.delete(c, userContext.getUserId(c));
	return c.json(result.ok());
});


