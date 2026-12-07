// 账号管理：GET /api/profiles、POST /api/profiles、PUT /api/profiles/:id
// 注意：没有 DELETE /api/profiles/:id——多账号页「删除」只是从本设备移除，
// 账号和数据还留在服务器上（随时能用账号 ID + 密码加回来），服务端不提供删号接口。
// 账号密码：每个账号可自己设密码，换设备时用账号 ID + 密码登录（恢复密钥已废除）。
// 密码只存 scrypt 哈希，登录成功发新随机凭证（旧凭证随即失效）。
const express = require('express');
const crypto = require('crypto');
const dao = require('../db/dao');
const { ah, need } = require('./helpers');
const { readSiteToken } = require('../siteAuth');
const { hashPw, verifyPw, clientIp } = require('./site');

// 密码登录限流：同一 IP + 同一账号失败 5 次，锁 15 分钟（记在 site_config，无需新表）
async function loginLocked(ip, id) {
  const lockUntil = Number(await dao.getSiteConfig(`profile_login_lock_${ip}_${id}`) || 0);
  return lockUntil > Date.now();
}
async function recordLoginFail(ip, id) {
  const fails = Number(await dao.getSiteConfig(`profile_login_fail_${ip}_${id}`) || 0) + 1;
  if (fails >= 5) {
    await dao.setSiteConfig(`profile_login_fail_${ip}_${id}`, '0');
    await dao.setSiteConfig(`profile_login_lock_${ip}_${id}`, String(Date.now() + 15 * 60 * 1000));
  } else {
    await dao.setSiteConfig(`profile_login_fail_${ip}_${id}`, String(fails));
  }
}
async function clearLoginFails(ip, id) {
  await dao.setSiteConfig(`profile_login_fail_${ip}_${id}`, '0');
  await dao.setSiteConfig(`profile_login_lock_${ip}_${id}`, '0');
}

// 账号 ID 统一归一化：去掉首尾空格和前导 0（"01" 就是 1 号）；非纯数字返回 null。
// 归一化后 "01" 和 "1" 走同一个限流桶、同一份缓存，不会各算各的。
function normalizeProfileId(raw) {
  const s = String(raw || '').trim();
  if (!/^\d+$/.test(s)) return null;
  return String(parseInt(s, 10));
}

// 定长比较防时序攻击
function safeEqualSiteToken(a, b) {
  const ba = Buffer.from(String(a || ''));
  const bb = Buffer.from(String(b || ''));
  return ba.length > 0 && ba.length === bb.length && crypto.timingSafeEqual(ba, bb);
}

const router = express.Router();

// 只返回当前已认证账号，绝不枚举其他账号。
router.get('/', ah(async (req, res) => {
  res.json(await dao.listProfiles(req.profileId));
}));

// 新建账号
router.post('/', ah(async (req, res) => {
  // 注册总闸：站长关掉后，新设备不能再自动建账号（已建好的账号不受影响）
  const allow = await dao.getSiteConfig('allow_signup');
  if (allow === '0') {
    return res.status(403).json({ error: '站长暂未开放新账号注册' });
  }
  if (need(res, req.body.name && req.body.name.trim(), 'name 不能为空')) return;
  const authToken = crypto.randomBytes(32).toString('hex');
  const authTokenHash = crypto.createHash('sha256').update(authToken).digest('hex');
  const profile = await dao.createProfile(req.body.name.trim(), authTokenHash);
  res.status(201).json({ ...profile, authToken });
}));

// 旧账号迁移：必须先设置全站访问密码并通过验证，再给未绑定凭证的旧账号绑定一次新凭证。
// 避免在公开站点上仅凭可猜测的数字 ID 抢先认领旧账号。
router.post('/:id/claim', ah(async (req, res) => {
  const siteHash = await dao.getSiteConfig('site_password_hash');
  if (!siteHash) {
    return res.status(403).json({ error: 'legacy_claim_requires_site_password', message: '迁移旧账号前，请先设置访问密码，再重新打开应用' });
  }
  if (!safeEqualSiteToken(readSiteToken(req), siteHash)) {
    return res.status(401).json({ error: 'need_site_password', message: '请先验证访问密码' });
  }
  const id = normalizeProfileId(req.params.id);
  if (!id) return res.status(400).json({ error: 'invalid_profile_id', message: '账号 ID 只能是数字' });
  // 先确认账号存在：不存在的号（比如本机记的旧测试号已被清理）直接报 404，
  // 不要走到 claimProfile 那步——那步对不存在的号也返回 null，会被误报成
  // “迁移冲突，请刷新后重试”，用户刷新多少次都过不去。
  const profile = await dao.getProfile(id);
  if (!profile) {
    return res.status(404).json({ error: 'profile_not_found', message: '该账号不存在，可能是已删除的旧账号；请用账号 ID + 密码登录已有账号，或新建一个账号' });
  }
  const existingHash = await dao.getProfileAuthHash(id);
  if (existingHash) return res.status(409).json({ error: 'profile_already_bound', message: '该账号已绑定认证凭证，不能重新认领' });
  const authToken = crypto.randomBytes(32).toString('hex');
  const authTokenHash = crypto.createHash('sha256').update(authToken).digest('hex');
  const claimed = await dao.claimProfile(id, authTokenHash);
  // 走到这里账号一定存在、凭证一定未绑定；claimProfile 返回 null 只可能是
  // 并发抢绑，报已绑定而不是“迁移冲突”。
  if (!claimed) return res.status(409).json({ error: 'profile_already_bound', message: '该账号已绑定认证凭证，不能重新认领' });
  res.json({ ...claimed, authToken });
}));

// 密码登录：换设备时用账号 ID + 密码登录，成功发新随机凭证（旧凭证随即失效）。
// 密码错、账号不存在、没设密码，三种情况返回同一条通用报错，不透露账号是否
// 存在、是否设了密码。注意：这个接口不走账号凭证中间件（调用者还没 token），
// 但必须先过进站密码门（app.js 里站点密码中间件在前，只放行账号凭证那一层）。
const LOGIN_GENERIC = '账号 ID 或密码不正确';
router.post('/login', ah(async (req, res) => {
  const id = normalizeProfileId(req.body.id);
  const password = typeof req.body.password === 'string' ? req.body.password : '';
  const ip = clientIp(req);
  // 非数字 ID：和“账号不存在”一样报通用错，不透露信息；也不计入限流（没有可锁的账号）。
  if (!id) {
    return res.status(401).json({ error: 'login_failed', message: LOGIN_GENERIC });
  }
  if (await loginLocked(ip, id)) {
    return res.status(429).json({ error: 'login_locked', message: '密码试错太多次，请 15 分钟后再试' });
  }
  const row = await dao.getProfilePassword(id);
  if (!row || !row.password_hash || !verifyPw(password.trim(), row.password_hash)) {
    await recordLoginFail(ip, id);
    return res.status(401).json({ error: 'login_failed', message: LOGIN_GENERIC });
  }
  await clearLoginFails(ip, id);
  const authToken = crypto.randomBytes(32).toString('hex');
  const authTokenHash = crypto.createHash('sha256').update(authToken).digest('hex');
  const profile = await dao.rotateProfileToken(id, authTokenHash);
  if (!profile) return res.status(401).json({ error: 'login_failed', message: LOGIN_GENERIC });
  res.json({ ...profile, authToken });
}));

// 本账号是否已设密码：只给本人看（中间件已验目标 id 就是本人）。
router.get('/:id/password-status', ah(async (req, res) => {
  if (String(req.params.id) !== String(req.profileId)) {
    return res.status(403).json({ error: '只能查看自己的账号密码状态' });
  }
  const row = await dao.getProfilePassword(req.params.id);
  if (!row) return res.status(404).json({ error: '账号不存在' });
  res.json({ passwordSet: !!row.password_hash });
}));

// 设 / 改 / 清账号密码：只能改自己的。返回只说是否已设置，不回密码和哈希。
// 新密码至少 8 位；已设过密码时，改密码或清除密码都必须先对上当前密码；
// 传空字符串 = 清除密码（没设过时直接成功）。
router.post('/:id/set-password', ah(async (req, res) => {
  if (String(req.params.id) !== String(req.profileId)) {
    return res.status(403).json({ error: '只能改自己的账号密码' });
  }
  const row = await dao.getProfilePassword(req.params.id);
  if (!row) return res.status(404).json({ error: '账号不存在' });
  const password = typeof req.body.password === 'string' ? req.body.password : null;
  if (password === null) {
    return res.status(400).json({ error: '密码不能为空' });
  }
  // 已设过密码：必须先对上当前密码（改和清都一样）
  if (row.password_hash) {
    const current = typeof req.body.currentPassword === 'string' ? req.body.currentPassword : '';
    if (!verifyPw(current.trim(), row.password_hash)) {
      return res.status(400).json({ error: '当前密码不对' });
    }
  }
  if (password === '') {
    await dao.setProfilePasswordHash(req.params.id, null);
    return res.json({ passwordSet: false });
  }
  if (password.trim().length < 8) {
    return res.status(400).json({ error: '密码至少 8 位' });
  }
  await dao.setProfilePasswordHash(req.params.id, hashPw(password.trim()));
  res.json({ passwordSet: true });
}));

// 改名
router.put('/:id', ah(async (req, res) => {
  if (need(res, req.body.name && req.body.name.trim(), 'name 不能为空')) return;
  const p = await dao.updateProfile(req.params.id, req.body.name.trim());
  if (!p) return res.status(404).json({ error: '账号不存在' });
  res.json(p);
}));

// 换头像：body { avatarUrl }
router.put('/:id/avatar', ah(async (req, res) => {
  if (need(res, req.body.avatarUrl, 'avatarUrl 不能为空')) return;
  const p = await dao.setAvatar(req.params.id, req.body.avatarUrl);
  if (!p) return res.status(404).json({ error: '账号不存在' });
  res.json(p);
}));

module.exports = router;
