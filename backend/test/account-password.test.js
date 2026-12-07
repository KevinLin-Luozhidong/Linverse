// 账号密码回归测试：设/改/清密码、密码登录、限流。
// 用桩模块调真实 handler，不碰数据库、不调外部接口。
// 恢复密钥（rotate-token）已随功能删除，登录只走密码接口。
// 跑法：npm test（node --test，每个测试文件独立进程，桩不会漏到别的测试）
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

// 内存桩：账号表 + site_config（限流计数用）
const profiles = {};
const config = new Map();
const setPasswordCalls = [];
const rotateCalls = [];
const SITE_HASH = 'site-token-hash';
stubModule(require.resolve('../src/db/dao.js'), {
  getProfile: async (id) => {
    const p = profiles[String(id)];
    return p ? { id: Number(id), name: p.name, avatar_url: null } : null;
  },
  getProfileAuthHash: async (id) => {
    const p = profiles[String(id)];
    return p ? (p.auth_token_hash || null) : null;
  },
  // 按真实 SQL 语义：只有行存在且凭证未绑定时才成功，否则返回 null
  claimProfile: async (id, tokenHash) => {
    const p = profiles[String(id)];
    if (!p || p.auth_token_hash) return null;
    p.auth_token_hash = tokenHash;
    return { id: Number(id), name: p.name, avatar_url: null };
  },
  getProfilePassword: async (id) => profiles[String(id)] || null,
  setProfilePasswordHash: async (id, hash) => {
    setPasswordCalls.push({ id: String(id), hash });
    if (profiles[String(id)]) profiles[String(id)].password_hash = hash;
    return profiles[String(id)] ? { id: Number(id), name: profiles[String(id)].name, avatar_url: null } : null;
  },
  rotateProfileToken: async (id, tokenHash) => {
    rotateCalls.push({ id: String(id), tokenHash });
    return profiles[String(id)] ? { id: Number(id), name: profiles[String(id)].name, avatar_url: null } : null;
  },
  getSiteConfig: async (k) => (config.has(k) ? config.get(k) : null),
  setSiteConfig: async (k, v) => { config.set(k, String(v)); },
});

const profilesRouter = require('../src/routes/profiles.js');
// 哈希用真实 scrypt（和线上同一套），桩里只存哈希、不存明文
const { hashPw, verifyPw } = require('../src/routes/site.js');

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
const loginHandler = findHandler(profilesRouter, '/login');
const statusHandler = findHandler(profilesRouter, '/:id/password-status');
const setPwHandler = findHandler(profilesRouter, '/:id/set-password');
const claimHandler = findHandler(profilesRouter, '/:id/claim');
const nextThrow = (err) => { throw err; };

const CORRECT = 'correct-password';
function resetFixtures() {
  for (const k of Object.keys(profiles)) delete profiles[k];
  config.clear();
  setPasswordCalls.length = 0;
  rotateCalls.length = 0;
  profiles['7'] = { id: 7, name: '测试号', password_hash: hashPw(CORRECT), auth_token_hash: 'bound-hash' };
  profiles['8'] = { id: 8, name: '没设密码的号', password_hash: null, auth_token_hash: null };
  profiles['9'] = { id: 9, name: '没绑凭证的旧号', password_hash: null, auth_token_hash: null };
  config.set('site_password_hash', SITE_HASH);
}

describe('账号密码', () => {
  it('没设过密码时设密码成功，存的是 scrypt 哈希', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '8' }, profileId: '8', headers: {}, body: { password: 'newpass123' } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.passwordSet, true);
    assert.equal(setPasswordCalls.length, 1);
    assert.ok(setPasswordCalls[0].hash.startsWith('scrypt:'));
    assert.ok(verifyPw('newpass123', setPasswordCalls[0].hash));
    assert.equal(res.jsonBody.password, undefined);
  });

  it('新密码不足 8 位返回 400', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '8' }, profileId: '8', headers: {}, body: { password: 'short' } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 400);
    assert.equal(setPasswordCalls.length, 0);
  });

  it('已设密码时改密码不传当前密码返回 400', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '7' }, profileId: '7', headers: {}, body: { password: 'newpass123' } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 400);
    assert.equal(setPasswordCalls.length, 0);
  });

  it('已设密码时改密码传错当前密码返回 400', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '7' }, profileId: '7', headers: {}, body: { password: 'newpass123', currentPassword: 'wrong' } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 400);
    assert.equal(setPasswordCalls.length, 0);
  });

  it('已设密码时改密码传对当前密码成功', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '7' }, profileId: '7', headers: {}, body: { password: 'newpass123', currentPassword: CORRECT } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.passwordSet, true);
    assert.ok(verifyPw('newpass123', setPasswordCalls[0].hash));
  });

  it('改别人的密码返回 403', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '8' }, profileId: '7', headers: {}, body: { password: 'newpass123' } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 403);
    assert.equal(setPasswordCalls.length, 0);
  });

  it('传空清除密码：对上当前密码后成功，passwordSet 变 false', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: { id: '7' }, profileId: '7', headers: {}, body: { password: '', currentPassword: CORRECT } };
    await setPwHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.passwordSet, false);
    assert.equal(setPasswordCalls[0].hash, null);
  });

  it('密码状态：已设 true、没设 false', async () => {
    resetFixtures();
    const res1 = mockRes();
    await statusHandler({ params: { id: '7' }, profileId: '7', headers: {}, body: {} }, res1, nextThrow);
    assert.equal(res1.jsonBody.passwordSet, true);
    const res2 = mockRes();
    await statusHandler({ params: { id: '8' }, profileId: '8', headers: {}, body: {} }, res2, nextThrow);
    assert.equal(res2.jsonBody.passwordSet, false);
  });

  it('密码登录成功，发新凭证并轮换旧凭证', async () => {
    resetFixtures();
    const res = mockRes();
    const req = { params: {}, headers: {}, body: { id: '7', password: CORRECT } };
    await loginHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.id, 7);
    assert.equal(res.jsonBody.name, '测试号');
    assert.equal(res.jsonBody.authToken.length, 64);
    assert.equal(rotateCalls.length, 1);
    assert.equal(rotateCalls[0].id, '7');
  });

  it('错密码、无此号、没设密码，都报同一条通用错', async () => {
    resetFixtures();
    const cases = [
      { id: '7', password: 'wrong-password' },
      { id: '999', password: 'whatever123' },
      { id: '8', password: 'whatever123' },
    ];
    for (const body of cases) {
      const res = mockRes();
      await loginHandler({ params: {}, headers: {}, body }, res, nextThrow);
      assert.equal(res.statusCode, 401);
      assert.equal(res.jsonBody.error, 'login_failed');
      assert.equal(res.jsonBody.message, '账号 ID 或密码不正确');
    }
    assert.equal(rotateCalls.length, 0);
  });

  it('同一 IP+账号失败 5 次后锁定，第 6 次返回 429', async () => {
    resetFixtures();
    for (let i = 0; i < 5; i++) {
      const res = mockRes();
      await loginHandler({ params: {}, headers: {}, body: { id: '7', password: 'wrong-password' } }, res, nextThrow);
      assert.equal(res.statusCode, 401);
    }
    const res = mockRes();
    await loginHandler({ params: {}, headers: {}, body: { id: '7', password: CORRECT } }, res, nextThrow);
    assert.equal(res.statusCode, 429);
    assert.equal(res.jsonBody.error, 'login_locked');
  });

  it('登录成功后清掉失败计数', async () => {
    resetFixtures();
    const fail = mockRes();
    await loginHandler({ params: {}, headers: {}, body: { id: '7', password: 'wrong-password' } }, fail, nextThrow);
    assert.equal(fail.statusCode, 401);
    const ok = mockRes();
    await loginHandler({ params: {}, headers: {}, body: { id: '7', password: CORRECT } }, ok, nextThrow);
    assert.equal(ok.statusCode, 200);
    const failKey = [...config.keys()].find((k) => k.startsWith('profile_login_fail_'));
    assert.equal(config.get(failKey), '0');
  });
});

describe('账号认领', () => {
  const claimReq = (id, cookie = `linverse_site_token=${SITE_HASH}`) => ({
    params: { id }, headers: { cookie }, body: {},
  });

  it('不存在的号报 404，不再是“迁移冲突”', async () => {
    resetFixtures();
    const res = mockRes();
    await claimHandler(claimReq('3'), res, nextThrow);
    assert.equal(res.statusCode, 404);
    assert.equal(res.jsonBody.error, 'profile_not_found');
    assert.match(res.jsonBody.message, /不存在/);
  });

  it('已绑定凭证的号报 409 已绑定', async () => {
    resetFixtures();
    const res = mockRes();
    await claimHandler(claimReq('7'), res, nextThrow);
    assert.equal(res.statusCode, 409);
    assert.equal(res.jsonBody.error, 'profile_already_bound');
    assert.match(res.jsonBody.message, /已绑定认证凭证/);
  });

  it('未绑定凭证的旧号认领成功，发新凭证；再认领就报已绑定', async () => {
    resetFixtures();
    const res = mockRes();
    await claimHandler(claimReq('9'), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.id, 9);
    assert.equal(res.jsonBody.authToken.length, 64);
    const again = mockRes();
    await claimHandler(claimReq('9'), again, nextThrow);
    assert.equal(again.statusCode, 409);
    assert.equal(again.jsonBody.error, 'profile_already_bound');
  });

  it('带前导 0 的号归一化后认领成功', async () => {
    resetFixtures();
    const res = mockRes();
    await claimHandler(claimReq('09'), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.id, 9);
  });

  it('非数字号报 400', async () => {
    resetFixtures();
    const res = mockRes();
    await claimHandler(claimReq('abc'), res, nextThrow);
    assert.equal(res.statusCode, 400);
  });

  it('没过站点密码门报 401', async () => {
    resetFixtures();
    const res = mockRes();
    await claimHandler(claimReq('9', 'linverse_site_token=wrong'), res, nextThrow);
    assert.equal(res.statusCode, 401);
    assert.equal(res.jsonBody.error, 'need_site_password');
  });

  it('站点没设访问密码时报 403', async () => {
    resetFixtures();
    config.delete('site_password_hash');
    const res = mockRes();
    await claimHandler(claimReq('9'), res, nextThrow);
    assert.equal(res.statusCode, 403);
    assert.equal(res.jsonBody.error, 'legacy_claim_requires_site_password');
  });

  it('登录 ID 带前导 0 也能对上（归一化）', async () => {
    resetFixtures();
    const res = mockRes();
    await loginHandler({ params: {}, headers: {}, body: { id: '07', password: CORRECT } }, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.id, 7);
    assert.equal(rotateCalls[0].id, '7');
  });

  it('限流按归一化 ID 共享：07 错 5 次后 7 也锁', async () => {
    resetFixtures();
    for (let i = 0; i < 5; i++) {
      const res = mockRes();
      await loginHandler({ params: {}, headers: {}, body: { id: '07', password: 'wrong-password' } }, res, nextThrow);
      assert.equal(res.statusCode, 401);
    }
    const res = mockRes();
    await loginHandler({ params: {}, headers: {}, body: { id: '7', password: CORRECT } }, res, nextThrow);
    assert.equal(res.statusCode, 429);
    assert.equal(res.jsonBody.error, 'login_locked');
  });
});
