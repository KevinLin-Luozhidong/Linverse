// 本账号更换恢复密钥回归测试：轮换只能换自己的
// 用桩模块调真实 handler，不碰数据库、不调外部接口。
// （原测试文件里预览/恢复 8 项随该功能删除而删；
//  轮换是账号自己换自己的密钥，与之无关，保留。)
// 跑法：npm test（node --test，每个测试文件独立进程，桩不会漏到别的测试）
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

const rotateCalls = [];
stubModule(require.resolve('../src/db/dao.js'), {
  rotateProfileToken: async (id, tokenHash) => {
    rotateCalls.push({ id: String(id), tokenHash });
    return { id: Number(id), name: '测试号', avatar_url: null };
  },
});

const profilesRouter = require('../src/routes/profiles.js');

function mockRes() {
  const res = {
    statusCode: 200,
    jsonBody: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    cookie() {},
  };
  return res;
}
function findHandler(router, path) {
  const layer = router.stack.find((l) => l.route && l.route.path === path);
  assert.ok(layer, `找不到路由 ${path}`);
  return layer.route.stack[0].handle;
}
const rotateHandler = findHandler(profilesRouter, '/:id/rotate-token');
const nextThrow = (err) => { throw err; };

describe('本账号更换恢复密钥', () => {
  it('本人轮换成功，返回新凭证', async () => {
    rotateCalls.length = 0;
    const res = mockRes();
    const req = { params: { id: '7' }, profileId: '7', headers: {}, body: {} };
    await rotateHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.authToken.length, 64);
    assert.equal(rotateCalls.length, 1);
  });
  it('拿 A 的凭证换 B 的密钥返回 403', async () => {
    rotateCalls.length = 0;
    const res = mockRes();
    const req = { params: { id: '8' }, profileId: '7', headers: {}, body: {} };
    await rotateHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 403);
    assert.equal(rotateCalls.length, 0);
  });
});
