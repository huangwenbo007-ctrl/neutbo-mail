import { defineWorkersConfig } from '@cloudflare/vitest-pool-workers/config';

export default defineWorkersConfig({
  test: {
    include: ['test/registration-workers.test.js', 'test/external-mailboxes.test.js', 'test/desktop-google-workers.test.js', 'test/mobile-mail-workers.test.js'],
    poolOptions: {
      workers: {
        main: './src/index.js',
        miniflare: {
          compatibilityDate: '2025-03-10',
          compatibilityFlags: ['nodejs_compat'],
          d1Databases: ['db'],
          kvNamespaces: ['kv'],
          r2Buckets: ['testObjects'],
          bindings: {
            domain: ['example.com'],
            admin: 'admin@example.com',
            jwt_secret: 'local-integration-tests-only',
            orm_log: false,
          },
        },
      },
    },
  },
});
