// ============================================================================
// 数据访问层（DAO）
// 这里是整个后端唯一直接碰数据库的地方：所有 SQL 都集中在这里。
//
// ★ Postgres 版说明（原来是 SQLite）：
//   - 占位符从 ? 换成 $1、$2……（pg 的规矩，顺序必须和 params 数组对上）
//   - 新增用 RETURNING * 直接拿回插入的行（原来靠 lastInsertRowid）
//   - INSERT OR IGNORE 换成 ON CONFLICT DO NOTHING
//   - 驼峰字段名（"profileId" 等）必须加双引号，否则 Postgres 会转成小写，
//     前端收到的字段名就变了；JS 代码里的变量名不受影响，不用动
//   - 每个函数都是 async 的，返回 Promise，上层路由记得加 await
//   - 函数名、参数、返回值格式和原来完全一致，routes 不用改逻辑，只加 await
// ============================================================================
const { query, pool } = require('./index');
const { getBuiltinLine, getGptLine } = require('../builtin');
// 问题核心词规范化与 kb.js 的 FAQ 主题门共用同一份（见 questionCore.js 头注释）
const { normalizeQuestionCore } = require('../questionCore');

// ---------- 鉴权短缓存（2026-10-22 优化） ----------
// 人话：几乎每个接口进来都要查一次库验密码/账号凭证，其实这些值很少变。
// 给最稳定的几个值加 30 秒进程内缓存，少跑很多趟数据库。
// 注意：serverless 多实例之间缓存不互通，30 秒 TTL 就是为此留的余地，
// 过期后仍以数据库为准；改密码等写操作会同步刷新缓存，立即生效。
const AUTH_CACHE_TTL_MS = 30 * 1000;
// 只缓存这几个稳定的鉴权键；限流计数（site_verify_fail_* 等）变得勤，绝不缓存
const CACHED_CONFIG_KEYS = new Set([
  'site_password_hash',
  'danger_password_hash',
  'owner_session_hash',
  'owner_session_expires',
]);
const configCache = new Map(); // key -> { value, at }

function cacheGet(map, key) {
  const hit = map.get(key);
  if (!hit) return { found: false };
  if (Date.now() - hit.at > AUTH_CACHE_TTL_MS) {
    map.delete(key);
    return { found: false };
  }
  return { found: true, value: hit.value };
}

function cacheSet(map, key, value) {
  map.set(key, { value, at: Date.now() });
}

// ---------- 通用小工具 ----------

// 把前端传来的 0/1、true/false 统一转成数据库存的整数 0/1
function bool(v) {
  return v ? 1 : 0;
}

// 今天的日期字符串 YYYY-MM-DD（按服务器本地时区）
function today() {
  const d = new Date();
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  return `${d.getFullYear()}-${m}-${day}`;
}

// ---------- 全站配置（site_config：访问密码等） ----------

// 清空所有用户数据并重置 ID 自增：TRUNCATE 全部业务表。
// site_config 不动（访问密码保留）；RESTART IDENTITY 让 id 从 1 重新开始
async function resetAll() {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const emailTables = ['user_profiles', 'usernames', 'username_history', 'auth_challenges',
      'auth_send_log', 'auth_rate_limits', 'app_sessions', 'security_events', 'welcome_email_outbox'];
    const { rows } = await client.query('SELECT tablename FROM pg_tables WHERE schemaname=current_schema() AND tablename=ANY($1::text[])', [emailTables]);
    const installed = emailTables.filter(name => rows.some(row => row.tablename === name));
    const tables = ['profiles', 'conversations', 'messages', 'mistakes', 'notes',
      'vocabulary', 'word_history', 'checkins', 'settings', ...installed];
    let userIds = [];
    if (installed.includes('user_profiles')) {
      await client.query('LOCK TABLE user_profiles IN EXCLUSIVE MODE');
      const users = await client.query('SELECT auth_user_id FROM user_profiles');
      userIds = users.rows.map(user => user.auth_user_id);
    }
    await client.query(`TRUNCATE TABLE ${tables.join(', ')} RESTART IDENTITY`);
    if (userIds.length) {
      const { loadConfig } = require('../email-auth/config');
      const { SupabaseAuth } = require('../email-auth/supabaseAuth');
      const cfg = loadConfig();
      if (!cfg.supabaseUrl || !cfg.supabaseServiceKey) throw new Error('账号服务尚未接入。');
      const auth = new SupabaseAuth({ url: cfg.supabaseUrl, serviceKey: cfg.supabaseServiceKey });
      for (const userId of userIds) {
        try { await auth.deleteUser(userId); }
        catch (error) { if (error.status !== 404) throw error; }
      }
    }
    await client.query('COMMIT');
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    client.release();
  }
  settingsCache.clear(); // 设置缓存一起清掉
}

// 读配置：没有返回 null。白名单内的鉴权键先看缓存（含缓存住的 null，避免反复查空）
async function getSiteConfig(key) {
  // 预览隔离：SITE_PASSWORD_HASH_OVERRIDE 只在预览分支 env 设置时，门密码以它为准，
  // 不读共享库的正式门密码（改预览门不影响正式站）。正式环境不设此 env，行为不变。
  if (key === 'site_password_hash' && process.env.SITE_GATE_DISABLED === '1') return null; // 预览删门，正式不设
  if (key === 'site_password_hash' && process.env.SITE_PASSWORD_HASH_OVERRIDE) {
    return process.env.SITE_PASSWORD_HASH_OVERRIDE;
  }
  if (CACHED_CONFIG_KEYS.has(key)) {
    const hit = cacheGet(configCache, key);
    if (hit.found) return hit.value;
  }
  const r = await query('SELECT value FROM site_config WHERE key = $1', [key]);
  const value = r.rows[0] ? r.rows[0].value : null;
  if (CACHED_CONFIG_KEYS.has(key)) cacheSet(configCache, key, value);
  return value;
}

// 写配置：有则更新，无则插入。写成功后同步刷新缓存，改密码立即生效不用等 TTL
async function setSiteConfig(key, value) {
  // 预览隔离时禁止把门密码写回共享库，避免误改正式站门密码。
  if (key === 'site_password_hash' && (process.env.SITE_PASSWORD_HASH_OVERRIDE || process.env.SITE_GATE_DISABLED === '1')) return;
  await query(
    `INSERT INTO site_config (key, value) VALUES ($1, $2)
     ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value`,
    [key, value]
  );
  if (CACHED_CONFIG_KEYS.has(key)) cacheSet(configCache, key, value);
}


// ---------- 账号（profiles） ----------

async function listProfiles(profileId) {
  const r = await query(
    'SELECT id, name, avatar_url FROM profiles WHERE id = $1',
    [profileId]
  );
  return r.rows;
}

// 按 ID 取账号（只返回公开字段）；没有返回 null。
async function getProfile(id) {
  const r = await query(
    'SELECT id, name, avatar_url FROM profiles WHERE id = $1',
    [id]
  );
  return r.rows[0] || null;
}

async function getProfileAuthHash(id) {
  const r = await query('SELECT auth_token_hash FROM profiles WHERE id = $1', [id]);
  return r.rows[0]?.auth_token_hash || null;
}

async function authenticateEmailProfile(id, hash) {
  const result = await query(`UPDATE app_sessions AS session SET last_seen_at=now()
    FROM profiles AS profile WHERE profile.id=$1 AND profile.email_user_id=session.auth_user_id
    AND session.token_hash=$2 AND session.expires_at>now()
    AND session.last_seen_at>now()-interval '7 days' RETURNING profile.id`, [id, hash]);
  return result.rows.length === 1;
}

async function createProfile(name, tokenHash) {
  const r = await query(
    'INSERT INTO profiles (name, auth_token_hash) VALUES ($1, $2) RETURNING id, name, avatar_url',
    [name, tokenHash]
  );
  return r.rows[0];
}

// 仅用于旧账号迁移：只能给尚未绑定凭证的账号设置一次，避免覆盖现有所有者。
async function claimProfile(id, tokenHash) {
  const r = await query(
    'UPDATE profiles SET auth_token_hash = $1 WHERE id = $2 AND auth_token_hash IS NULL RETURNING id, name, avatar_url',
    [tokenHash, id]
  );
  return r.rows[0] || null;
}

// 轮换账号凭证（旧设备随即退出；密码登录成功时调用）。
// 只改凭证哈希，不动账号其他数据；缓存同步刷新，否则 30 秒内旧凭证仍能通过。
async function rotateProfileToken(id, tokenHash) {
  const r = await query(
    'UPDATE profiles SET auth_token_hash = $1 WHERE id = $2 AND email_user_id IS NULL RETURNING id, name, avatar_url',
    [tokenHash, id]
  );
  return r.rows[0] || null;
}

// 账号密码：只存 scrypt 哈希。getProfilePassword 返回 { id, name, password_hash }，
// 没这账号返回 null；password_hash 为空表示没设密码。
async function getProfilePassword(id) {
  const r = await query('SELECT id, name, password_hash FROM profiles WHERE id = $1', [id]);
  return r.rows[0] || null;
}
async function setProfilePasswordHash(id, hash) {
  const r = await query(
    'UPDATE profiles SET password_hash = $1 WHERE id = $2 RETURNING id, name, avatar_url',
    [hash, id]
  );
  return r.rows[0] || null;
}

// ---------- 内置联网搜索额度 ----------
// 每账号每天 20 次、全站每天 200 次、每账号每分钟 5 次、每 IP 每分钟 10 次。
// 扣减必须原子：整个检查 + 扣减包在一个事务里，再加一把咨询锁串行化，
// 并发下也不会超。额度按尝试次数扣（调了搜索接口就算一次），失败不退。
// 返回 { allowed: true } 或 { allowed: false, reason }，
// reason: 'account'（账号日限）| 'site'（全站日限）| 'rate_account' | 'rate_ip'。
const SEARCH_QUOTA_PER_ACCOUNT_PER_DAY = 20;
const SEARCH_QUOTA_SITE_PER_DAY = 200;
const SEARCH_RATE_PER_ACCOUNT_PER_MIN = 5;
const SEARCH_RATE_PER_IP_PER_MIN = 10;
// GPT 内置额度（2026-12-18 GPT 替换智谱为默认主答后新增）：每账号每天
// 100 次、全站每天 1000 次、每账号每分钟 5 次、每 IP 每分钟 10 次。
// 估算：Jarvis 单题约 5k tokens、约 $0.003（2026-12-18 实测单题 1461
// tokens 带教材材料），全站打满 1000 题/天约 $3，远低于 Jarvis 每日
// 签到额度（连签封顶 $700/天）；限额主要防单账号刷爆与 Key 被盗刷，
// 超限自动兜底智谱，不影响答题。专用 Key 本身另有 $200 总额上限。
const GPT_QUOTA_PER_ACCOUNT_PER_DAY = 100;
const GPT_QUOTA_SITE_PER_DAY = 1000;
const GPT_RATE_PER_ACCOUNT_PER_MIN = 5;
const GPT_RATE_PER_IP_PER_MIN = 10;
// 通用额度扣减：搜索与 GPT 共用同一套原子逻辑，只是表名/限额/咨询锁不同。
// 表名来自下面两个写死的配置对象，不接受外部输入，无注入面。
async function consumeQuota(cfg, profileId, ip) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(`SELECT pg_advisory_xact_lock(${cfg.lockId})`);
    await client.query(`DELETE FROM ${cfg.eventsTable} WHERE created_at < now() - interval '10 minutes'`);
    const site = await client.query(`SELECT COALESCE(SUM(used), 0)::int AS total FROM ${cfg.usageTable} WHERE day = CURRENT_DATE`);
    if (site.rows[0].total >= cfg.sitePerDay) {
      await client.query('ROLLBACK');
      return { allowed: false, reason: 'site' };
    }
    const rateAcc = await client.query(
      `SELECT COUNT(*)::int AS c FROM ${cfg.eventsTable} WHERE profile_id = $1 AND created_at > now() - interval '1 minute'`,
      [profileId]
    );
    if (rateAcc.rows[0].c >= cfg.ratePerAccountPerMin) {
      await client.query('ROLLBACK');
      return { allowed: false, reason: 'rate_account' };
    }
    const rateIp = await client.query(
      `SELECT COUNT(*)::int AS c FROM ${cfg.eventsTable} WHERE ip = $1 AND created_at > now() - interval '1 minute'`,
      [ip || '']
    );
    if (rateIp.rows[0].c >= cfg.ratePerIpPerMin) {
      await client.query('ROLLBACK');
      return { allowed: false, reason: 'rate_ip' };
    }
    const up = await client.query(
      `INSERT INTO ${cfg.usageTable} (profile_id, day, used) VALUES ($1, CURRENT_DATE, 1)
       ON CONFLICT (profile_id, day) DO UPDATE SET used = ${cfg.usageTable}.used + 1
       WHERE ${cfg.usageTable}.used < $2
       RETURNING used`,
      [profileId, cfg.perAccountPerDay]
    );
    if (up.rows.length === 0) {
      await client.query('ROLLBACK');
      return { allowed: false, reason: 'account' };
    }
    await client.query(
      `INSERT INTO ${cfg.eventsTable} (profile_id, ip) VALUES ($1, $2)`,
      [profileId, ip || '']
    );
    await client.query('COMMIT');
    return { allowed: true };
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch {}
    throw err;
  } finally {
    client.release();
  }
}
const SEARCH_QUOTA_CFG = {
  usageTable: 'web_search_usage', eventsTable: 'web_search_events', lockId: 727001,
  perAccountPerDay: SEARCH_QUOTA_PER_ACCOUNT_PER_DAY, sitePerDay: SEARCH_QUOTA_SITE_PER_DAY,
  ratePerAccountPerMin: SEARCH_RATE_PER_ACCOUNT_PER_MIN, ratePerIpPerMin: SEARCH_RATE_PER_IP_PER_MIN,
};
const GPT_QUOTA_CFG = {
  usageTable: 'gpt_usage', eventsTable: 'gpt_events', lockId: 727002,
  perAccountPerDay: GPT_QUOTA_PER_ACCOUNT_PER_DAY, sitePerDay: GPT_QUOTA_SITE_PER_DAY,
  ratePerAccountPerMin: GPT_RATE_PER_ACCOUNT_PER_MIN, ratePerIpPerMin: GPT_RATE_PER_IP_PER_MIN,
};
async function consumeSearchQuota(profileId, ip) {
  return consumeQuota(SEARCH_QUOTA_CFG, profileId, ip);
}
async function consumeGptQuota(profileId, ip) {
  return consumeQuota(GPT_QUOTA_CFG, profileId, ip);
}

// 原书 PDF 下载限额（2026-12-27 用户拍板「下载先搞限额」）：
// Supabase 免费 egress 5GB/月，33 本全套 479MB，下全套约 10 次爆量。
// 只对整本下载计数（在线查阅 Range 分段不计，见 kbPdfProxy）：
// 每账号每天 300MB（约 20 本平均大小，正常学习用不完），
// 全站每月 4GB 熔断（留 1GB 缓冲给在线查阅与其它流量）。
// 按目录已知文件字节数在下载前预扣，咨询锁保证并发不超扣。
const PDF_DOWNLOAD_ACCOUNT_BYTES_PER_DAY = 300 * 1024 * 1024;
const PDF_DOWNLOAD_SITE_BYTES_PER_MONTH = 4 * 1024 * 1024 * 1024;
async function consumePdfDownloadQuota(profileId, bytes) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query('SELECT pg_advisory_xact_lock(727003)');
    const site = await client.query(
      `SELECT COALESCE(SUM(bytes), 0)::bigint AS total FROM pdf_download_usage
       WHERE day >= date_trunc('month', CURRENT_DATE)::date`
    );
    if (Number(site.rows[0].total) + bytes > PDF_DOWNLOAD_SITE_BYTES_PER_MONTH) {
      await client.query('ROLLBACK');
      return { allowed: false, reason: 'site' };
    }
    const acc = await client.query(
      'SELECT bytes FROM pdf_download_usage WHERE profile_id = $1 AND day = CURRENT_DATE',
      [profileId]
    );
    const usedToday = acc.rows.length ? Number(acc.rows[0].bytes) : 0;
    if (usedToday + bytes > PDF_DOWNLOAD_ACCOUNT_BYTES_PER_DAY) {
      await client.query('ROLLBACK');
      return { allowed: false, reason: 'account' };
    }
    await client.query(
      `INSERT INTO pdf_download_usage (profile_id, day, bytes, downloads)
       VALUES ($1, CURRENT_DATE, $2, 1)
       ON CONFLICT (profile_id, day) DO UPDATE
       SET bytes = pdf_download_usage.bytes + EXCLUDED.bytes,
           downloads = pdf_download_usage.downloads + 1`,
      [profileId, bytes]
    );
    await client.query('COMMIT');
    return { allowed: true };
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch {}
    throw err;
  } finally {
    client.release();
  }
}

async function updateProfile(id, name) {
  await query('UPDATE profiles SET name = $1 WHERE id = $2', [name, id]);
  // 只返回展示字段：凭证哈希等内部字段绝不进 API 响应（与 listProfiles 口径一致）
  const r = await query('SELECT id, name, avatar_url FROM profiles WHERE id = $1', [id]);
  return r.rows[0] || null;
}

// 换头像：存 Supabase Storage 的图片地址
async function setAvatar(id, url) {
  await query('UPDATE profiles SET avatar_url = $1 WHERE id = $2', [url, id]);
  // 只返回展示字段：凭证哈希等内部字段绝不进 API 响应（与 listProfiles 口径一致）
  const r = await query('SELECT id, name, avatar_url FROM profiles WHERE id = $1', [id]);
  return r.rows[0] || null;
}

// ---------- 对话（conversations / messages） ----------

async function listConversations(profileId) {
  // 收藏的会话置顶（favorite DESC），其余按 id DESC（最新在前）
  const r = await query(
    'SELECT * FROM conversations WHERE "profileId" = $1 ORDER BY favorite DESC, id DESC',
    [profileId]
  );
  return r.rows;
}

// 收藏 / 取消收藏单个会话（只改本账号的会话）
async function setConversationFavorite(id, profileId, favorite) {
  const r = await query(
    'UPDATE conversations SET favorite = $3 WHERE id = $1 AND "profileId" = $2 RETURNING *',
    [id, profileId, !!favorite]
  );
  return r.rows[0] || null;
}

// 批量删除会话（只删本账号的；消息靠外键 CASCADE 连带删除）
// ids 为空或超限时直接返回 0，不执行删除
async function deleteConversations(ids, profileId) {
  const list = (Array.isArray(ids) ? ids : []).map((v) => Number(v)).filter((v) => Number.isInteger(v));
  if (!list.length || list.length > 200) return 0;
  const r = await query(
    'DELETE FROM conversations WHERE id = ANY($1::int[]) AND "profileId" = $2',
    [list, profileId]
  );
  return r.rowCount;
}

async function getConversation(id, profileId) {
  const r = await query(
    'SELECT * FROM conversations WHERE id = $1 AND "profileId" = $2',
    [id, profileId]
  );
  const conv = r.rows[0] || null;
  if (!conv) return null;
  // 一次查出该对话的全部消息（按时间正序）
  const m = await query(
    'SELECT * FROM messages WHERE "conversationId" = $1 AND "profileId" = $2 ORDER BY id',
    [id, profileId]
  );
  conv.messages = m.rows;
  return conv;
}

async function createConversation(profileId, title) {
  const r = await query(
    'INSERT INTO conversations ("profileId", title) VALUES ($1, $2) RETURNING *',
    [profileId, title || '新的对话']
  );
  return r.rows[0];
}

// C3 补标题（第五轮 GPT-B 裁决选 A）：只在标题仍为默认值/空值时更新；
// WHERE 里同时校验会话 id、profileId 和默认标题条件，防止覆盖已有标题。
// 命中 0 行（已有标题或会话不存在）时返回 null，调用方不报错。
async function updateConversationTitle(id, profileId, title) {
  const r = await query(
    `UPDATE conversations SET title = $3 WHERE id = $1 AND "profileId" = $2
     AND (title IS NULL OR title = '' OR title = '新的对话') RETURNING *`,
    [id, profileId, title || '新的对话']
  );
  return r.rows[0] || null;
}

async function addMessage(profileId, conversationId, role, content, metadata) {
  // metadata 可选：assistant 消息存 { kbRefs: [...] }（引用块持久化，迁移 011），
  // 不传就是 '{}'（列默认值）；JSON.stringify 后存 JSONB 列。
  const r = await query(
    'INSERT INTO messages ("profileId", "conversationId", role, content, metadata) VALUES ($1, $2, $3, $4, $5) RETURNING *',
    [profileId, conversationId, role, content, JSON.stringify(metadata || {})]
  );
  return r.rows[0];
}

async function deleteConversation(id, profileId) {
  const r = await query(
    'DELETE FROM conversations WHERE id = $1 AND "profileId" = $2',
    [id, profileId]
  );
  return r.rowCount;
}

// ---------- 错题（mistakes） ----------

async function listMistakes(profileId, subject) {
  if (subject) {
    // 按科目筛选
    const r = await query(
      'SELECT * FROM mistakes WHERE "profileId" = $1 AND subject = $2 ORDER BY id DESC',
      [profileId, subject]
    );
    return r.rows;
  }
  const r = await query(
    'SELECT * FROM mistakes WHERE "profileId" = $1 ORDER BY id DESC',
    [profileId]
  );
  return r.rows;
}

async function createMistake(m) {
  const r = await query(
    `INSERT INTO mistakes ("profileId", subject, "questionText", "questionImageUrl", "answerText", "answerImageUrl", reason, mastered)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8) RETURNING *`,
    [
      m.profileId, m.subject || '', m.questionText || '', m.questionImageUrl || '',
      m.answerText || '', m.answerImageUrl || '', m.reason || '', bool(m.mastered),
    ]
  );
  return r.rows[0];
}

async function updateMistake(id, profileId, patch) {
  // 只更新传来的字段，避免覆盖没传的字段（$n 编号按 values 数组顺序来）
  const fields = [];
  const values = [];
  let i = 1;
  for (const k of ['subject', 'questionText', 'questionImageUrl', 'answerText', 'answerImageUrl', 'reason']) {
    if (patch[k] !== undefined) {
      fields.push(`"${k}" = $${i++}`);
      values.push(patch[k]);
    }
  }
  if (patch.mastered !== undefined) {
    fields.push(`mastered = $${i++}`);
    values.push(bool(patch.mastered));
  }
  if (fields.length === 0) {
    const r0 = await query(
      'SELECT * FROM mistakes WHERE id = $1 AND "profileId" = $2',
      [id, profileId]
    );
    return r0.rows[0] || null;
  }
  values.push(id, profileId);
  // UPDATE ... RETURNING * 一条搞定，不用 UPDATE 完再 SELECT（返回结构与原来一致）
  const r = await query(
    `UPDATE mistakes SET ${fields.join(', ')} WHERE id = $${i++} AND "profileId" = $${i++} RETURNING *`,
    values
  );
  return r.rows[0] || null;
}

async function deleteMistake(id, profileId) {
  const r = await query(
    'DELETE FROM mistakes WHERE id = $1 AND "profileId" = $2',
    [id, profileId]
  );
  return r.rowCount;
}

async function countMistakes(profileId) {
  const r = await query(
    'SELECT COUNT(*) AS n FROM mistakes WHERE "profileId" = $1',
    [profileId]
  );
  return Number(r.rows[0].n);
}

// 已掌握错题数：个人中心“已掌握 x/y”以前是全量拉错题列表再数，改成聚合计数
async function countMasteredMistakes(profileId) {
  const r = await query(
    'SELECT COUNT(*) AS n FROM mistakes WHERE "profileId" = $1 AND mastered = 1',
    [profileId]
  );
  return Number(r.rows[0].n);
}

// ---------- 笔记（notes） ----------

async function listNotes(profileId, { q, tag, archived } = {}) {
  // 搜索/标签/归档都是可选条件，动态拼 SQL（$n 编号跟着 params 走）
  let sql = 'SELECT * FROM notes WHERE "profileId" = $1';
  const params = [profileId];
  let i = 2;
  if (q) {
    sql += ` AND (title LIKE $${i} OR content LIKE $${i + 1})`;
    params.push(`%${q}%`, `%${q}%`);
    i += 2;
  }
  if (tag) {
    sql += ` AND tags LIKE $${i}`;
    params.push(`%"${tag}"%`); // tags 存的是 JSON 数组，这里做简单的包含匹配
    i += 1;
  }
  if (archived !== undefined) {
    sql += ` AND archived = $${i}`;
    params.push(bool(archived === '1' || archived === 1 || archived === true));
    i += 1;
  }
  sql += ' ORDER BY pinned DESC, updated_at DESC'; // 置顶的排前面
  const r = await query(sql, params);
  return r.rows;
}

async function createNote(n) {
  const r = await query(
    `INSERT INTO notes ("profileId", title, content, images, tags, color, pinned, archived)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8) RETURNING *`,
    [
      n.profileId, n.title || '', n.content || '',
      JSON.stringify(n.images || []), JSON.stringify(n.tags || []),
      n.color || '', bool(n.pinned), bool(n.archived),
    ]
  );
  return r.rows[0];
}

async function updateNote(id, profileId, patch) {
  const fields = [];
  const values = [];
  let i = 1;
  for (const k of ['title', 'content', 'color']) {
    if (patch[k] !== undefined) {
      fields.push(`"${k}" = $${i++}`);
      values.push(patch[k]);
    }
  }
  for (const k of ['images', 'tags']) {
    if (patch[k] !== undefined) {
      fields.push(`"${k}" = $${i++}`);
      values.push(JSON.stringify(patch[k]));
    }
  }
  for (const k of ['pinned', 'archived']) {
    if (patch[k] !== undefined) {
      fields.push(`"${k}" = $${i++}`);
      values.push(bool(patch[k]));
    }
  }
  fields.push('updated_at = now()');
  values.push(id, profileId);
  // UPDATE ... RETURNING * 一条搞定，不用 UPDATE 完再 SELECT（返回结构与原来一致）
  const r = await query(
    `UPDATE notes SET ${fields.join(', ')} WHERE id = $${i++} AND "profileId" = $${i++} RETURNING *`,
    values
  );
  return r.rows[0] || null;
}

async function deleteNote(id, profileId) {
  const r = await query(
    'DELETE FROM notes WHERE id = $1 AND "profileId" = $2',
    [id, profileId]
  );
  return r.rowCount;
}

async function countNotes(profileId) {
  const r = await query(
    'SELECT COUNT(*) AS n FROM notes WHERE "profileId" = $1',
    [profileId]
  );
  return Number(r.rows[0].n);
}

// ---------- 生词本（vocabulary） ----------

// 记忆曲线间隔表（天）：1 → 3 → 7 → 15 → 30
const INTERVALS = [1, 3, 7, 15, 30];

async function listVocabulary(profileId) {
  const r = await query(
    'SELECT * FROM vocabulary WHERE "profileId" = $1 ORDER BY id DESC',
    [profileId]
  );
  return r.rows;
}

async function createVocabulary(v) {
  // 写入前统一规范化：去空格 + 小写（与 010 迁移的唯一索引口径一致，"Apple" 和 "apple" 是同一个词）
  const word = (v.word || '').trim().toLowerCase();
  // 幂等写入：同一账号同一词重复提交时不插第二条，返回已有的那条
  const r = await query(
    'INSERT INTO vocabulary ("profileId", word, phonetic, meaning) VALUES ($1, $2, $3, $4) ON CONFLICT ("profileId", word) DO NOTHING RETURNING *',
    [v.profileId, word, v.phonetic || '', v.meaning || '']
  );
  if (r.rows[0]) return r.rows[0];
  const existing = await query(
    'SELECT * FROM vocabulary WHERE "profileId" = $1 AND word = $2',
    [v.profileId, word]
  );
  return existing.rows[0];
}

async function setVocabularyMastered(id, profileId, mastered) {
  // UPDATE ... RETURNING * 一条搞定，不用 UPDATE 完再 SELECT
  const r = await query(
    'UPDATE vocabulary SET mastered = $1 WHERE id = $2 AND "profileId" = $3 RETURNING *',
    [bool(mastered), id, profileId]
  );
  return r.rows[0] || null;
}

// 复习一次：答对（known）按记忆曲线推进间隔，答错（unknown）重置为 1 天
async function reviewVocabulary(id, profileId, known) {
  const r0 = await query(
    'SELECT * FROM vocabulary WHERE id = $1 AND "profileId" = $2',
    [id, profileId]
  );
  const row = r0.rows[0] || null;
  if (!row) return null;
  let next;
  if (known) {
    // 找到当前间隔在间隔表中的位置，推进到下一档
    // 注意：pg 返回的字段名保持驼峰（建表时加了双引号），直接用 row.intervalDays
    const idx = INTERVALS.indexOf(Number(row.intervalDays));
    next = INTERVALS[Math.min(idx === -1 ? 0 : idx + 1, INTERVALS.length - 1)];
  } else {
    next = 1; // 答错了就回到 1 天，明天再看
  }
  // 计算下次复习日期：今天 + next 天
  const d = new Date();
  d.setDate(d.getDate() + next);
  const nextReview = d.toISOString().slice(0, 10);
  // UPDATE ... RETURNING * 一条搞定（前面的 SELECT 是算间隔必需的，保留；只省掉更新后的再查）
  const r = await query(
    'UPDATE vocabulary SET "intervalDays" = $1, "nextReview" = $2, "reviewCount" = "reviewCount" + 1 WHERE id = $3 AND "profileId" = $4 RETURNING *',
    [next, nextReview, id, profileId]
  );
  return r.rows[0] || null;
}

// 跳过：今天先不复习，明天再看——只把下次复习日期推到明天，
// 不动间隔、不记一次复习、不改掌握状态（跟"答错了"的区别：答错会把间隔重置为 1 天）
async function skipVocabulary(id, profileId) {
  const d = new Date();
  d.setDate(d.getDate() + 1);
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  const nextReview = `${d.getFullYear()}-${m}-${day}`;
  const r = await query(
    'UPDATE vocabulary SET "nextReview" = $1 WHERE id = $2 AND "profileId" = $3 RETURNING *',
    [nextReview, id, profileId]
  );
  return r.rows[0] || null;
}

// 删除生词：只删本账号的（id + profileId 双条件，防越权删别人的词）
async function deleteVocabulary(id, profileId) {
  const r = await query(
    'DELETE FROM vocabulary WHERE id = $1 AND "profileId" = $2',
    [id, profileId]
  );
  return r.rowCount;
}

// 今天该复习的词：nextReview <= 今天 且还没掌握
async function listDueVocabulary(profileId) {
  const r = await query(
    'SELECT * FROM vocabulary WHERE "profileId" = $1 AND mastered = 0 AND "nextReview" <= $2 ORDER BY "nextReview"',
    [profileId, today()]
  );
  return r.rows;
}

async function countWords(profileId) {
  const r = await query(
    'SELECT COUNT(*) AS n FROM vocabulary WHERE "profileId" = $1',
    [profileId]
  );
  return Number(r.rows[0].n);
}

// ---------- 查词历史（word_history） ----------

async function recordWordHistory(profileId, word) {
  // 同一账号查过的词只保留一条（表上有 UNIQUE 约束）；重复查词时把 looked_at
  // 更新为本次时间，旧词能重新回到最近历史前排
  await query(
    'INSERT INTO word_history ("profileId", word) VALUES ($1, $2) ON CONFLICT ("profileId", word) DO UPDATE SET looked_at = now()',
    [profileId, word]
  );
}

async function listWordHistory(profileId) {
  // 界面只展示前 20 条（前端 slice(0, 20)），后端直接 LIMIT 20，别把几年历史全量返回
  const r = await query(
    'SELECT word, looked_at AS "createdAt" FROM word_history WHERE "profileId" = $1 ORDER BY looked_at DESC LIMIT 20',
    [profileId]
  );
  return r.rows;
}

async function clearWordHistory(profileId) {
  const r = await query('DELETE FROM word_history WHERE "profileId" = $1', [profileId]);
  return r.rowCount;
}

// ---------- 打卡（checkins） ----------

// 打卡 + 累计天数 + 连续天数，一条 SQL 一趟搞定（2026-12-29 优化）。
// 以前是插入 → count → 查全部日期算连续，串行 3 趟数据库往返，
// serverless 冷启动/跨区时每趟都要等，用户就盯着「打卡中…」。
// 注意 CTE 的快照语义：同一条语句里后面的 SELECT 看不见 ins 刚插入的行，
// 所以 dates 用 UNION 把 ins 的日期并进来（重复打卡时 ins 为空、靠已有行；
// 首次打卡靠 ins 那行，UNION 去重不会双计）。
// 连续天数用递归 CTE 从最近一天（今天或昨天）往前走，断一天就停，
// 只走连续段的长度，不再把全部历史日期拉回 Node 数。
async function checkinAndStreak(profileId) {
  const r = await query(
    `WITH RECURSIVE ins AS (
       INSERT INTO checkins ("profileId", date) VALUES ($1, $2)
       ON CONFLICT ("profileId", date) DO NOTHING RETURNING date
     ), dates AS (
       SELECT date::date AS d FROM checkins
       WHERE "profileId" = $1 AND date::date <= $2::date
       UNION SELECT date::date FROM ins
     ), anchor AS (SELECT MAX(d) AS d FROM dates)
     , walk(d, n) AS (
       SELECT anchor.d, 1 FROM anchor WHERE anchor.d >= $2::date - 1
       UNION ALL
       SELECT dates.d, walk.n + 1 FROM walk JOIN dates ON dates.d = walk.d - 1
     )
     SELECT (SELECT COUNT(*) FROM dates) AS "checkinDays",
       COALESCE((SELECT MAX(n) FROM walk), 0) AS "streakDays"`,
    [profileId, today()]
  );
  return {
    checkinDays: Number(r.rows[0].checkinDays),
    streakDays: Number(r.rows[0].streakDays),
  };
}

async function checkin(profileId) {
  return (await checkinAndStreak(profileId)).checkinDays;
}

async function recentCheckinDates(profileId, days = 7) {
  const r = await query(
    'SELECT date FROM checkins WHERE "profileId" = $1 ORDER BY date DESC LIMIT $2',
    [profileId, days]
  );
  return r.rows.map((x) => x.date);
}

async function countCheckinDays(profileId) {
  const r = await query(
    'SELECT COUNT(*) AS n FROM checkins WHERE "profileId" = $1',
    [profileId]
  );
  return Number(r.rows[0].n);
}

// 连续打卡天数：从今天（或昨天）往前数，断一天就停。
// 递归 CTE 在库里走完只回一个数字（以前把全部历史日期拉回 Node 再数，
// 打卡几年就是上千行白传）。今天没打卡就从昨天开始算（anchor 允许昨天），
// 否则 streak 会因为"今天还没打卡"被清零——与旧逻辑口径一致。
async function streakDays(profileId) {
  const r = await query(
    `WITH RECURSIVE dates AS (
       SELECT date::date AS d FROM checkins
       WHERE "profileId" = $1 AND date::date <= $2::date
     ), anchor AS (SELECT MAX(d) AS d FROM dates)
     , walk(d, n) AS (
       SELECT anchor.d, 1 FROM anchor WHERE anchor.d >= $2::date - 1
       UNION ALL
       SELECT dates.d, walk.n + 1 FROM walk JOIN dates ON dates.d = walk.d - 1
     )
     SELECT COALESCE((SELECT MAX(n) FROM walk), 0) AS "streakDays"`,
    [profileId, today()]
  );
  return Number(r.rows[0].streakDays);
}

// ---------- 设置（settings，一个账号一行） ----------

// 设置短缓存：与鉴权缓存同款 30 秒进程内缓存。助手页挂载时同一接口会被连查多次
// （两个 effect + App 层），问答/OCR 的 custom 路径每次还要再查一次；设置本身很少变，
// 30 秒 TTL + 写时立即清缓存，跨实例最长 30 秒后一致（与鉴权缓存同款取舍）。
const settingsCache = new Map(); // String(profileId) -> { value, at }
async function getSettings(profileId) {
  const key = String(profileId);
  const hit = cacheGet(settingsCache, key);
  if (hit.found) return { ...hit.value }; // 拷一份，避免调用方误改缓存里的对象
  let r = await query('SELECT * FROM settings WHERE "profileId" = $1', [profileId]);
  if (r.rows.length === 0) {
    // 第一次访问自动建一行默认设置：新账号默认走 GPT 内置线路
    // （2026-12-18 用户改令 GPT 替换智谱为默认主答；GPT 没配 Key 时
    // 回落智谱内置线路）。都不用填 Key 就能直接问；想换供应商在设置里一键切。
    const gpt = getGptLine();
    const builtin = getBuiltinLine();
    const seed = gpt.apiKey
      ? { provider: 'gpt', endpoint: gpt.endpoint, model: gpt.model }
      : builtin;
    await query('INSERT INTO settings ("profileId", "aiProvider", "aiEndpoint", "aiModel") VALUES ($1, $2, $3, $4)', [profileId, seed.provider, seed.endpoint, seed.model]);
    r = await query('SELECT * FROM settings WHERE "profileId" = $1', [profileId]);
  }
  cacheSet(settingsCache, key, r.rows[0]);
  return r.rows[0];
}

async function updateSettings(profileId, patch) {
  await getSettings(profileId); // 确保行存在
  const fields = [];
  const values = [];
  let i = 1;
  for (const k of ['displayName', 'fontSize', 'theme', 'aiProvider', 'aiModel', 'aiEndpoint']) {
    if (patch[k] !== undefined) {
      fields.push(`"${k}" = $${i++}`);
      values.push(patch[k]);
    }
  }
  if (fields.length > 0) {
    values.push(profileId);
    // UPDATE ... RETURNING * 直接拿回更新后的行，不用再查一次（无字段可改时仍走老路查一次）
    const r = await query(
      `UPDATE settings SET ${fields.join(', ')} WHERE "profileId" = $${i} RETURNING *`,
      values
    );
    // 写后立即清缓存：否则最后的 getSettings 会命中开头的旧缓存，返回改前的值
    settingsCache.delete(String(profileId));
    if (r.rows[0]) return r.rows[0];
  }
  return getSettings(profileId);
}

// ---------- 每日早报（全站公共只读，不分账号） ----------
// date 列是 DATE 类型，pg 驱动会把它解析成 JS Date 对象，受时区影响可能差一天，
// 所以一律用 to_char 转成 YYYY-MM-DD 字符串再返回。sections 是 JSONB，
// pg 会自动解析成 JS 对象，直接透传。
async function getLatestBriefing() {
  const r = await query(
    `SELECT to_char(date, 'YYYY-MM-DD') AS date, title, sections
     FROM daily_briefings ORDER BY date DESC LIMIT 1`
  );
  return r.rows[0] || null;
}

async function getBriefingByDate(date) {
  const r = await query(
    `SELECT to_char(date, 'YYYY-MM-DD') AS date, title, sections
     FROM daily_briefings WHERE date = $1`,
    [date]
  );
  return r.rows[0] || null;
}

// ---------- 汕头看板（全站公共只读，不分账号） ----------
// date 用 to_char 转字符串的道理同上。payload 是 JSONB，
// pg 会自动解析成 JS 对象，直接透传。
async function getLatestShantouBoard() {
  const r = await query(
    `SELECT to_char(date, 'YYYY-MM-DD') AS date, payload
     FROM shantou_boards ORDER BY date DESC LIMIT 1`
  );
  return r.rows[0] || null;
}

async function getShantouBoardByDate(date) {
  const r = await query(
    `SELECT to_char(date, 'YYYY-MM-DD') AS date, payload
     FROM shantou_boards WHERE date = $1`,
    [date]
  );
  return r.rows[0] || null;
}

module.exports = {
  today,
  authenticateEmailProfile, listProfiles, getProfile, getProfileAuthHash, createProfile, claimProfile, rotateProfileToken, getProfilePassword, setProfilePasswordHash, consumeSearchQuota, consumeGptQuota, consumePdfDownloadQuota, updateProfile, setAvatar,
  listConversations, getConversation, createConversation, addMessage, deleteConversation,
  setConversationFavorite, deleteConversations, updateConversationTitle,
  listMistakes, createMistake, updateMistake, deleteMistake, countMistakes, countMasteredMistakes,
  listNotes, createNote, updateNote, deleteNote, countNotes,
  listVocabulary, createVocabulary, setVocabularyMastered, reviewVocabulary, skipVocabulary, deleteVocabulary,
  listDueVocabulary, countWords,
  recordWordHistory, listWordHistory, clearWordHistory,
  checkin, checkinAndStreak, countCheckinDays, streakDays,
  getSettings, updateSettings,
  getSiteConfig, setSiteConfig, resetAll, recentCheckinDates,
  kbCount, kbClear, kbInsertBatch, kbReplaceBatch, kbSearch, kbChunksByIdentity, kbDirectoryBlocks, kbKeywordSearch, extractKeywordGrams, kbBookStats, kbBookChunks, kbDeleteBook,
  kbFaqSearch, kbFaqInsertBatch,
  getLatestBriefing, getBriefingByDate,
  getLatestShantouBoard, getShantouBoardByDate,
  diagSubjectStats, diagPickQuestions, diagQuestionsByIds, diagPrerequisites,
  diagInsertRecord, diagHistory,
};

// ---------- RAG 知识库 ----------
// 表 kb_chunks：book/chapter/section/page_start/page_end/text/embedding(vector 2048)
// 注意：embedding 用 pgvector 存，SQL 里拼成 '[0.1,0.2,...]' 字面量 + ::vector 强转。

async function kbCount() {
  const r = await query('SELECT COUNT(*)::int AS c FROM kb_chunks');
  return r.rows[0].c;
}

// 原子替换整本知识库：清空与批量插入必须在同一连接/事务里完成。
async function kbReplaceBatch(chunks) {
  if (!Array.isArray(chunks) || chunks.length === 0) {
    throw new Error('kbReplaceBatch requires a non-empty chunks array');
  }
  const vals = [];
  const params = [];
  chunks.forEach((c, i) => {
    const b = i * 8;
    vals.push(`($${b + 1},$${b + 2},$${b + 3},$${b + 4},$${b + 5},$${b + 6},$${b + 7}::vector,$${b + 8})`);
    params.push(
      c.book || '', c.chapter || '', c.section || '',
      c.page_start || 0, c.page_end || 0, c.text || '',
      '[' + (c.embedding || []).join(',') + ']',
      c.profile_id || 0
    );
  });
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    // 只清共享库（profile_id=0）：整库替换不许误删以后某人自建的私有块
    await client.query('DELETE FROM kb_chunks WHERE profile_id = 0');
    const r = await client.query(
      `INSERT INTO kb_chunks (book, chapter, section, page_start, page_end, text, embedding, profile_id)
       VALUES ${vals.join(',')}`,
      params
    );
    await client.query('COMMIT');
    return r.rowCount;
  } catch (e) {
    try { await client.query('ROLLBACK'); } catch {}
    throw e;
  } finally {
    client.release();
  }
}

// 按书统计：每本书的块数（文字/图片分开）、入库时间。知识库管理页用。
async function kbBookStats() {
  const r = await query(
    `SELECT book,
            COALESCE(COUNT(*)::int, 0) AS chunks,
            COALESCE(SUM(CASE WHEN text LIKE '【教材插图】%' THEN 1 ELSE 0 END)::int, 0) AS fig_chunks,
            COALESCE(COUNT(*)::int, 0) - COALESCE(SUM(CASE WHEN text LIKE '【教材插图】%' THEN 1 ELSE 0 END)::int, 0) AS text_chunks,
            MIN(created_at) AS first_ingest,
            MAX(created_at) AS last_ingest
     FROM kb_chunks
     GROUP BY book
     ORDER BY MIN(created_at) ASC`
  );
  return r.rows;
}

// 按书分页列块：知识库管理页点书名展开详情用。按书页码排序；embedding 不返回
// （向量只给检索用，列表不需要，省流量）。total 用窗口函数一次查出，免二次 COUNT。
async function kbBookChunks(book, limit, offset) {
  const r = await query(
    `SELECT id, chapter, section, page_start, page_end, text,
            COUNT(*) OVER()::int AS total
     FROM kb_chunks
     WHERE book = $1
     ORDER BY page_start ASC NULLS LAST, id ASC
     LIMIT $2 OFFSET $3`,
    [book, limit, offset]
  );
  return {
    total: r.rows.length > 0 ? r.rows[0].total : 0,
    chunks: r.rows.map(({ total, ...c }) => c),
  };
}

// 按书名删除整本书的知识块（知识库管理页的删除按钮用，前端必须二次确认）
// 同时清除该书在 kb_faq 的标准问答，两步在同一个事务里保证原子性。
async function kbDeleteBook(book) {
  // 事务内必须复用同一个 client；pool.query 会在每次调用时独立借还连接，
  // 不能保证 BEGIN / DELETE / COMMIT 落在同一条数据库连接上。
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const r = await client.query('DELETE FROM kb_chunks WHERE book = $1', [book]);
    await client.query('DELETE FROM kb_faq WHERE book = $1', [book]);
    await client.query('COMMIT');
    return r.rowCount;
  } catch (e) {
    try { await client.query('ROLLBACK'); } catch {}
    throw e;
  } finally {
    client.release();
  }
}

async function kbClear() {
  await query('DELETE FROM kb_chunks');
}

// 批量入库：chunks = [{book, chapter, section, page_start, page_end, text, embedding:[2048]}]
// 一次拼多行 VALUES，单次建议 ≤100 块（Vercel 请求体 4.5MB 上限）
async function kbInsertBatch(chunks) {
  if (!chunks.length) return 0;
  const vals = [];
  const params = [];
  chunks.forEach((c, i) => {
    const b = i * 8;
    vals.push(`($${b + 1},$${b + 2},$${b + 3},$${b + 4},$${b + 5},$${b + 6},$${b + 7}::vector,$${b + 8})`);
    params.push(
      c.book || '', c.chapter || '', c.section || '',
      c.page_start || 0, c.page_end || 0, c.text || '',
      '[' + (c.embedding || []).join(',') + ']',
      c.profile_id || 0
    );
  });
  const r = await query(
    `INSERT INTO kb_chunks (book, chapter, section, page_start, page_end, text, embedding, profile_id)
     VALUES ${vals.join(',')}`,
    params
  );
  return r.rowCount;
}

// 向量检索：embedding 是 2048 维数组，按余弦距离（<=>）取最相关的 topK 块。
// 数据量小（几百块）直接全表扫，毫秒级，不建索引。
// 向量检索：embedding 是 2048 维数组，按余弦距离（<=>）取最相关的 topK 块。
// 数据量小（几百块）直接全表扫，毫秒级，不建索引。
// profileId 可选：传了就只返回共享（profile_id=0）加自己的块；不传不过滤（老行为）。
async function kbSearch(embedding, topK = 5, profileId) {
  const vec = '[' + embedding.join(',') + ']';
  const pid = profileId === undefined || profileId === null || Number.isNaN(Number(profileId)) ? null : Number(profileId);
  const r = await query(
    `SELECT book, chapter, section, page_start, page_end, text,
            (embedding <=> $1::vector) AS distance
     FROM kb_chunks
     ${pid === null ? '' : 'WHERE profile_id IN (0, $3)'}
     ORDER BY distance ASC
     LIMIT $2`,
    pid === null ? [vec, topK] : [vec, topK, pid]
  );
  return r.rows;
}

// 同页图文绑定（第六轮 GPT-B 裁决 3A）：按身份精确匹配取同页文字块，
// 排除图片描述块（text 以“教材插图”标记开头）；profile_id 沿用检索口径 IN (0, pid)。
const FIG_TEXT_PREFIX = '【教材插图】';
async function kbChunksByIdentity({ book, chapter, section, page_start, page_end, profileId }) {
  const pid = profileId === undefined || profileId === null || Number.isNaN(Number(profileId)) ? null : Number(profileId);
  const r = await query(
    `SELECT book, chapter, section, page_start, page_end, text
     FROM kb_chunks
     WHERE book = $1 AND chapter = $2 AND section = $3 AND page_start = $4 AND page_end = $5
       AND text NOT LIKE $6
       ${pid === null ? '' : 'AND profile_id IN (0, $7)'}
     ORDER BY text ASC`,
    pid === null
      ? [book || '', chapter || '', section || '', page_start, page_end, FIG_TEXT_PREFIX + '%']
      : [book || '', chapter || '', section || '', page_start, page_end, FIG_TEXT_PREFIX + '%', pid]
  );
  return r.rows;
}

// 目录块全量取回（第八轮 GPT 裁决 C-A）：目录块以 page_start <= 0 存库（kb.js 的
// parseDirectoryBlock 约定）；profile 可见性与 kbChunksByIdentity 一致 IN (0, pid)。
// 数量小（全库目录块几十条），一次取回、内存里做精确匹配与歧义检查。
async function kbDirectoryBlocks(profileId) {
  const pid = profileId === undefined || profileId === null || Number.isNaN(Number(profileId)) ? null : Number(profileId);
  const r = await query(
    `SELECT book, chapter, section, page_start, page_end, text
     FROM kb_chunks
     WHERE page_start <= 0
       ${pid === null ? '' : 'AND profile_id IN (0, $1)'}
     ORDER BY book ASC, page_start ASC`,
    pid === null ? [] : [pid]
  );
  return r.rows;
}

// 高频问答检索：把问题转成向量，在 kb_faq 里找最像的一道标准问答，
// 返回余弦距离最小的一条（调用方按阈值决定是否采用）。
async function kbFaqSearch(embedding, profileId, limit = 1) {
  const vec = '[' + embedding.join(',') + ']';
  const pid = profileId === undefined || profileId === null || Number.isNaN(Number(profileId)) ? null : Number(profileId);
  // limit 只取前两名作日志/诊断用（GPT 第二轮证据缺口：要记录 FAQ 前两名距离，
  // LIMIT 1 的旧查询拿不到第二名）；采用判定仍只看第 1 名 < 0.3，不动阈值。
  const n = Number.isInteger(limit) && limit > 0 ? Math.min(limit, 5) : 1;
  const r = await query(
    `SELECT book, chapter, question, answer, page_start, page_end,
            (embedding <=> $1::vector) AS distance
     FROM kb_faq
     ${pid === null ? '' : 'WHERE profile_id IN (0, $2)'}
     ORDER BY distance ASC
     LIMIT ${n}`,
    pid === null ? [vec] : [vec, pid]
  );
  return r.rows;
}

// 高频问答入库：items = [{book, chapter, question, answer, page_start, page_end, embedding:[2048]}]
async function kbFaqInsertBatch(items) {
  if (!items.length) return 0;
  const vals = [];
  const params = [];
  items.forEach((c, i) => {
    const b = i * 7;
    vals.push(`($${b + 1},$${b + 2},$${b + 3},$${b + 4},$${b + 5},$${b + 6},$${b + 7}::vector)`);
    params.push(
      c.book || '', c.chapter || '', c.question || '', c.answer || '',
      c.page_start ?? 0, c.page_end ?? 0,
      '[' + (c.embedding || []).join(',') + ']'
    );
  });
  const r = await query(
    `INSERT INTO kb_faq (book, chapter, question, answer, page_start, page_end, embedding)
     VALUES ${vals.join(',')}`,
    params
  );
  return r.rowCount;
}

// 关键词检索：和向量检索互补。向量懂同义（如"定义"≈"含义"），关键词保精确
// （如数学符号 card(A)、"韦恩图"这种生僻术语向量容易搜偏）。
// 中文不分词，直接拆 2-gram 做 ILIKE 模糊匹配，按命中不同 gram 数排序。
// 提取 2-gram（纯函数）：先剥问句套话尾缀（与 kb.js FAQ 主题门共用
// normalizeQuestionCore，2026-12-11 盖斯定律修复），再去标点滑窗取 2 字，
// 去重、最多 20 个；kb.js 的关键词门槛复用它，保证两边 gram 完全一致。
// 不剥套话时“盖斯定律的内容是什么”拆出 9 个 gram，套话 gram 把真主题
// gram 稀释到 3/9，定义块进不了关键词路；剥完只剩“盖斯定律”3 个 gram。
function extractKeywordGrams(question) {
  const t = normalizeQuestionCore(question).replace(/[^\u4e00-\u9fa5a-z0-9]/g, '');
  const grams = [];
  const seen = new Set();
  for (let i = 0; i + 1 < t.length && grams.length < 20; i++) {
    const g = t.slice(i, i + 2);
    if (!seen.has(g)) { seen.add(g); grams.push(g); }
  }
  return grams;
}
async function kbKeywordSearch(question, limit = 9, profileId) {
  const grams = extractKeywordGrams(question);
  if (!grams.length) return [];
  const n = grams.length;
  const where = grams.map((_, i) => `text ILIKE $${i + 1}`).join(' OR ');
  const score = grams.map((_, i) => `(CASE WHEN text ILIKE $${n + i + 1} THEN 1 ELSE 0 END)`).join(' + ');
  const params = grams.map((g) => `%${g}%`);
  const safeLimit = Number.isInteger(limit) ? Math.min(Math.max(limit, 1), 20) : 9;
  const pid = profileId === undefined || profileId === null || Number.isNaN(Number(profileId)) ? null : Number(profileId);
  const profileFilter = pid === null ? '' : `profile_id IN (0, $${2 * n + 1}) AND `;
  const allParams = params.concat(params);
  if (pid !== null) allParams.push(pid);
  const r = await query(
    `SELECT book, chapter, section, page_start, page_end, text, (${score}) AS hits
     FROM kb_chunks WHERE ${profileFilter}(${where})
     ORDER BY hits DESC, id ASC LIMIT ${safeLimit}`,
    allParams
  );
  return r.rows;
}

// ---------- 知识点诊断（2026-12-18 新增，纯新增层） ----------
// 表：knowledge_points / point_prerequisites / point_questions / diagnosis_records
// （数据侧建表入库；本层只读知识点与题目，只写 diagnosis_records）

// 学科×书的点数/题数（诊断选学科页用）
async function diagSubjectStats() {
  const r = await query(
    `SELECT kp.subject, kp.book,
            COUNT(DISTINCT kp.id)::int AS points,
            COUNT(q.id)::int AS questions
       FROM knowledge_points kp
       LEFT JOIN point_questions q ON q.point_id = kp.id
      GROUP BY kp.subject, kp.book
      ORDER BY kp.subject, kp.book`
  );
  return r.rows;
}

// 随机抽题：同一知识点最多 1 题（DISTINCT ON point_id 先在点内随机挑一题，
// 再整体随机排序取 limit）。difficulties 非空时只从这些难度里抽
// （路由先抽 basic/standard，不够再补其他难度）。
// 只返回题面字段，绝不带 answer/explanation。
async function diagPickQuestions(subject, book, limit, difficulties) {
  const params = [subject, book || null, limit];
  let diffFilter = '';
  if (Array.isArray(difficulties) && difficulties.length) {
    params.push(difficulties);
    diffFilter = `AND q.difficulty = ANY($${params.length})`;
  }
  const r = await query(
    `SELECT * FROM (
       SELECT DISTINCT ON (q.point_id)
              q.id AS question_id, q.point_id, kp.name AS point_name,
              q.type, q.prompt, q.choices, q.difficulty
         FROM point_questions q
         JOIN knowledge_points kp ON kp.id = q.point_id
        WHERE kp.subject = $1
          AND ($2::text IS NULL OR kp.book = $2)
          ${diffFilter}
        ORDER BY q.point_id, random()
     ) picked
     ORDER BY random()
     LIMIT $3`,
    params
  );
  return r.rows;
}

// 按 ID 取题（含答案/解析/所属知识点定位），提交判分用
async function diagQuestionsByIds(ids) {
  const r = await query(
    `SELECT q.id AS question_id, q.point_id, q.type, q.prompt, q.choices,
            q.answer, q.explanation,
            kp.name AS point_name, kp.subject, kp.book, kp.chapter, kp.page
       FROM point_questions q
       JOIN knowledge_points kp ON kp.id = q.point_id
      WHERE q.id = ANY($1)`,
    [ids]
  );
  return r.rows;
}

// 一批知识点的先修点（一层）：返回行带 point_id 标明是谁的先修
async function diagPrerequisites(pointIds) {
  if (!pointIds.length) return [];
  const r = await query(
    `SELECT pp.point_id, kp.id AS prerequisite_id, kp.name, kp.book, kp.page
       FROM point_prerequisites pp
       JOIN knowledge_points kp ON kp.id = pp.prerequisite_id
      WHERE pp.point_id = ANY($1)
      ORDER BY pp.point_id, kp.name`,
    [pointIds]
  );
  return r.rows;
}

// 写一条诊断记录（detail/weakPoints 是 JS 对象，存 jsonb）
async function diagInsertRecord({ accountId, subject, book, total, correct, detail, weakPoints }) {
  const r = await query(
    `INSERT INTO diagnosis_records (account_id, subject, book, total, correct, detail, weak_points)
     VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7::jsonb)
     RETURNING id, created_at`,
    [accountId, subject, book || null, total, correct,
     JSON.stringify(detail), JSON.stringify(weakPoints)]
  );
  return r.rows[0];
}

// 当前账号最近 N 条诊断记录摘要
async function diagHistory(accountId, limit) {
  const r = await query(
    `SELECT id, subject, book, total, correct, weak_points, created_at
       FROM diagnosis_records
      WHERE account_id = $1
      ORDER BY created_at DESC, id DESC
      LIMIT $2`,
    [accountId, limit]
  );
  return r.rows;
}
