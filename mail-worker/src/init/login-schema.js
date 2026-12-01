export const loginSchema = [
	`CREATE TABLE IF NOT EXISTS account_session_generation (
		user_id INTEGER PRIMARY KEY,
		generation INTEGER NOT NULL DEFAULT 0
	)`,
	`CREATE TABLE IF NOT EXISTS password_login_rate (
		bucket TEXT PRIMARY KEY,
		window_start INTEGER NOT NULL,
		attempts INTEGER NOT NULL
	)`,
	'CREATE INDEX IF NOT EXISTS idx_password_login_rate_window ON password_login_rate (window_start)',
];
