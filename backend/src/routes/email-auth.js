// 邮箱账号路由 /api/email-auth/*：默认关闭，未配置齐全一律 503 unavailable。
const express=require('express');
const {loadConfig}=require('../email-auth/config');
const {CodeService,CodeError}=require('../email-auth/codes');
const {EmailAuthService,AuthError}=require('../email-auth/service');
const {FakeMailer,ResendMailer,BrevoMailer}=require('../email-auth/mailer');
const {SupabaseAuth}=require('../email-auth/supabaseAuth');
const {PgStore}=require('../email-auth/store');
const {clientIp}=require('./site');
const {requestMeta}=require('../email-auth/requestMeta');

function buildService(env=process.env){
  const cfg=loadConfig(env);
  if(!cfg.enabled) return null;
  const {pool}=require('../db');
  return new EmailAuthService({
    store:new PgStore(pool),
    mailer:cfg.mailer==='fake'?new FakeMailer():cfg.mailer==='resend'?new ResendMailer({apiKey:cfg.resendApiKey,from:cfg.emailFrom}):new BrevoMailer({apiKey:cfg.brevoApiKey,from:cfg.emailFrom}),
    auth:new SupabaseAuth({url:cfg.supabaseUrl,serviceKey:cfg.supabaseServiceKey}),
    codes:null,secret:cfg.hmacSecret,
  });
}
const STATUS={signup_closed:403,unavailable:503,credentials:401,code:400,expired:400,username_taken:409,throttled:429,restricted:403,
  invalid_email:400,invalid_username:400,reserved_username:400,password_too_short:400,password_too_long:400,password_too_weak:400};
function makeRouter(serviceFactory=buildService){
  const router=express.Router();
  let cached;
  const svc=()=>{ if(cached===undefined){ cached=serviceFactory();
    if(cached&&!cached.codes) cached.codes=new CodeService({store:cached.store,secret:cached.secret,now:cached.now}); } return cached; };
  const h=(fn)=>async(req,res)=>{
    const s=svc();
    if(!s) return res.status(503).json({error:'unavailable',message:'账号服务尚未接入。'});
    try{ res.json(await fn(s,req)); }
    catch(e){
      if(e instanceof CodeError&&e.code==='expired') return res.status(400).json({error:'code',message:'验证码错误或已过期，请重新输入。'});
      if(e instanceof AuthError||e.code) return res.status(STATUS[e.code]||400).json({error:e.code,message:e.message});
      console.error('[email-auth]',e.message);
      return res.status(500).json({error:'unknown',message:'暂时无法完成，请稍后再试。'});
    }
  };
  const ip=(req)=>clientIp(req);
  const token=(req)=>String(req.headers['x-session-token']||'');
  router.get('/me',h((s,req)=>s.currentAccount(token(req)).then(account=>({account}))));
  router.post('/data-profile',h((s,req)=>s.dataProfile(token(req),req.headers['x-profile-id'],req.headers['x-profile-token'])));
  router.post('/login/password',h((s,req)=>s.loginWithPassword({...req.body,ip:ip(req)})));
  router.post('/login/code/send',h((s,req)=>s.sendLoginCode({...req.body,ip:ip(req)})));
  router.post('/login/code',h((s,req)=>s.loginWithCode(req.body)));
  router.post('/register/start',h((s,req)=>s.startRegistration({...req.body,ip:ip(req)})));
  router.post('/register/resend',h((s,req)=>s.resendRegistrationCode({...req.body,ip:ip(req)})));
  router.post('/register/verify',h((s,req)=>s.verifyRegistration(req.body)));
  router.post('/register/finish',h((s,req)=>s.finishRegistration({...req.body,meta:requestMeta(req,ip(req))})));
  router.post('/recovery/send',h((s,req)=>s.sendRecoveryCode({...req.body,ip:ip(req)})));
  router.post('/recovery/reset',h((s,req)=>s.resetPassword(req.body)));
  router.post('/change-password',h((s,req)=>s.changePassword(token(req),{...req.body,ip:ip(req)})));
  router.post('/change-username',h((s,req)=>s.changeUsername(token(req),{...req.body,ip:ip(req)})));
  router.post('/change-email/old-code',h((s,req)=>s.sendOldEmailCode(token(req),{...req.body,ip:ip(req)})));
  router.post('/change-email/new-code',h((s,req)=>s.sendNewEmailCode(token(req),{...req.body,ip:ip(req)})));
  router.post('/change-email',h((s,req)=>s.changeEmail(token(req),{...req.body,ip:ip(req)})));
  router.post('/logout',h((s,req)=>s.logout(token(req),{allDevices:!!req.body?.allDevices})));
  return router;
}
module.exports={makeRouter,buildService,router:makeRouter()};
