// 内置搜索额度扣减测试：桩掉 db/index 的 pool，用录制型假客户端验流程，
// 不碰真实数据库。SQL 本身的原子性（条件 UPSERT + 咨询锁）另由真库复核。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

// state 在多次 connect 间共享，模拟同一张表的行
function makePool(state) {
  const calls = [];
  const client = {
    calls,
    async query(sql, params) {
      calls.push(sql);
      if (sql === 'BEGIN' || sql === 'COMMIT' || sql === 'ROLLBACK') return { rows: [] };
      if (sql.includes('pg_advisory_xact_lock')) return { rows: [] };
      if (sql.startsWith('DELETE FROM web_search_events')) return { rows: [] };
      if (sql.includes('SUM(used)')) return { rows: [{ total: state.siteTotal }] };
      if (sql.includes('profile_id = $1 AND created_at')) return { rows: [{ c: state.rateAcc }] };
      if (sql.includes('ip = $1 AND created_at')) return { rows: [{ c: state.rateIp }] };
      if (sql.includes('INSERT INTO web_search_usage')) {
        if (state.accountUsed === null) { state.accountUsed = 1; return { rows: [{ used: 1 }] }; }
        if (state.accountUsed < 20) { state.accountUsed += 1; return { rows: [{ used: state.accountUsed }] }; }
        return { rows: [] }; // 条件 UPSERT 的 WHERE 没命中：日限已满
      }
      if (sql.startsWith('INSERT INTO web_search_events')) return { rows: [] };
      throw new Error('unexpected SQL: ' + sql);
    },
    release() {},
  };
  return { connect: async () => client, __client: client };
}

describe('consumeSearchQuota', () => {
  it('首用放行：上锁 → 查总量 → 记事件 → COMMIT，used=1', async () => {
    const pool = makePool({ siteTotal: 0, rateAcc: 0, rateIp: 0, accountUsed: null });
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool });
    delete require.cache[require.resolve('../src/db/dao.js')];
    const d = require('../src/db/dao.js');
    const r = await d.consumeSearchQuota(42, '1.2.3.4');
    assert.deepEqual(r, { allowed: true });
    const calls = pool.__client.calls.join('\n');
    assert.match(calls, /pg_advisory_xact_lock/);
    assert.match(calls, /COMMIT/);
    assert.doesNotMatch(calls, /ROLLBACK/);
  });

  it('同一账号连扣两次：used 1 → 2', async () => {
    const pool = makePool({ siteTotal: 0, rateAcc: 0, rateIp: 0, accountUsed: null });
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool });
    delete require.cache[require.resolve('../src/db/dao.js')];
    const d = require('../src/db/dao.js');
    assert.deepEqual(await d.consumeSearchQuota(42, '1.2.3.4'), { allowed: true });
    assert.deepEqual(await d.consumeSearchQuota(42, '1.2.3.4'), { allowed: true });
  });

  it('账号日限满（used=20）：拒绝 account 并 ROLLBACK，不记事件', async () => {
    const pool = makePool({ siteTotal: 5, rateAcc: 0, rateIp: 0, accountUsed: 20 });
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool });
    delete require.cache[require.resolve('../src/db/dao.js')];
    const d = require('../src/db/dao.js');
    assert.deepEqual(await d.consumeSearchQuota(42, '1.2.3.4'), { allowed: false, reason: 'account' });
    const calls = pool.__client.calls.join('\n');
    assert.match(calls, /ROLLBACK/);
    assert.doesNotMatch(calls, /INSERT INTO web_search_events/);
  });

  it('全站日限满（总量 200）：拒绝 site', async () => {
    const pool = makePool({ siteTotal: 200, rateAcc: 0, rateIp: 0, accountUsed: null });
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool });
    delete require.cache[require.resolve('../src/db/dao.js')];
    const d = require('../src/db/dao.js');
    assert.deepEqual(await d.consumeSearchQuota(42, '1.2.3.4'), { allowed: false, reason: 'site' });
  });

  it('账号 1 分钟 5 次：拒绝 rate_account；IP 1 分钟 10 次：拒绝 rate_ip', async () => {
    const poolA = makePool({ siteTotal: 0, rateAcc: 5, rateIp: 0, accountUsed: null });
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool: poolA });
    delete require.cache[require.resolve('../src/db/dao.js')];
    const dA = require('../src/db/dao.js');
    assert.deepEqual(await dA.consumeSearchQuota(42, '1.2.3.4'), { allowed: false, reason: 'rate_account' });

    const poolB = makePool({ siteTotal: 0, rateAcc: 0, rateIp: 10, accountUsed: null });
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool: poolB });
    delete require.cache[require.resolve('../src/db/dao.js')];
    const dB = require('../src/db/dao.js');
    assert.deepEqual(await dB.consumeSearchQuota(42, '1.2.3.4'), { allowed: false, reason: 'rate_ip' });
  });
});
