// 邮箱账号业务层（依赖注入：store/mailer/auth/时钟，全部可测）。
// 注册设计：startRegistration 用 Supabase admin 建未确认用户（密码直接交 Supabase，
// 业务库不存第二份、不暂存明文）；验码后确认邮箱并发短期 verification 凭证；
// finishRegistration 设用户名→自动登录→欢迎信（失败进 outbox 重试，不使账号失效）。
const crypto=require('crypto');
const {normalizeEmail,validEmail,usernameError,passwordError}=require('./rules');
const {templates}=require('./mailer');
const GENERIC_SENT={message:'如符合条件，验证码已发送。'};
class AuthError extends Error{constructor(code,message){super(message||code);this.code=code;}}
const DAY=24*3600*1000;
class EmailAuthService{
  constructor({store,mailer,auth,codes,secret,now=()=>Date.now()}){
    Object.assign(this,{store,mailer,auth,codes,secret,now});
  }
  async sendCodeMail(email,purpose,ip){
    const code=await this.codes.issue(email,purpose,ip);
    await this.mailer.send({to:email,kind:'code',...templates.code({code,purpose})});
  }
  signVerification(payload){
    const body=Buffer.from(JSON.stringify({...payload,exp:this.now()+10*60*1000})).toString('base64url');
    const sig=crypto.createHmac('sha256',this.secret).update(body).digest('base64url');
    return `${body}.${sig}`;
  }
  readVerification(token){
    const [body,sig]=String(token||'').split('.');
    if(!body||!sig) throw new AuthError('expired','验证已过期，请重新验证。');
    const expect=crypto.createHmac('sha256',this.secret).update(body).digest('base64url');
    const a=Buffer.from(sig),b=Buffer.from(expect);
    if(a.length!==b.length||!crypto.timingSafeEqual(a,b)) throw new AuthError('expired','验证已过期，请重新验证。');
    const p=JSON.parse(Buffer.from(body,'base64url').toString());
    if(this.now()>p.exp||p.purpose!=='registration_verified') throw new AuthError('expired','验证已过期，请重新验证。');
    return p;
  }
  async issueSession(userId,remember,store=this.store){
    const token=crypto.randomBytes(32).toString('hex');
    const hash=crypto.createHash('sha256').update(token).digest('hex');
    const now=this.now();
    await store.putSession(hash,{userId,remember:!!remember,createdAt:now,lastSeenAt:now,
      expiresAt:now+(remember?30*DAY:DAY)}); // 不记住=1 天上限；闲置 7 天在 currentAccount 判
    return token;
  }
  async accountOf(userId){
    const [p,u]=await Promise.all([this.store.getProfile(userId),this.store.getUsernameByUser(userId)]);
    if(!p) return null;
    return {userId,username:u?u.display:'',email:p.email,nickname:p.nickname||null};
  }
  // ---- 注册 ----
  async requireSignup(){
    if(!await this.store.signupAllowed()) throw new AuthError('signup_closed','站长暂未开放新账号注册');
  }
  async startRegistration({email,password,ip}){
    await this.requireSignup();
    email=normalizeEmail(email);
    if(!validEmail(email)) throw new AuthError('invalid_email','请输入正确的邮箱地址。');
    const pe=passwordError(password); if(pe) throw new AuthError(pe,'密码不符合要求（至少 8 位、不能太常见）。');
    const existing=await this.store.getProfileByEmail(email);
    if(existing?.confirmed&&await this.store.getUsernameByUser(existing.userId)) return GENERIC_SENT;
    let userId=existing?.userId;
    if(!userId){
      try{ userId=(await this.auth.createUser(email,crypto.randomBytes(32).toString('hex'))).id; }
      catch(e){ if(e.status===422) return GENERIC_SENT; throw e; } // Supabase 已有该邮箱同样防枚举
      await this.store.putProfile({userId,email,nickname:null,confirmed:false});
    }
    await this.sendCodeMail(email,'registration',ip);
    return GENERIC_SENT;
  }
  async resendRegistrationCode({email,ip}){
    await this.requireSignup();
    email=normalizeEmail(email);
    const p=validEmail(email)?await this.store.getProfileByEmail(email):null;
    if(p&&(!p.confirmed||!await this.store.getUsernameByUser(p.userId))) await this.sendCodeMail(email,'registration',ip);
    return GENERIC_SENT;
  }
  async verifyRegistration({email,code,password}){
    await this.requireSignup();
    email=normalizeEmail(email);
    const pe=passwordError(password); if(pe) throw new AuthError(pe,'密码不符合要求（至少 8 位、不能太常见）。');
    await this.codes.verify(email,'registration',code);
    const p=await this.store.getProfileByEmail(email);
    if(!p) throw new AuthError('code','验证码错误或已过期，请重新输入。');
    await this.store.withProfile(p.userId,async(store,current)=>{
      if(!current||current.email!==email||await store.getUsernameByUser(p.userId)) throw new AuthError('code','验证码错误或已过期，请重新输入。');
      await this.auth.updatePassword(p.userId,String(password));
      await this.auth.confirmUser(p.userId);
      await store.deleteSessionsForUser(p.userId);
    });
    return {verification:this.signVerification({purpose:'registration_verified',email,userId:p.userId})};
  }
  async finishRegistration({verification,username,nickname,meta}){
    await this.requireSignup();
    const v=this.readVerification(verification);
    const ue=usernameError(username);
    if(ue) throw new AuthError(ue,ue==='reserved_username'?'这是保留名称，请换一个。':'请输入 4–20 位用户名，以字母开头，只用英文字母、数字或下划线。');
    const lower=String(username).toLowerCase();
    const sessionToken=await this.store.withProfile(v.userId,async(store,profile)=>{
      if(!profile||profile.email!==v.email||this.now()>=v.exp||await store.getUsernameByUser(v.userId))
        throw new AuthError('expired','验证已过期，请重新验证。');
      if(await store.protectedName(lower,this.now())||!await store.putUsername({lower,display:String(username),userId:v.userId,changedAt:this.now()}))
        throw new AuthError('username_taken','这个用户名已被使用，请换一个。');
      await store.putProfile({...profile,confirmed:true,nickname:nickname?String(nickname).slice(0,40):null});
      return this.issueSession(v.userId,true,store);
    });
    // 欢迎信：失败不使账号失效，进 outbox 受控重试+去重
    try{ await this.mailer.send({to:v.email,kind:'welcome',...templates.welcome({username:String(username),email:v.email,registeredAt:this.now(),meta:meta||{}})}); }
    catch{ await this.store.addOutbox({dedupeKey:`welcome:${v.userId}`,userId:v.userId,email:v.email,username:String(username)}); }
    return {account:await this.accountOf(v.userId),sessionToken,message:'注册成功',requiresLogin:false};
  }
  // ---- 三种登录 ----
  async loginWithPassword({identifier,password,remember,ip}){
    const id=String(identifier||'').trim();
    let email=null,userId=null;
    if(id.includes('@')){ email=normalizeEmail(id); const p=await this.store.getProfileByEmail(email); if(p?.confirmed) userId=p.userId; }
    else{ const u=await this.store.getUsername(id.toLowerCase()); if(u){userId=u.userId;email=(await this.store.getProfile(userId))?.email;} }
    const accountKey=`login:${userId||id.toLowerCase()}:${ip||''}`;
    if(await this.store.loginFailsSince(accountKey,this.now()-15*60*1000)>=5)
      throw new AuthError('throttled','操作太频繁，请稍后再试。'); // 事前限流，超限密码对也拒
    if(!email||!userId){
      crypto.createHmac('sha256',this.secret).update(id).digest(); // 等价耗时，不泄露存在性
      await this.store.recordLoginFail(accountKey,this.now());
      throw new AuthError('credentials','账号或密码错误。');
    }
    try{ await this.auth.signIn(email,String(password||''),ip); }
    catch{ await this.store.recordLoginFail(accountKey,this.now()); throw new AuthError('credentials','账号或密码错误。'); }
    await this.store.clearLoginFails(accountKey);
    return {account:await this.accountOf(userId),sessionToken:await this.issueSession(userId,remember)};
  }
  async sendLoginCode({email,ip}){
    email=normalizeEmail(email);
    const p=validEmail(email)?await this.store.getProfileByEmail(email):null;
    if(p&&p.confirmed) await this.sendCodeMail(email,'login',ip); // 不存在不发、不自动注册，文案一致
    return GENERIC_SENT;
  }
  async loginWithCode({email,code,remember}){
    email=normalizeEmail(email);
    await this.codes.verify(email,'login',code);
    const p=await this.store.getProfileByEmail(email);
    if(!p||!p.confirmed) throw new AuthError('code','验证码错误或已过期，请重新输入。');
    return {account:await this.accountOf(p.userId),sessionToken:await this.issueSession(p.userId,remember)};
  }
  // ---- 找回 ----
  async sendRecoveryCode({email,ip}){
    email=normalizeEmail(email);
    const p=validEmail(email)?await this.store.getProfileByEmail(email):null;
    if(p&&p.confirmed) await this.sendCodeMail(email,'recovery',ip);
    return GENERIC_SENT;
  }
  async resetPassword({email,code,password}){
    email=normalizeEmail(email);
    const pe=passwordError(password); if(pe) throw new AuthError(pe,'密码不符合要求（至少 8 位、不能太常见）。');
    await this.codes.verify(email,'recovery',code);
    const p=await this.store.getProfileByEmail(email);
    if(!p) throw new AuthError('code','验证码错误或已过期，请重新输入。');
    await this.auth.updatePassword(p.userId,String(password));
    await this.store.putProfile({...p,recoveredAt:this.now()});
    await this.store.deleteSessionsForUser(p.userId); // 全端退出，不发新会话，要求重新登录
    await this.notify(p,'密码已通过找回流程重置');
    return {message:'密码已重置，请重新登录。',requiresLogin:true};
  }
  async notify(profile,event){
    await this.store.addEvent({userId:profile.userId,event,ts:this.now()});
    try{ await this.mailer.send({to:profile.email,kind:'security',...templates.security({event,at:this.now(),email:profile.email})}); }catch{/* 通知失败不阻断主流程 */}
  }
  // ---- 会话内操作 ----
  async requireSession(token){
    const hash=crypto.createHash('sha256').update(String(token||'')).digest('hex');
    const s=await this.store.getSession(hash);
    if(!s||this.now()>s.expiresAt||this.now()-s.lastSeenAt>7*DAY) throw new AuthError('expired','验证已过期，请重新验证。');
    if(!await this.store.touchSession(hash,this.now())) throw new AuthError('expired','验证已过期，请重新验证。');
    return {hash,...s};
  }
  async currentAccount(token){ const s=await this.requireSession(token); return this.accountOf(s.userId); }
  async dataProfile(token,legacyId,legacyToken){
    const session=await this.requireSession(token);
    return this.store.withProfile(session.userId,async(store,profile)=>{
      if(!profile?.confirmed||!await store.getSession(session.hash)) throw new AuthError('expired','验证已过期，请重新验证。');
      const username=await store.getUsernameByUser(session.userId);
      if(!username) throw new AuthError('expired','验证已过期，请重新验证。');
      const legacyHash=legacyToken&&!legacyToken.startsWith('email:')&&/^\d+$/.test(legacyId)
        ?crypto.createHash('sha256').update(legacyToken).digest('hex'):null;
      const data=await store.bindDataProfile(session.userId,profile.nickname||username.display,legacyId,legacyHash);
      return {id:data.id,userId:session.userId};
    });
  }
  async logout(token,{allDevices}={}){
    const s=await this.requireSession(token);
    if(allDevices) await this.store.deleteSessionsForUser(s.userId); else await this.store.deleteSession(s.hash);
    return {message:'已退出登录',requiresLogin:true};
  }
  async reauth(userId,password,ip){
    const key=`reauth:${userId}:${ip||''}`;
    if(await this.store.loginFailsSince(key,this.now()-15*60*1000)>=5)
      throw new AuthError('throttled','操作太频繁，请稍后再试。');
    const p=await this.store.getProfile(userId);
    try{ await this.auth.signIn(p.email,String(password||''),ip); }
    catch{
      await this.store.recordLoginFail(key,this.now());
      throw new AuthError('credentials','账号或密码错误。');
    }
    await this.store.clearLoginFails(key);
    return p;
  }
  async changePassword(token,{password,newPassword,ip}){
    const s=await this.requireSession(token);
    const pe=passwordError(newPassword); if(pe) throw new AuthError(pe,'密码不符合要求（至少 8 位、不能太常见）。');
    const p=await this.reauth(s.userId,password,ip);
    await this.auth.updatePassword(s.userId,String(newPassword));
    await this.store.deleteSessionsForUser(s.userId);
    await this.notify(p,'密码已修改');
    return {message:'密码已修改，请重新登录。',requiresLogin:true};
  }
  async changeUsername(token,{password,username,ip}){
    const s=await this.requireSession(token);
    const ue=usernameError(username); if(ue) throw new AuthError(ue,'用户名不符合要求。');
    await this.reauth(s.userId,password,ip);
    const lower=String(username).toLowerCase();
    await this.store.withProfile(s.userId,async(store,profile)=>{
      const cur=await store.getUsernameByUser(s.userId);
      if(profile&&cur?.lower===lower) return;
      if(!profile||!cur||this.now()-cur.changedAt<30*DAY) throw new AuthError('restricted','用户名 30 天内只能修改一次。');
      if(await store.getUsername(lower)||await store.protectedName(lower,this.now())) throw new AuthError('username_taken','这个用户名已被使用，请换一个。');
      await store.addHistory({lower:cur.lower,userId:s.userId,protectedUntil:this.now()+90*DAY});
      await store.deleteUsername(cur.lower);
      if(!await store.putUsername({lower,display:String(username),userId:s.userId,changedAt:this.now()})) throw new AuthError('username_taken','这个用户名已被使用，请换一个。');
    });
    return {message:'用户名已修改',requiresLogin:false,account:await this.accountOf(s.userId)};
  }
  async sendOldEmailCode(token,{password,ip}){
    const s=await this.requireSession(token);
    const p=await this.reauth(s.userId,password,ip);
    await this.sendCodeMail(p.email,'old_email',ip);
    return GENERIC_SENT;
  }
  async sendNewEmailCode(token,{password,email,ip}){
    const s=await this.requireSession(token);
    await this.reauth(s.userId,password,ip);
    email=normalizeEmail(email);
    if(!validEmail(email)) throw new AuthError('invalid_email','请输入正确的邮箱地址。');
    if(await this.store.getProfileByEmail(email)) return GENERIC_SENT; // 防枚举：已被占用不发码
    await this.sendCodeMail(email,'new_email',ip);
    return GENERIC_SENT;
  }
  async changeEmail(token,{password,oldCode,email,newCode,ip}){
    const s=await this.requireSession(token);
    const p=await this.reauth(s.userId,password,ip);
    email=normalizeEmail(email);
    if(p.emailChangedAt&&this.now()-p.emailChangedAt<15*DAY) throw new AuthError('restricted','换绑邮箱 15 天内只能操作一次。');
    if(p.recoveredAt&&this.now()-p.recoveredAt<DAY) throw new AuthError('restricted','找回密码后 24 小时内不能换绑邮箱。');
    await this.codes.verify(p.email,'old_email',oldCode);
    await this.codes.verify(email,'new_email',newCode);
    await this.auth.updateEmail(s.userId,email);
    await this.store.putProfile({...p,email,emailChangedAt:this.now()});
    await this.store.deleteSessionsForUser(s.userId);
    await this.notify({...p,email},'绑定邮箱已更换');
    return {message:'邮箱已更换，请重新登录。',requiresLogin:true};
  }
}
module.exports={EmailAuthService,AuthError,GENERIC_SENT};
