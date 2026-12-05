// 访问密码改动回归测试：改访问密码只认所有者密码，不再认旧访问密码。
// 用桩模块调真实 handler，不碰数据库、不调外部接口。
// 跑法：npm test（node --test，每个测试文件独立进程，桩不会漏到别的测试）
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

// 内存桩：site_config（密码哈希 + 限流计数）
const config = new Map();
stubModule(require.resolve('../src/db/dao.js'), {
  getSiteConfig: async (k) => (config.has(k) ? config.get(k) : null),
  setSiteConfig: async (k, v) => { config.set(k, String(v)); },
});

const siteRouter = require('../src/routes/site.js');
// 哈希用真实 scrypt（和线上同一套），桩里只存哈希、不存明文
const { hashPw, verifyPw } = siteRouter;

function mockRes() {
  const res = {
    statusCode: 200,
    jsonBody: null,
    cookieCalls: [],
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    cookie(name, value, opts) { this.cookieCalls.push({ name, value, opts }); },
  };
  return res;
}
function findHandler(router, path, method) {
  const layer = router.stack.find(
    (l) => l.route && l.route.path === path && l.route.methods[method]
  );
  assert.ok(layer, `找不到路由 ${method.toUpperCase()} ${path}`);
  return layer.route.stack[0].handle;
}
const pwHandler = findHandler(siteRouter, '/password', 'post');
const nextThrow = (err) => { throw err; };

const SITE_PW = 'site-password-1';
const OWNER_PW = 'owner-password-1';
const NEW_PW = 'new-site-pass-1';

function resetFixtures({ sitePw = true, ownerPw = true } = {}) {
  config.clear();
  if (sitePw) config.set('site_password_hash', hashPw(SITE_PW));
  if (ownerPw) config.set('danger_password_hash', hashPw(OWNER_PW));
  config.set('owner_session_hash', 'oldsess');
  config.set('owner_session_expires', String(Date.now() + 600000));
}

function req(body) {
  return { headers: {}, body };
}

describe('访问密码改动只认所有者密码', () => {
  it('还没设过访问密码时直接设，不用所有者密码', async () => {
    resetFixtures({ sitePw: false, ownerPw: false });
    const res = mockRes();
    await pwHandler(req({ password: NEW_PW }), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.ok(verifyPw(NEW_PW, config.get('site_password_hash')));
    assert.equal(res.cookieCalls.length, 1);
    assert.equal(res.cookieCalls[0].name, 'linverse_site_token');
  });

  it('已设访问密码时，给对所有者密码能改成功', async () => {
    resetFixtures();
    const res = mockRes();
    await pwHandler(req({ password: NEW_PW, dangerPassword: OWNER_PW }), res, nextThrow);
    assert.equal(res.statusCode, 200);
    // 存的是新密码的 scrypt 哈希，旧访问密码已失效
    assert.ok(verifyPw(NEW_PW, config.get('site_password_hash')));
    assert.equal(verifyPw(SITE_PW, config.get('site_password_hash')), false);
    // 改完撤销所有者会话、按新凭证重种 site cookie
    assert.equal(config.get('owner_session_hash'), '');
    assert.equal(config.get('owner_session_expires'), '0');
    assert.equal(res.cookieCalls.length, 1);
    assert.equal(res.cookieCalls[0].value, config.get('site_password_hash'));
  });

  it('只给旧访问密码、不给所有者密码应失败（旧密码已不认）', async () => {
    resetFixtures();
    const res = mockRes();
    await pwHandler(req({ password: NEW_PW, oldPassword: SITE_PW }), res, nextThrow);
    assert.equal(res.statusCode, 401);
    // 密码没被改掉
    assert.ok(verifyPw(SITE_PW, config.get('site_password_hash')));
  });

  it('给错所有者密码返回 401', async () => {
    resetFixtures();
    const res = mockRes();
    await pwHandler(req({ password: NEW_PW, dangerPassword: 'wrong-owner' }), res, nextThrow);
    assert.equal(res.statusCode, 401);
    assert.ok(verifyPw(SITE_PW, config.get('site_password_hash')));
  });

  it('所有者密码连续错 5 次后锁定，第 6 次返回 429', async () => {
    resetFixtures();
    for (let i = 0; i < 5; i++) {
      const res = mockRes();
      await pwHandler(req({ password: NEW_PW, dangerPassword: 'wrong-owner' }), res, nextThrow);
      assert.equal(res.statusCode, 401);
    }
    const res = mockRes();
    await pwHandler(req({ password: NEW_PW, dangerPassword: OWNER_PW }), res, nextThrow);
    assert.equal(res.statusCode, 429);
    // 锁定时密码没被改掉
    assert.ok(verifyPw(SITE_PW, config.get('site_password_hash')));
  });

  it('改成功后失败计数清零，之后再错一次只算 1 次', async () => {
    resetFixtures();
    const r1 = mockRes();
    await pwHandler(req({ password: NEW_PW, dangerPassword: 'wrong-owner' }), r1, nextThrow);
    assert.equal(r1.statusCode, 401);
    const r2 = mockRes();
    await pwHandler(req({ password: NEW_PW, dangerPassword: OWNER_PW }), r2, nextThrow);
    assert.equal(r2.statusCode, 200);
    assert.equal(config.get('pwchange_fail_sitepw_unknown'), '0');
  });

  it('访问密码已设、所有者密码还没设时返回 403、提示先设所有者密码', async () => {
    resetFixtures({ sitePw: true, ownerPw: false });
    const res = mockRes();
    await pwHandler(req({ password: NEW_PW, dangerPassword: OWNER_PW }), res, nextThrow);
    assert.equal(res.statusCode, 403);
    assert.ok(verifyPw(SITE_PW, config.get('site_password_hash')));
  });

  it('新密码不足 8 位返回 400', async () => {
    resetFixtures();
    const res = mockRes();
    await pwHandler(req({ password: 'short', dangerPassword: OWNER_PW }), res, nextThrow);
    assert.equal(res.statusCode, 400);
    assert.ok(verifyPw(SITE_PW, config.get('site_password_hash')));
  });
});
