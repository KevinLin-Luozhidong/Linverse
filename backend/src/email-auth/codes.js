// 验证码核心：五用途隔离、6 位、10 分钟、错 5 次作废、新码废旧码、核销一次性、只存 HMAC。
const crypto=require('crypto');
const PURPOSES=['registration','login','recovery','old_email','new_email'];
const TTL_MS=10*60*1000, MAX_ATTEMPTS=5;
class CodeError extends Error{constructor(code){super(code);this.code=code;}}
class CodeService{
  constructor({store,secret,now=()=>Date.now(),randomInt=crypto.randomInt}){this.store=store;this.secret=secret;this.now=now;this.randomInt=randomInt;}
  hmac(email,purpose,code){return crypto.createHmac('sha256',this.secret).update(`${email}|${purpose}|${code}`).digest('hex');}
  // 发码限流：同邮箱 60s 一封、每小时 5、每天 15（全用途合计）；同 IP 每小时 60。
  async checkSendLimit(email,ip){
    const now=this.now();
    if(now-(await this.store.lastSendAt(email))<60*1000) throw new CodeError('throttled');
    const day=await this.store.sendsFor(email,null,now-24*3600*1000);
    if(day.filter(s=>s.ts>=now-3600*1000).length>=5) throw new CodeError('throttled');
    if(day.length>=15) throw new CodeError('throttled');
    if(ip){const ipSends=await this.store.sendsFor(null,ip,now-3600*1000);if(ipSends.length>=60)throw new CodeError('throttled');}
  }
  async issue(email,purpose,ip){
    if(!PURPOSES.includes(purpose)) throw new CodeError('invalid_purpose');
    await this.checkSendLimit(email,ip);
    const code=String(this.randomInt(0,1000000)).padStart(6,'0');
    // 新码废旧码：同邮箱同用途只保留最新一条（覆盖）
    await this.store.putChallenge({email,purpose,hmac:this.hmac(email,purpose,code),expiresAt:this.now()+TTL_MS,attempts:0,consumedAt:null});
    await this.store.recordSend(email,ip||'',this.now());
    return code;
  }
  async verify(email,purpose,code){
    const c=await this.store.getChallenge(email,purpose);
    const fail=async()=>{ if(c){c.attempts=(c.attempts||0)+1; if(c.attempts>=MAX_ATTEMPTS)c.consumedAt=this.now(); await this.store.putChallenge(c);} throw new CodeError('code'); };
    if(!c||c.consumedAt) throw new CodeError('code');
    if(this.now()>c.expiresAt) throw new CodeError('expired');
    const given=Buffer.from(this.hmac(email,purpose,String(code||'')));
    const stored=Buffer.from(c.hmac||'');
    if(given.length!==stored.length||!crypto.timingSafeEqual(given,stored)) await fail();
    c.consumedAt=this.now(); await this.store.putChallenge(c); // 核销一次性
    return true;
  }
}
module.exports={CodeService,CodeError,PURPOSES,TTL_MS};
