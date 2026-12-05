// 所有者帮找回回归测试：预览/恢复两接口 + 本账号轮换凭证
// 用桩模块调真实 handler，不碰数据库、不调外部接口。
// 覆盖：预览只返回展示字段、错密与无此号报错完全相同、恢复发新凭证并写审计、
// 未确认 400、失败 5 次后锁 15 分钟、轮换只能换自己的。
// 跑法：npm test（node --test，每个测试文件独立进程，桩不会漏到别的测试）
const { describe, it, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

// ---- 桩 dao：site_config 用内存 Map，行为与真 dao 一致（get/set） ----
const configMap = new Map();
const rotateCalls = [];
const logCalls = [];
const ACTIVITY = { id: 7, name: '测试号', avatar_url: null, created_at: '2026-12-01T00:00:00.000Z', last_used_at: '2026-12-05T10:00:00.000Z' };
stubModule(require.resolve('../src/db/dao.js'), {
  getSiteConfig: async (key) => (configMap.has(key) ? configMap.get(key) : null),
  setSiteConfig: async (key, value) => { configMap.set(key, value); },
  getProfileActivity: async (id) => (String(id) === '7' ? { ...ACTIVITY } : null),
  rotateProfileToken: async (id, tokenHash) => {
    rotateCalls.push({ id: String(id), tokenHash });
    return { id: Number(id), name: '测试号', avatar_url: null };
  },
  logOwnerRecovery: async (profileId, actorIp) => { logCalls.push({ profileId, actorIp }); },
});

const siteRouter = require('../src/routes/site.js');
const profilesRouter = require('../src/routes/profiles.js');
const { hashPw } = siteRouter._test;

const SITE_PW = 'site-password-123';
const OWNER_PW = 'owner-password-123';
let siteHash = '';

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
const previewHandler = findHandler(siteRouter, '/owner/preview');
const recoverHandler = findHandler(siteRouter, '/owner/recover');
const rotateHandler = findHandler(profilesRouter, '/:id/rotate-token');

function reqWith(body, ip) {
  return {
    body,
    headers: { cookie: `linverse_site_token=${siteHash}` },
    ip,
  };
}
const nextThrow = (err) => { throw err; };

beforeEach(() => {
  configMap.clear();
  rotateCalls.length = 0;
  logCalls.length = 0;
  siteHash = crypto.createHash('sha256').update(SITE_PW).digest('hex');
  configMap.set('site_password_hash', siteHash);
  configMap.set('danger_password_hash', hashPw(OWNER_PW));
});

describe('所有者帮找回：预览', () => {
  it('成功只返回 ID、昵称、最近使用时间，不含凭证', async () => {
    const res = mockRes();
    await previewHandler(reqWith({ targetId: '7', ownerPassword: OWNER_PW }, '10.0.0.1'), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.id, 7);
    assert.equal(res.jsonBody.name, '测试号');
    assert.equal(res.jsonBody.lastUsedAt, '2026-12-05T10:00:00.000Z');
    assert.ok(!('authToken' in res.jsonBody));
    assert.equal(rotateCalls.length, 0);
  });
  it('所有者密码错误与账号不存在返回完全相同的通用报错', async () => {
    const res1 = mockRes();
    await previewHandler(reqWith({ targetId: '7', ownerPassword: '错的密码-123456' }, '10.0.0.2'), res1, nextThrow);
    const res2 = mockRes();
    await previewHandler(reqWith({ targetId: '999', ownerPassword: OWNER_PW }, '10.0.0.3'), res2, nextThrow);
    assert.equal(res1.statusCode, 401);
    assert.equal(res2.statusCode, 401);
    assert.deepEqual(res1.jsonBody, res2.jsonBody);
    assert.equal(res1.jsonBody.message, '所有者密码不正确，或该账号不存在');
  });
  it('没带站点凭证返回 401 need_site_password', async () => {
    const res = mockRes();
    const req = { body: { targetId: '7', ownerPassword: OWNER_PW }, headers: {}, ip: '10.0.0.4' };
    await previewHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 401);
    assert.equal(res.jsonBody.error, 'need_site_password');
  });
  it('没设所有者密码返回 403 owner_password_not_set（配置状态，不透露 ID）', async () => {
    configMap.delete('danger_password_hash');
    const res = mockRes();
    await previewHandler(reqWith({ targetId: '7', ownerPassword: OWNER_PW }, '10.0.0.5'), res, nextThrow);
    assert.equal(res.statusCode, 403);
    assert.equal(res.jsonBody.error, 'owner_password_not_set');
  });
  it('同一 IP 失败 5 次后第 6 次锁 15 分钟（429）', async () => {
    const ip = '10.0.0.6';
    for (let i = 0; i < 5; i++) {
      const res = mockRes();
      await previewHandler(reqWith({ targetId: '7', ownerPassword: '错的密码-123456' }, ip), res, nextThrow);
      assert.equal(res.statusCode, 401);
    }
    const res = mockRes();
    await previewHandler(reqWith({ targetId: '7', ownerPassword: OWNER_PW }, ip), res, nextThrow);
    assert.equal(res.statusCode, 429);
  });
});

describe('所有者帮找回：恢复', () => {
  it('成功发新随机凭证、轮换入库、写审计（审计里无密码无密钥）', async () => {
    const res = mockRes();
    await recoverHandler(reqWith({ targetId: '7', ownerPassword: OWNER_PW, confirm: true }, '10.0.1.1'), res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.ok, true);
    assert.equal(res.jsonBody.id, 7);
    assert.equal(typeof res.jsonBody.authToken, 'string');
    assert.equal(res.jsonBody.authToken.length, 64);
    // 轮换入库的是新凭证的 SHA256
    assert.equal(rotateCalls.length, 1);
    assert.equal(rotateCalls[0].id, '7');
    assert.equal(rotateCalls[0].tokenHash, crypto.createHash('sha256').update(res.jsonBody.authToken).digest('hex'));
    // 审计只记账号 ID + IP
    assert.equal(logCalls.length, 1);
    assert.deepEqual(logCalls[0], { profileId: 7, actorIp: '10.0.1.1' });
    assert.ok(!JSON.stringify(logCalls[0]).includes(OWNER_PW));
  });
  it('没确认返回 400，且不轮换凭证', async () => {
    const res = mockRes();
    await recoverHandler(reqWith({ targetId: '7', ownerPassword: OWNER_PW }, '10.0.1.2'), res, nextThrow);
    assert.equal(res.statusCode, 400);
    assert.equal(rotateCalls.length, 0);
  });
  it('密码错误时不轮换、不写审计', async () => {
    const res = mockRes();
    await recoverHandler(reqWith({ targetId: '7', ownerPassword: '错的密码-123456', confirm: true }, '10.0.1.3'), res, nextThrow);
    assert.equal(res.statusCode, 401);
    assert.equal(rotateCalls.length, 0);
    assert.equal(logCalls.length, 0);
  });
});

describe('本账号更换恢复密钥', () => {
  it('本人轮换成功，返回新凭证', async () => {
    const res = mockRes();
    const req = { params: { id: '7' }, profileId: '7', headers: {}, body: {} };
    await rotateHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 200);
    assert.equal(res.jsonBody.authToken.length, 64);
    assert.equal(rotateCalls.length, 1);
  });
  it('拿 A 的凭证换 B 的密钥返回 403', async () => {
    const res = mockRes();
    const req = { params: { id: '8' }, profileId: '7', headers: {}, body: {} };
    await rotateHandler(req, res, nextThrow);
    assert.equal(res.statusCode, 403);
    assert.equal(rotateCalls.length, 0);
  });
});
