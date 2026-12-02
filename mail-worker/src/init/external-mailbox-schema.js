export const externalMailboxSchema = `CREATE TABLE IF NOT EXISTS external_mailbox_config (
	id TEXT NOT NULL PRIMARY KEY,
	user_id INTEGER NOT NULL REFERENCES user(user_id) ON DELETE CASCADE,
	provider TEXT NOT NULL CHECK (provider IN ('qq', 'netease', 'gmail', 'outlook')),
	email TEXT NOT NULL,
	name TEXT NOT NULL DEFAULT '',
	UNIQUE (user_id, email)
)`;
