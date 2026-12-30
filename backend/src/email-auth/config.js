// 邮箱账号开关：默认关闭。EMAIL_AUTH_ENABLED=1 且配置齐全才启用；
// 缺任何一项都如实 unavailable，绝不假装成功（正式站零影响）。
function loadConfig(env=process.env){
  const cfg={
    enabledFlag: env.EMAIL_AUTH_ENABLED==='1',
    supabaseUrl:(env.SUPABASE_URL||'').replace(/\/+$/,''),
    supabaseServiceKey: env.SUPABASE_SERVICE_ROLE_KEY||'',
    hmacSecret: env.EMAIL_AUTH_HMAC_SECRET||'',
    resendApiKey: env.RESEND_API_KEY||'',
    brevoApiKey: env.BREVO_API_KEY||'',
    emailFrom: env.EMAIL_FROM||'',
    mailer: env.EMAIL_AUTH_MAILER||'brevo',
    nodeEnv: env.NODE_ENV||'development',
  };
  const missing=[];
  if(!cfg.enabledFlag) missing.push('EMAIL_AUTH_ENABLED');
  if(!cfg.supabaseUrl) missing.push('SUPABASE_URL');
  if(!cfg.supabaseServiceKey) missing.push('SUPABASE_SERVICE_ROLE_KEY');
  if(!cfg.hmacSecret||cfg.hmacSecret.length<32) missing.push('EMAIL_AUTH_HMAC_SECRET(>=32)');
  if(cfg.mailer==='fake'){
    if(cfg.nodeEnv==='production') missing.push('EMAIL_AUTH_MAILER=fake forbidden in production');
  } else if(cfg.mailer==='brevo'){
    if(!cfg.brevoApiKey) missing.push('BREVO_API_KEY');
    if(!cfg.emailFrom) missing.push('EMAIL_FROM');
  } else if(cfg.mailer==='resend'){
    if(!cfg.resendApiKey) missing.push('RESEND_API_KEY');
    if(!cfg.emailFrom) missing.push('EMAIL_FROM');
  } else missing.push('EMAIL_AUTH_MAILER(brevo|resend|fake)');
  cfg.missing=missing;
  cfg.enabled=missing.length===0;
  return cfg;
}
module.exports={loadConfig};
