// 存储抽象：MemoryStore 仅测试/单实例（生产禁用，serverless 多实例不共享）；
// PgStore 对应 supabase/email-auth-migration.sql（未执行到生产，启用前须手动跑迁移）。
class MemoryStore{
  constructor(){this.challenges=new Map();this.sends=[];this.usernames=new Map();this.history=[];
    this.profiles=new Map();this.sessions=new Map();this.loginFails=[];this.events=[];this.outbox=[];}
  async getChallenge(email,purpose){return this.challenges.get(`${email}|${purpose}`)||null;}
  async putChallenge(c){this.challenges.set(`${c.email}|${c.purpose}`,{...c});}
  async recordAttempt(challenge,valid,max,now){
    const current=this.challenges.get(`${challenge.email}|${challenge.purpose}`);
    if(current!==challenge||current.consumedAt!=null)return false;
    if(valid||++current.attempts>=max)current.consumedAt=now;
    return true;
  }
  async recordSend(email,ip,ts){this.sends.push({email,ip,ts});}
  async sendsFor(email,ip,since){return this.sends.filter(s=>s.ts>=since&&((email&&s.email===email)||(ip&&s.ip===ip)));}
  async lastSendAt(email){const a=this.sends.filter(s=>s.email===email);return a.length?Math.max(...a.map(s=>s.ts)):0;}
  async getUsername(lower){return this.usernames.get(lower)||null;}
  async getUsernameByUser(userId){for(const u of this.usernames.values())if(u.userId===userId)return u;return null;}
  async signupAllowed(){return this.allowSignup!==false;}
  dataProfiles=new Map();
  async bindDataProfile(userId,name,legacyId,legacyHash){
    for(const profile of this.dataProfiles.values())if(profile.userId===userId)return profile;
    const legacy=this.dataProfiles.get(Number(legacyId));
    if(legacyHash&&legacy&&!legacy.userId&&legacy.hash===legacyHash){
      legacy.userId=userId;
      legacy.hash=null;
      return legacy;
    }
    const id=Math.max(0,...this.dataProfiles.keys())+1;
    const profile={id,userId,name};
    this.dataProfiles.set(id,profile);
    return profile;
  }
  async withProfile(userId,fn){
    const previous=this.pending;
    let release;
    this.pending=new Promise(resolve=>{release=resolve;});
    await previous;
    try{return await fn(this,await this.getProfile(userId));}finally{release();}
  }
  async putUsername(u){
    if(this.usernames.has(u.lower)||[...this.usernames.values()].some(row=>row.userId===u.userId))return false;
    this.usernames.set(u.lower,{...u});return true;
  }
  async deleteUsername(lower){this.usernames.delete(lower);}
  async addHistory(h){this.history.push({...h});}
  async protectedName(lower,now){return this.history.some(h=>h.lower===lower&&h.protectedUntil>now);}
  async putProfile(p){this.profiles.set(p.userId,{...p});}
  async getProfile(userId){return this.profiles.get(userId)||null;}
  async getProfileByEmail(email){for(const p of this.profiles.values())if(p.email===email)return p;return null;}
  async putSession(hash,s){this.sessions.set(hash,{...s});}
  async touchSession(hash,now){const session=this.sessions.get(hash);if(!session)return false;session.lastSeenAt=now;return true;}
  async getSession(hash){return this.sessions.get(hash)||null;}
  async deleteSession(hash){this.sessions.delete(hash);}
  async deleteSessionsForUser(userId){for(const[k,v]of this.sessions)if(v.userId===userId)this.sessions.delete(k);}
  async recordLoginFail(key,ts){this.loginFails.push({key,ts});}
  async loginFailsSince(key,since){return this.loginFails.filter(f=>f.key===key&&f.ts>=since).length;}
  async clearLoginFails(key){this.loginFails=this.loginFails.filter(f=>f.key!==key);}
  async addEvent(e){this.events.push({...e});}
  async addOutbox(o){if(!this.outbox.some(x=>x.dedupeKey===o.dedupeKey))this.outbox.push({...o});}
}
// Postgres 实现骨架：SQL 与迁移文件表结构一一对应；未跑迁移前不可用（默认关闭不会走到）。
class PgStore{
  constructor(pool){this.pool=pool;}
  async q(sql,params){return (await this.pool.query(sql,params)).rows;}
  async getChallenge(email,purpose){const r=await this.q('SELECT id,email_lower AS email,purpose,code_hmac AS hmac,extract(epoch from expires_at)*1000 AS "expiresAt",attempts,extract(epoch from consumed_at)*1000 AS "consumedAt" FROM auth_challenges WHERE email_lower=$1 AND purpose=$2 ORDER BY created_at DESC,id DESC LIMIT 1',[email,purpose]);return r[0]||null;}
  async recordAttempt(challenge,valid,max,now){
    const rows=await this.q(`UPDATE auth_challenges SET attempts=attempts+CASE WHEN $2 THEN 0 ELSE 1 END,
      consumed_at=CASE WHEN $2 OR attempts+1 >= $3 THEN to_timestamp($4/1000.0) END
      WHERE id=$1 AND consumed_at IS NULL AND expires_at>=to_timestamp($4/1000.0)
      AND id=(SELECT id FROM auth_challenges WHERE email_lower=$5 AND purpose=$6 ORDER BY created_at DESC,id DESC LIMIT 1)
      RETURNING id`,[challenge.id,valid,max,now,challenge.email,challenge.purpose]);
    return rows.length===1;
  }
  async putChallenge(c){await this.q('INSERT INTO auth_challenges(email_lower,purpose,code_hmac,expires_at,attempts,consumed_at) VALUES($1,$2,$3,to_timestamp($4/1000.0),$5,$6)',[c.email,c.purpose,c.hmac,c.expiresAt,c.attempts||0,c.consumedAt?new Date(c.consumedAt):null]);}
  async recordSend(email,ip,ts){await this.q('INSERT INTO auth_send_log(email_lower,ip,created_at) VALUES($1,$2,to_timestamp($3/1000.0))',[email,ip,ts]);}
  async sendsFor(email,ip,since){return this.q('SELECT email_lower AS email,ip,extract(epoch from created_at)*1000 AS ts FROM auth_send_log WHERE created_at>=to_timestamp($3/1000.0) AND (($1::text IS NOT NULL AND email_lower=$1) OR ($2::text IS NOT NULL AND ip=$2))',[email||null,ip||null,since]);}
  async lastSendAt(email){const r=await this.q('SELECT extract(epoch from max(created_at))*1000 AS ts FROM auth_send_log WHERE email_lower=$1',[email]);return Number(r[0]?.ts||0);}
  async getUsername(lower){const r=await this.q('SELECT username_lower AS lower,username_display AS display,auth_user_id AS "userId",extract(epoch from changed_at)*1000 AS "changedAt" FROM usernames WHERE username_lower=$1',[lower]);return r[0]||null;}
  async getUsernameByUser(userId){const r=await this.q('SELECT username_lower AS lower,username_display AS display,auth_user_id AS "userId",extract(epoch from changed_at)*1000 AS "changedAt" FROM usernames WHERE auth_user_id=$1',[userId]);return r[0]||null;}
  async signupAllowed(){return (await this.q("SELECT value FROM site_config WHERE key='allow_signup'"))[0]?.value!=='0';}
  async bindDataProfile(userId,name,legacyId,legacyHash){
    const existing=await this.q('SELECT id FROM profiles WHERE email_user_id=$1',[userId]);
    if(existing.length)return existing[0];
    if(legacyHash){
      const migrated=await this.q(`UPDATE profiles SET email_user_id=$1,auth_token_hash='email',password_hash=NULL
        WHERE id=$2 AND email_user_id IS NULL AND auth_token_hash=$3 RETURNING id`,[userId,legacyId,legacyHash]);
      if(migrated.length)return migrated[0];
    }
    const created=await this.q("INSERT INTO profiles(name,email_user_id,auth_token_hash) VALUES($1,$2,'email') RETURNING id",[name,userId]);
    return created[0];
  }
  async withProfile(userId,fn){
    const client=await this.pool.connect();
    try{
      await client.query('BEGIN');
      const store=new PgStore(client);
      await store.q('SELECT auth_user_id FROM user_profiles WHERE auth_user_id=$1 FOR UPDATE',[userId]);
      const result=await fn(store,await store.getProfile(userId));
      await client.query('COMMIT');
      return result;
    }catch(error){await client.query('ROLLBACK');throw error;}
    finally{client.release();}
  }
  async putUsername(u){
    const rows=await this.q('INSERT INTO usernames(username_lower,username_display,auth_user_id,changed_at) VALUES($1,$2,$3,to_timestamp($4/1000.0)) ON CONFLICT DO NOTHING RETURNING auth_user_id',[u.lower,u.display,u.userId,u.changedAt]);
    return rows.length===1;
  }
  async touchSession(hash,now){return (await this.q('UPDATE app_sessions SET last_seen_at=to_timestamp($2/1000.0) WHERE token_hash=$1 RETURNING token_hash',[hash,now])).length===1;}
  async deleteUsername(lower){await this.q('DELETE FROM usernames WHERE username_lower=$1',[lower]);}
  async addHistory(h){await this.q('INSERT INTO username_history(username_lower,auth_user_id,protected_until) VALUES($1,$2,to_timestamp($3/1000.0))',[h.lower,h.userId,h.protectedUntil]);}
  async protectedName(lower,now){const r=await this.q('SELECT 1 FROM username_history WHERE username_lower=$1 AND protected_until>to_timestamp($2/1000.0) LIMIT 1',[lower,now]);return r.length>0;}
  async putProfile(p){await this.q('INSERT INTO user_profiles(auth_user_id,email_lower,nickname,avatar_url,email_changed_at,recovered_at,confirmed) VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT(auth_user_id) DO UPDATE SET email_lower=EXCLUDED.email_lower,nickname=EXCLUDED.nickname,avatar_url=EXCLUDED.avatar_url,email_changed_at=EXCLUDED.email_changed_at,recovered_at=EXCLUDED.recovered_at,confirmed=EXCLUDED.confirmed',[p.userId,p.email,p.nickname||null,p.avatarUrl||null,p.emailChangedAt?new Date(p.emailChangedAt):null,p.recoveredAt?new Date(p.recoveredAt):null,!!p.confirmed]);}
  async getProfile(userId){const r=await this.q('SELECT auth_user_id AS "userId",email_lower AS email,nickname,avatar_url AS "avatarUrl",extract(epoch from email_changed_at)*1000 AS "emailChangedAt",extract(epoch from recovered_at)*1000 AS "recoveredAt",confirmed FROM user_profiles WHERE auth_user_id=$1',[userId]);return r[0]||null;}
  async getProfileByEmail(email){const r=await this.q('SELECT auth_user_id AS "userId",email_lower AS email,nickname,avatar_url AS "avatarUrl",extract(epoch from email_changed_at)*1000 AS "emailChangedAt",extract(epoch from recovered_at)*1000 AS "recoveredAt",confirmed FROM user_profiles WHERE email_lower=$1',[email]);return r[0]||null;}
  async putSession(hash,s){await this.q('INSERT INTO app_sessions(token_hash,auth_user_id,remember,created_at,last_seen_at,expires_at) VALUES($1,$2,$3,to_timestamp($4/1000.0),to_timestamp($5/1000.0),to_timestamp($6/1000.0)) ON CONFLICT(token_hash) DO UPDATE SET last_seen_at=EXCLUDED.last_seen_at',[hash,s.userId,!!s.remember,s.createdAt,s.lastSeenAt,s.expiresAt]);}
  async getSession(hash){const r=await this.q('SELECT auth_user_id AS "userId",remember,extract(epoch from created_at)*1000 AS "createdAt",extract(epoch from last_seen_at)*1000 AS "lastSeenAt",extract(epoch from expires_at)*1000 AS "expiresAt" FROM app_sessions WHERE token_hash=$1',[hash]);return r[0]||null;}
  async deleteSession(hash){await this.q('DELETE FROM app_sessions WHERE token_hash=$1',[hash]);}
  async deleteSessionsForUser(userId){await this.q('DELETE FROM app_sessions WHERE auth_user_id=$1',[userId]);}
  async recordLoginFail(key,ts){await this.q('INSERT INTO auth_rate_limits(key,created_at) VALUES($1,to_timestamp($2/1000.0))',[key,ts]);}
  async loginFailsSince(key,since){const r=await this.q('SELECT count(*)::int AS n FROM auth_rate_limits WHERE key=$1 AND created_at>=to_timestamp($2/1000.0)',[key,since]);return r[0].n;}
  async clearLoginFails(key){await this.q('DELETE FROM auth_rate_limits WHERE key=$1',[key]);}
  async addEvent(e){await this.q('INSERT INTO security_events(auth_user_id,event,created_at) VALUES($1,$2,to_timestamp($3/1000.0))',[e.userId||null,e.event,e.ts]);}
  async addOutbox(o){await this.q('INSERT INTO welcome_email_outbox(dedupe_key,auth_user_id,email_lower,username_display) VALUES($1,$2,$3,$4) ON CONFLICT(dedupe_key) DO NOTHING',[o.dedupeKey,o.userId,o.email,o.username]);}
}
module.exports={MemoryStore,PgStore};
