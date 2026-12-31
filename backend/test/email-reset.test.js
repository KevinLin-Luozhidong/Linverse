const test = require('node:test');
const assert = require('node:assert/strict');
const { pool } = require('../src/db');
const dao = require('../src/db/dao');
const { SupabaseAuth } = require('../src/email-auth/supabaseAuth');

function resetFixture(context, failure) {
  const tables = ['user_profiles', 'usernames', 'username_history', 'auth_challenges',
    'auth_send_log', 'auth_rate_limits', 'app_sessions', 'security_events', 'welcome_email_outbox'];
  const queries = [];
  const deleted = [];
  context.mock.method(pool, 'connect', async () => ({
    async query(sql) {
      queries.push(sql);
      if (sql.includes('pg_tables')) return { rows: tables.map(tablename => ({ tablename })) };
      if (sql.startsWith('SELECT auth_user_id')) return { rows: [{ auth_user_id: 'test-user' }] };
      return { rows: [] };
    },
    release() {},
  }));
  context.mock.method(require('../src/email-auth/config'), 'loadConfig', () => ({
    supabaseUrl: 'https://example.invalid', supabaseServiceKey: 'test',
  }));
  context.mock.method(SupabaseAuth.prototype, 'deleteUser', async id => {
    deleted.push(id);
    if (failure) throw failure;
  });
  return { tables, queries, deleted };
}

test('清空包含本地邮箱账号、凭证和邮件表，保留站点配置，仅删除本站关联用户', async context => {
  const { tables, queries, deleted } = resetFixture(context);
  await dao.resetAll();
  const truncate = queries.find(sql => sql.startsWith('TRUNCATE'));
  for (const name of tables) assert.ok(truncate.includes(name), name);
  assert.ok(!truncate.includes('site_config'));
  assert.deepEqual(deleted, ['test-user']);
  assert.equal(queries.at(-1), 'COMMIT');
});

test('远端删除失败不误报成功，回滚本地数据库', async context => {
  const { queries } = resetFixture(context, new Error('unavailable'));
  await assert.rejects(dao.resetAll(), /unavailable/);
  assert.equal(queries.at(-1), 'ROLLBACK');
});
