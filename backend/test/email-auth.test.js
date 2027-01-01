// 邮箱账号后端单测：假 Supabase + 假邮件 + 内存存储，不发真邮件、不碰生产。
const test=require('node:test');const assert=require('node:assert');
const {MemoryStore}=require('../src/email-auth/store');
const {CodeService,PURPOSES}=require('../src/email-auth/codes');
const {FakeMailer,BrevoMailer,parseFrom,templates,loginMethods}=require('../src/email-auth/mailer');
const {EmailAuthService}=require('../src/email-auth/service');
const {usernameError,passwordError}=require('../src/email-auth/rules');
const {loadConfig}=require('../src/email-auth/config');
const {makeRouter}=require('../src/routes/email-auth');
const express=require('express');

class FakeAuth{
  constructor(){this.users=new Map();this.seq=0;}
  async createUser(email,password){
    for(const u of this.users.values()) if(u.email===email){const e=new Error('exists');e.status=422;throw e;}
    const id=`uuid-${++this.seq}`;this.users.set(id,{id,email,password,confirmed:false});return{id,email};
  }
  async confirmUser(id){this.users.get(id).confirmed=true;}
  async signIn(email,password){
    for(const u of this.users.values()) if(u.email===email&&u.password===password&&u.confirmed) return{id:u.id,email};
    const e=new Error('bad');e.status=400;throw e;
  }
  async updatePassword(id,p){this.users.get(id).password=p;}
  async updateEmail(id,email){this.users.get(id).email=email;}
}
function setup(){
  let now=1_700_000_000_000;
  const store=new MemoryStore(),mailer=new FakeMailer(),auth=new FakeAuth();
  const secret='test-secret-test-secret-test-secret-32';
  const codes=new CodeService({store,secret,now:()=>now});
  const svc=new EmailAuthService({store,mailer,auth,codes,secret,now:()=>now});
  return {store,mailer,auth,codes,svc,advance:ms=>now+=ms,now:()=>now};
}
const codeOf=(mailer,i=-1)=>mailer.sent.at(i).text.match(/\d{6}/)[0];
async function registered(s,email='a@example.com',username='Alice_1'){
  await s.svc.startRegistration({email,password:'correct horse 9',ip:'1.1.1.1'});
  const {verification}=await s.svc.verifyRegistration({email,code:codeOf(s.mailer),password:'correct horse 9'});
  return s.svc.finishRegistration({verification,username,nickname:'小明'});
}

test('默认关闭：配置缺项即 unavailable',()=>{
  assert.equal(loadConfig({}).enabled,false);
  assert.equal(loadConfig({EMAIL_AUTH_ENABLED:'1'}).enabled,false);
  assert.equal(loadConfig({EMAIL_AUTH_ENABLED:'1',SUPABASE_URL:'https://x',SUPABASE_SERVICE_ROLE_KEY:'k',
    EMAIL_AUTH_HMAC_SECRET:'x'.repeat(32),BREVO_API_KEY:'r',EMAIL_FROM:'a@b.c'}).enabled,true);
  assert.equal(loadConfig({EMAIL_AUTH_ENABLED:'1',SUPABASE_URL:'https://x',SUPABASE_SERVICE_ROLE_KEY:'k',
    EMAIL_AUTH_HMAC_SECRET:'x'.repeat(32),EMAIL_AUTH_MAILER:'fake',NODE_ENV:'production'}).enabled,false);
});
test('默认关闭时路由 503 unavailable',async()=>{
  const app=express();app.use(express.json());app.use('/api/email-auth',makeRouter(()=>null));
  const srv=app.listen(0);const port=srv.address().port;
  const r=await fetch(`http://127.0.0.1:${port}/api/email-auth/login/password`,{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'});
  assert.equal(r.status,503);assert.equal((await r.json()).error,'unavailable');srv.close();
});
test('用户名/密码规则',()=>{
  assert.ok(usernameError('abc'));assert.ok(usernameError('1abcd'));assert.ok(usernameError('a bcd'));
  assert.ok(usernameError('Admin'));assert.ok(usernameError('linverse'));assert.equal(usernameError('Alice_1'),null);
  assert.ok(passwordError('short'));assert.ok(passwordError('password123'));assert.ok(passwordError('aaaaaaaa'));
  assert.equal(passwordError('correct horse 9'),null);
});
test('五用途隔离：跨用途必败',async()=>{
  const s=setup();
  for(const p of PURPOSES){
    const code=await s.codes.issue('a@example.com',p,'1.1.1.1');
    for(const q of PURPOSES) if(q!==p) await assert.rejects(s.codes.verify('a@example.com',q,code));
    s.advance(61*1000);
    await s.codes.verify('a@example.com',p,code);
    await assert.rejects(s.codes.verify('a@example.com',p,code)); // 核销一次性
    s.advance(61*1000);
  }
});
test('过期/错5次作废/新码废旧码',async()=>{
  const s=setup();
  const c1=await s.codes.issue('a@example.com','login','1.1.1.1');
  s.advance(10*60*1000+1);
  await assert.rejects(s.codes.verify('a@example.com','login',c1),e=>e.code==='expired');
  const c2=await s.codes.issue('a@example.com','login','1.1.1.1');
  for(let i=0;i<5;i++) await assert.rejects(s.codes.verify('a@example.com','login','000000'===c2?'111111':'000000'));
  await assert.rejects(s.codes.verify('a@example.com','login',c2));
  s.advance(61*1000);
  const c3=await s.codes.issue('a@example.com','login','1.1.1.1');
  s.advance(61*1000);
  const c4=await s.codes.issue('a@example.com','login','1.1.1.1');
  if(c3!==c4) await assert.rejects(s.codes.verify('a@example.com','login',c3));
  await s.codes.verify('a@example.com','login',c4);
});
test('限流：60秒/每小时5/每天15/IP每小时60',async()=>{
  const s=setup();
  await s.codes.issue('a@example.com','login','1.1.1.1');
  await assert.rejects(s.codes.issue('a@example.com','login','1.1.1.1'),e=>e.code==='throttled');
  for(let i=0;i<4;i++){s.advance(61*1000);await s.codes.issue('a@example.com','login','1.1.1.1');}
  s.advance(61*1000);
  await assert.rejects(s.codes.issue('a@example.com','login','1.1.1.1'),e=>e.code==='throttled'); // 每小时 5
  const s2=setup();
  for(let i=0;i<60;i++) await s2.codes.issue(`u${i}@example.com`,'login','9.9.9.9');
  await assert.rejects(s2.codes.issue('u60@example.com','login','9.9.9.9'),e=>e.code==='throttled');
  const s3=setup();
  for(let d=0;d<15;d++){await s3.codes.issue('a@example.com','login','1.1.1.1');s3.advance(3600*1000+1000);
    if(d%5===4)s3.advance(0);} // 每小时 1 封，15 小时内 15 封
  // 回拨到 24h 窗口内再发应被每天 15 拦（当前已过 15h，仍在窗口内）
  await assert.rejects(s3.codes.issue('a@example.com','login','1.1.1.1'),e=>e.code==='throttled');
});
test('注册全流程+欢迎信+三种登录',async()=>{
  const s=setup();
  const r=await registered(s);
  assert.equal(r.account.username,'Alice_1');assert.ok(r.sessionToken);
  assert.ok(s.mailer.sent.some(m=>m.kind==='welcome'&&m.text.includes('Alice_1')));
  const byName=await s.svc.loginWithPassword({identifier:'alice_1',password:'correct horse 9',remember:true,ip:'1.1.1.1'});
  assert.equal(byName.account.email,'a@example.com'); // 用户名大小写不敏感
  const byEmail=await s.svc.loginWithPassword({identifier:'A@Example.com',password:'correct horse 9',remember:false,ip:'1.1.1.1'});
  assert.ok(byEmail.sessionToken);
  s.advance(61*1000);
  await s.svc.sendLoginCode({email:'a@example.com',ip:'1.1.1.1'});
  const byCode=await s.svc.loginWithCode({email:'a@example.com',code:codeOf(s.mailer),remember:true});
  assert.equal(byCode.account.username,'Alice_1');
  assert.equal((await s.svc.currentAccount(byCode.sessionToken)).username,'Alice_1');
});
test('防枚举：已注册/未注册发码与登录失败文案一致',async()=>{
  const s=setup();await registered(s);s.advance(61*1000);
  const before=s.mailer.sent.length;
  const a=await s.svc.sendLoginCode({email:'a@example.com',ip:'1.1.1.1'});
  const b=await s.svc.sendLoginCode({email:'nobody@example.com',ip:'1.1.1.1'});
  assert.deepEqual(a,b);assert.equal(s.mailer.sent.length,before+1); // 只真发已注册的
  const c=await s.svc.startRegistration({email:'a@example.com',password:'another pass 9',ip:'1.1.1.1'});
  assert.deepEqual(c,a);
  await assert.rejects(s.svc.loginWithPassword({identifier:'nobody@example.com',password:'x',ip:'2.2.2.2'}),
    e=>e.code==='credentials'&&e.message==='账号或密码错误。');
  await assert.rejects(s.svc.loginWithPassword({identifier:'a@example.com',password:'wrong pass',ip:'2.2.2.2'}),
    e=>e.code==='credentials'&&e.message==='账号或密码错误。');
});
test('注册关闭统一拒绝，验邮只启用本次提交的密码',async()=>{
  const s=setup(),email='owner@example.com',password='new password 99';
  await s.svc.startRegistration({email,password:'old password 88'});
  s.store.allowSignup=false;
  for(const address of [email,'new@example.com']){
    await assert.rejects(s.svc.startRegistration({email:address,password}),{code:'signup_closed',message:'站长暂未开放新账号注册'});
  }
  assert.equal(s.mailer.sent.length,1);
  s.store.allowSignup=true;
  s.advance(61000);
  await s.svc.startRegistration({email,password});
  const {verification}=await s.svc.verifyRegistration({email,code:codeOf(s.mailer),password});
  await s.svc.finishRegistration({verification,username:'Owner_1'});
  await assert.rejects(s.svc.loginWithPassword({identifier:email,password:'old password 88'}),{code:'credentials'});
  assert.ok((await s.svc.loginWithPassword({identifier:email,password})).sessionToken);
});
test('同一验邮凭证并发提交只完成一次，不能重复改名或发会话',async()=>{
  const s=setup(),email='a@example.com',password='correct horse 9';
  await s.svc.startRegistration({email,password});
  const verify=()=>s.svc.verifyRegistration({email,code:codeOf(s.mailer),password});
  const attempts=await Promise.allSettled([verify(),verify()]);
  assert.equal(attempts.filter(result=>result.status==='fulfilled').length,1);
  const {verification}=attempts.find(result=>result.status==='fulfilled').value;
  const results=await Promise.allSettled(['First1','Other2'].map(username=>s.svc.finishRegistration({verification,username})));
  assert.equal(results.filter(result=>result.status==='fulfilled').length,1);
  await assert.rejects(s.svc.finishRegistration({verification,username:'Third3'}),{code:'expired'});
  assert.equal(s.store.sessions.size,1);
  assert.equal(s.mailer.sent.filter(mail=>mail.kind==='welcome').length,1);
});
test('用户名冲突/大小写唯一',async()=>{
  const s=setup();await registered(s);s.advance(61*1000);
  await s.svc.startRegistration({email:'b@example.com',password:'correct horse 9',ip:'1.1.1.1'});
  const {verification}=await s.svc.verifyRegistration({email:'b@example.com',code:codeOf(s.mailer),password:'correct horse 9'});
  await assert.rejects(s.svc.finishRegistration({verification,username:'ALICE_1'}),e=>e.code==='username_taken');
  const ok=await s.svc.finishRegistration({verification,username:'Bob_2'}); // 冲突只重选名，不重收码
  assert.equal(ok.account.username,'Bob_2');
});
test('旧数据凭证仅迁移一次，换账号隔离，重新登录仍取回原数据',async()=>{
  const s=setup();
  const first=await registered(s);
  const second=await registered(s,'b@example.com','Bob_2');
  const hash=require('node:crypto').createHash('sha256').update('original').digest('hex');
  s.store.dataProfiles.set(7,{id:7,hash});
  const migrated=await s.svc.dataProfile(first.sessionToken,'7','original');
  assert.deepEqual(migrated,{id:7,userId:first.account.userId});
  assert.notEqual((await s.svc.dataProfile(second.sessionToken,'7','original')).id,7);
  await s.svc.logout(first.sessionToken);
  await assert.rejects(s.svc.dataProfile(first.sessionToken),{code:'expired'});
  const again=await s.svc.loginWithPassword({identifier:'Alice_1',password:'correct horse 9'});
  assert.deepEqual(await s.svc.dataProfile(again.sessionToken),migrated);
  await s.svc.changePassword(again.sessionToken,{password:'correct horse 9',newPassword:'another pass 9'});
  await assert.rejects(s.svc.dataProfile(again.sessionToken),{code:'expired'});
});
test('并发改名只允许一人成功，冲突者旧名不丢，成功者受 30 天限制',async()=>{
  const s=setup(),password='correct horse 9';
  await registered(s);
  await registered(s,'b@example.com','Bob_2');
  s.advance(31*86400000);
  const accounts=await Promise.all(['Alice_1','Bob_2'].map(identifier=>s.svc.loginWithPassword({identifier,password})));
  const results=await Promise.allSettled(accounts.map(({sessionToken})=>s.svc.changeUsername(sessionToken,{username:'New_Name',password})));
  const winner=results.findIndex(result=>result.status==='fulfilled');
  assert.notEqual(winner,-1);
  assert.equal(results[1-winner].reason.code,'username_taken');
  assert.equal((await s.store.getUsername('new_name')).userId,accounts[winner].account.userId);
  assert.equal((await s.svc.currentAccount(accounts[1-winner].sessionToken)).username,accounts[1-winner].account.username);
  await assert.rejects(s.svc.changeUsername(accounts[winner].sessionToken,{username:'Next_Name',password}),{code:'restricted'});
});
test('找回重置后无会话、全端退出',async()=>{
  const s=setup();const r=await registered(s);s.advance(61*1000);
  await s.svc.sendRecoveryCode({email:'a@example.com',ip:'1.1.1.1'});
  const res=await s.svc.resetPassword({email:'a@example.com',code:codeOf(s.mailer),password:'new password 9'});
  assert.equal(res.requiresLogin,true);assert.equal(res.sessionToken,undefined);
  await assert.rejects(s.svc.currentAccount(r.sessionToken));
  await assert.rejects(s.svc.loginWithPassword({identifier:'a@example.com',password:'correct horse 9',ip:'1.1.1.1'}));
  assert.ok((await s.svc.loginWithPassword({identifier:'a@example.com',password:'new password 9',ip:'1.1.1.1'})).sessionToken);
});
test('登录限流：失败5次锁定，密码对也拒',async()=>{
  const s=setup();await registered(s);
  for(let i=0;i<5;i++) await assert.rejects(s.svc.loginWithPassword({identifier:'a@example.com',password:'wrong',ip:'3.3.3.3'}));
  await assert.rejects(s.svc.loginWithPassword({identifier:'a@example.com',password:'correct horse 9',ip:'3.3.3.3'}),
    e=>e.code==='throttled');
});

test('Brevo 发送器：api-key 头 + sender 解析 + 失败抛错',async()=>{
  assert.deepEqual(parseFrom('Linverse <no-reply@mail.linverse.us.ci>'),
    {name:'Linverse',email:'no-reply@mail.linverse.us.ci'});
  let seen;
  const m=new BrevoMailer({apiKey:'test-key',from:'Linverse <no-reply@mail.linverse.us.ci>',
    fetchImpl:async(url,opts)=>{seen={url,opts};return{ok:true,json:async()=>({messageId:'x'})};}});
  assert.deepEqual(await m.send({to:'a@example.com',subject:'s',html:'<p>h</p>',text:'t'}),{messageId:'x'});
  assert.equal(seen.url,'https://api.brevo.com/v3/smtp/email');
  assert.equal(seen.opts.headers['api-key'],'test-key');
  const body=JSON.parse(seen.opts.body);
  assert.deepEqual(body.sender,{name:'Linverse',email:'no-reply@mail.linverse.us.ci'});
  assert.deepEqual(body.to,[{email:'a@example.com'}]);
  assert.equal(body.htmlContent,'<p>h</p>');assert.equal(body.textContent,'t');
  const bad=new BrevoMailer({apiKey:'k',from:'a@b.c',fetchImpl:async()=>({ok:false,status:401})});
  await assert.rejects(bad.send({to:'a@example.com',subject:'s',html:'h',text:'t'}),/brevo_failed_401/);
});
test('config：默认 Brevo，缺 BREVO_API_KEY 不启用',()=>{
  const base={EMAIL_AUTH_ENABLED:'1',SUPABASE_URL:'https://x.supabase.co',
    SUPABASE_SERVICE_ROLE_KEY:'k',EMAIL_AUTH_HMAC_SECRET:'x'.repeat(32),
    EMAIL_FROM:'Linverse <no-reply@mail.linverse.us.ci>'};
  assert.equal(loadConfig(base).enabled,false);
  assert.ok(loadConfig(base).missing.includes('BREVO_API_KEY'));
  const ok=loadConfig({...base,BREVO_API_KEY:'k'});
  assert.equal(ok.mailer,'brevo');assert.equal(ok.enabled,true);
});

test('安全通知包含事件、北京时间、账号邮箱与非本人操作指引',()=>{
  for(const event of ['密码已修改','密码已通过找回流程重置','绑定邮箱已更换']){
    const message=templates.security({event,at:Date.UTC(2026,11,31,18,5),email:'alice@example.com'});
    assert.equal(message.subject,`Linverse 账号安全通知：${event}`);
    for(const content of [message.html,message.text]){
      for(const value of [event,'2027年1月1日','02:05','Asia/Shanghai','alice@example.com','是你本人操作？','不用做任何事','如果不是你本人操作','找回密码','管理账号安全','#/recover','重置密码']) assert.ok(content.includes(value),value);
      assert.ok(!content.includes('你的账号不会有任何变化'));
      assert.ok(!content.includes('验证码 10 分钟后自动失效'));
    }
  }
});
test('安全通知兼容只有事件的旧调用',()=>{
  let message;
  assert.doesNotThrow(()=>{message=templates.security({event:'密码已修改'});});
  for(const content of [message.html,message.text]){
    assert.ok(content.includes('密码已修改')&&content.includes('未提供时间'));
    assert.ok(!content.includes('账号邮箱')&&!content.includes('undefined')&&!content.includes('null'));
  }
});
test('安全通知转义动态事件和邮箱',()=>{
  const event='<script>alert("x" & \'y\')</script>',email='<img src=x onerror="alert(1)">@example.com';
  const message=templates.security({event,email,at:0});
  for(const content of [message.subject,message.html,message.text]){
    assert.ok(!content.includes(event)&&!content.includes('<script>'));
    assert.ok(content.includes('&lt;script&gt;alert(&quot;x&quot; &amp; &#39;y&#39;)&lt;/script&gt;'));
  }
  for(const content of [message.html,message.text]){
    assert.ok(!content.includes('<img src=x'));
    assert.ok(content.includes('&lt;img src=x onerror=&quot;alert(1)&quot;&gt;'));
    assert.ok(content.includes('1970年1月1日')&&content.includes('08:00'));
  }
});
test('notify 将服务时钟与账号邮箱传入安全通知模板',async()=>{
  const s=setup();
  s.advance(123000);
  await s.svc.notify({userId:'uuid-1',email:'alice@example.com'},'密码已修改');
  assert.deepEqual(s.mailer.sent.at(-1),{to:'alice@example.com',kind:'security',
    ...templates.security({event:'密码已修改',at:s.now(),email:'alice@example.com'})});
});

test('欢迎信登录方式自适应实际可用方式',()=>{
  assert.deepEqual(loginMethods({email:'a@b.c'}).map(m=>m.name),['密码登录','验证码登录']);
  assert.deepEqual(loginMethods({}).map(m=>m.name),['密码登录']);
  assert.deepEqual(loginMethods({email:'a@b.c',hasPassword:false}).map(m=>m.name),['验证码登录']);
  const both=templates.welcome({username:'alice_1',email:'a@b.c',registeredAt:0});
  assert.ok(both.html.includes('两种方式登录')&&both.text.includes('· 密码登录')&&both.text.includes('· 验证码登录'));
  const codeOnly=templates.welcome({username:'alice_1',email:'a@b.c',registeredAt:0,hasPassword:false});
  assert.ok(codeOnly.html.includes('一种方式登录')&&!codeOnly.text.includes('密码登录')&&!codeOnly.text.includes('密码：已设置'));
});

test('欢迎信带真实注册 IP/位置/设备/时间，无数据整行不显示',()=>{
  const {requestMeta}=require('../src/email-auth/requestMeta');
  const meta=requestMeta({headers:{'x-vercel-ip-country':'CN','x-vercel-ip-country-region':'Guangdong','x-vercel-ip-city':'Shantou',
    'user-agent':'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1'}},'203.0.113.9');
  assert.deepEqual(meta,{ip:'203.0.113.9',location:'中国 · Guangdong · Shantou',device:'iPhone · Safari'});
  const w=templates.welcome({username:'alice_1',email:'a@b.c',registeredAt:Date.UTC(2026,11,30,5,1),meta});
  for(const k of ['注册时间','IP 地址','203.0.113.9','位置（估算）','中国 · Guangdong · Shantou','设备','iPhone · Safari','位置根据 IP 估算']) assert.ok(w.html.includes(k)&&w.text.includes(k.replace('位置根据 IP 估算','根据 IP 估算')),k);
  const bare=templates.welcome({username:'alice_1',email:'a@b.c',registeredAt:Date.UTC(2026,11,30,5,1)});
  assert.ok(!bare.html.includes('IP 地址')&&!bare.text.includes('位置（估算）')&&!bare.html.includes('>设备<'));
  assert.deepEqual(requestMeta({headers:{}},'unknown'),{ip:null,location:null,device:null});
});
