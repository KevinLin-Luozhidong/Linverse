// 访问密码设置已删：不再有 POST /password；管理员所有者密码/验证/清空
// 在站点门关闭（无 site_password_hash）时不依赖访问密码，门开着时仍要过门。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}
const config = new Map();
let resetCalls = 0;
stubModule(require.resolve('../src/db/dao.js'), {
  getSiteConfig: async (k) => (config.has(k) ? config.get(k) : null),
  setSiteConfig: async (k, v) => { config.set(k, String(v)); },
  resetAll: async () => { resetCalls += 1; },
});
const siteRouter = require('../src/routes/site.js');
const { hashPw, verifyPw } = siteRouter;
function mockRes() {
  return {
    statusCode: 200, jsonBody: null, cookieCalls: [],
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    cookie(name, value, opts) { this.cookieCalls.push({ name, value, opts }); },
  };
}
function findHandler(path, method) {
  const layer = siteRouter.stack.find((l) => l.route && l.route.path === path && l.route.methods[method]);
  assert.ok(layer, `找不到路由 ${method.toUpperCase()} ${path}`);
  return layer.route.stack[0].handle;
}
const dangerHandler = findHandler('/danger-password', 'post');
const ownerHandler = findHandler('/owner-verify', 'post');
const resetHandler = findHandler('/reset', 'post');
const nextThrow = (err) => { throw err; };
const OWNER_PW = 'owner-password-1';
const req = (body, headers = {}) => ({ headers, body });

describe('访问密码设置删除后管理员流程', () => {
  it('POST /password 路由不存在', () => {
    const layer = siteRouter.stack.find((l) => l.route && l.route.path === '/password');
    assert.equal(layer, undefined);
  });
  it('无访问密码时可直接首次设置所有者密码', async () => {
    config.clear(); resetCalls = 0;
    const res = mockRes();
    await dangerHandler(req({ password: OWNER_PW }), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.ok(verifyPw(OWNER_PW, config.get('danger_password_hash')));
  });
  it('无访问密码时所有者验证可通过，错密码 401', async () => {
    const bad = mockRes();
    await ownerHandler(req({ password: 'wrong-owner' }), bad, nextThrow);
    assert.equal(bad.statusCode, 401);
    const ok = mockRes();
    await ownerHandler(req({ password: OWNER_PW }), ok, nextThrow);
    assert.equal(ok.statusCode, 200);
    assert.ok(ok.jsonBody.token);
  });
  it('无访问密码时凭所有者密码可清空', async () => {
    const res = mockRes();
    await resetHandler(req({ danger: OWNER_PW, confirm: 'RESET' }), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(resetCalls, 1);
  });
  it('站点门开着时没过门仍被拦', async () => {
    config.set('site_password_hash', hashPw('site-password-1'));
    const res = mockRes();
    await ownerHandler(req({ password: OWNER_PW }), res, nextThrow);
    assert.equal(res.statusCode, 401);
    assert.equal(res.jsonBody.error, 'need_site_password');
  });
});
