// 打卡接口优化回归测试（2026-12-29）：
// 以前 POST /checkin 串行 3 趟数据库往返（插入→count→查全部日期算连续），
// 冷启动时按钮长时间停在「打卡中…」。现在一条 SQL 一趟拿回累计+连续。
// 本测试用桩 DB 数往返次数 + 验返回形状不变；SQL 语义本身
// （首次/重复/断签/跨月/昨天锚点）已用真 Postgres 内核（PGlite）实测。
const { describe, it, beforeEach } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

const queries = [];
stubModule(require.resolve('../src/db/index.js'), {
  pool: { query: async () => ({ rows: [] }), on: () => {} },
  query: async (text, params) => {
    queries.push({ text, params });
    // pg 对 COUNT(*) 返回字符串，dao 必须转成数字
    if (text.includes('INSERT INTO checkins')) {
      return { rows: [{ checkinDays: '5', streakDays: '3' }] };
    }
    return { rows: [{ streakDays: '3' }] };
  },
  initDb: async () => true,
});

const dao = require('../src/db/dao');
const statsRouter = require('../src/routes/stats');

describe('checkin 一趟 SQL', () => {
  beforeEach(() => { queries.length = 0; });

  it('checkinAndStreak 只发一条查询，返回数字型累计+连续', async () => {
    const r = await dao.checkinAndStreak(42);
    assert.equal(queries.length, 1);
    assert.match(queries[0].text, /INSERT INTO checkins/);
    assert.match(queries[0].text, /ON CONFLICT \("profileId", date\) DO NOTHING/);
    assert.equal(queries[0].params[0], 42);
    assert.match(queries[0].params[1], /^\d{4}-\d{2}-\d{2}$/);
    assert.deepEqual(r, { checkinDays: 5, streakDays: 3 });
  });

  it('streakDays 只发一条查询，不再拉全部日期', async () => {
    const r = await dao.streakDays(42);
    assert.equal(queries.length, 1);
    assert.doesNotMatch(queries[0].text, /ORDER BY date DESC/);
    assert.equal(r, 3);
  });

  it('POST /checkin 全程一趟往返，返回形状 {ok,checkinDays,streakDays} 不变', async () => {
    const layer = statsRouter.stack.find(
      (l) => l.route && l.route.path === '/checkin' && l.route.methods.post
    );
    assert.ok(layer, '找不到 POST /checkin 路由');
    const handler = layer.route.stack[0].handle;
    let body = null;
    const res = {
      status() { return this; },
      json(b) { body = b; return this; },
    };
    await handler({ body: { profileId: 42 } }, res, (e) => { throw e; });
    // ah 包装是 Promise 链，等一拍让 handler 跑完
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(queries.length, 1);
    assert.deepEqual(body, { ok: true, checkinDays: 5, streakDays: 3 });
  });
});
