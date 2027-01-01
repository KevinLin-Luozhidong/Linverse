// 邮件发送抽象层：Brevo（现行，mail.linverse.us.ci 已认证）/ Resend + 测试假发送。默认关闭时根本不会构造发送。
// 邮件 UI：只借 OpenCELST 的结构想法（一套壳三封信、关键信息卡、编号小节、安全段落、页脚交代为什么收到），
// 视觉全用 Linverse 自己主题（frontend/src/styles.css 浅色 token）：底 #eef4ff + 四团光晕（蓝.34/紫.30/青.26/橙.16，
// 装饰加强版原值）、液态玻璃卡 rgba(255,255,255,.62)+白边.70+高光顶线、ink #0f1b2d/ink2 #5b6b85/ink3 #8fa0ba、
// 主色 --blue-deep #2563eb。渐变元素全抄原站 styles.css 装饰加强版：顶部横幅 .me-top
// linear-gradient(120deg,#2563eb,#7c3aed 62%,#c026d3 125%)、光球 .w-orb（高光 radial +
// linear 140deg #38bdf8/#3b82f6 38%/#8b5cf6 78%/#d946ef 115%）、编号块 .w-chip 四色图标渐变、
// 关键卡顶条同光球色序。邮件不支持 backdrop-filter，玻璃靠半透明+光晕近似；
// 不支持渐变/半透明的客户端回退纯色（bgcolor）。
function esc(s){return String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
const BLUE='#2563eb',INK='#0f1b2d',GRAY='#5b6b85',FAINT='#8fa0ba',LINE='rgba(101,134,190,.25)',AMBER='#d97706';
const GLOW='radial-gradient(760px at 6% -6%, rgba(59,130,246,.34), transparent 68%),radial-gradient(680px at 102% 30%, rgba(139,92,246,.30), transparent 68%),radial-gradient(720px at -4% 104%, rgba(34,211,238,.26), transparent 68%),radial-gradient(560px at 88% 108%, rgba(245,158,11,.16), transparent 70%)';
const HERO='linear-gradient(120deg,#3a7bd5 0%,#8a63d2 62%,#c65bb8 125%)';
const ORB='radial-gradient(circle at 32% 26%,rgba(255,255,255,.85),rgba(255,255,255,0) 42%),linear-gradient(140deg,#38bdf8 0%,#3b82f6 38%,#8b5cf6 78%,#d946ef 115%)';
const STRIP='linear-gradient(90deg,#38bdf8,#3b82f6,#8b5cf6,#d946ef)';
function shell({tag,title,intro,body,footer}){
  return `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
<body style="margin:0;padding:24px 12px;background-color:#eef4ff;background-image:${GLOW};font-family:-apple-system,'PingFang SC','Microsoft YaHei',sans-serif">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center">
<table role="presentation" width="560" cellpadding="0" cellspacing="0" bgcolor="#ffffff" style="max-width:560px;width:100%;background:rgba(255,255,255,.62);border:1px solid rgba(255,255,255,.70);border-radius:20px;box-shadow:inset 0 1px 0 rgba(255,255,255,.90),0 8px 32px rgba(31,64,140,.10)">
<tr><td bgcolor="#2563eb" style="padding:28px 26px 26px;background-color:#2563eb;background-image:radial-gradient(circle at 92% -30%,rgba(255,255,255,.34),rgba(255,255,255,0) 55%),${HERO};border-radius:20px 20px 0 0;box-shadow:inset 0 1px 0 rgba(255,255,255,.35)">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
<td style="font-size:18px;font-weight:800;color:#ffffff"><span style="display:inline-block;width:34px;height:34px;line-height:34px;text-align:center;vertical-align:-11px;margin-right:9px;border-radius:50%;background-color:#3b82f6;background-image:${ORB};box-shadow:0 8px 20px rgba(76,29,149,.45),inset 0 -4px 8px rgba(76,29,149,.35);color:#ffffff;font-size:15px">✦</span>Linverse</td>
<td align="right"><span style="display:inline-block;padding:4px 12px;background:rgba(255,255,255,.20);border:1px solid rgba(255,255,255,.35);border-radius:999px;font-size:12px;font-weight:700;color:#ffffff">${esc(tag)}</span></td>
</tr></table>
<h1 style="margin:22px 0 8px;font-size:26px;line-height:1.35;color:#ffffff">${esc(title)}</h1>
<p style="margin:0;font-size:15px;line-height:1.7;color:rgba(255,255,255,.86)">${intro}</p>
</td></tr>
<tr><td style="padding:26px 26px 0">${body}</td></tr>
<tr><td style="padding:28px 26px 30px">
<div style="height:3px;border-radius:999px;background-color:#3b82f6;background-image:${STRIP};margin-bottom:16px"></div>
<p style="margin:0;font-size:12px;line-height:1.7;color:${FAINT}">${footer}</p>
</td></tr>
</table></td></tr></table></body></html>`;
}
function keyCard({label,status,value,hint,size=40,spacing=8}){
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#eaf1fe" style="background-color:#eaf1fe;background-image:linear-gradient(120deg,rgba(56,189,248,.10),rgba(59,130,246,.07) 38%,rgba(139,92,246,.10) 78%,rgba(217,70,239,.06));border:1px solid ${LINE};border-radius:16px;box-shadow:inset 0 1px 0 rgba(255,255,255,.90)">
<tr><td style="padding:0"><div style="height:5px;border-radius:16px 16px 0 0;background-color:#3b82f6;background-image:${STRIP}"></div></td></tr>
<tr><td style="padding:16px 20px 4px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
<td style="font-size:12px;color:${GRAY}">${esc(label)}</td>
<td align="right" style="font-size:12px;color:${AMBER}">${esc(status)}</td>
</tr></table></td></tr>
<tr><td align="center" style="padding:10px 20px 2px;font-size:${size}px;font-weight:800;letter-spacing:${spacing}px;word-break:break-all;color:${BLUE}">${esc(value)}</td></tr>
<tr><td align="center" style="padding:4px 20px 18px;font-size:12px;color:${FAINT}">${esc(hint)}</td></tr>
</table>`;
}
const CHIPS=['linear-gradient(140deg,#38bdf8,#2563eb)','linear-gradient(140deg,#a78bfa,#7c3aed)','linear-gradient(140deg,#fbbf24,#f97316)','linear-gradient(140deg,#34d399,#059669)'];
function section(no,title,text){
  const chip=CHIPS[(parseInt(no,10)-1)%CHIPS.length]||CHIPS[0];
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin-top:22px"><tr>
<td width="44" valign="top"><span style="display:inline-block;width:32px;height:32px;line-height:32px;text-align:center;border-radius:10px;background-color:#2563eb;background-image:${chip};box-shadow:0 4px 12px rgba(31,64,140,.22);font-size:12px;font-weight:800;color:#ffffff">${no}</span></td>
<td><div style="font-size:15px;font-weight:700;color:${INK}">${esc(title)}</div>
<div style="margin-top:4px;font-size:14px;line-height:1.8;color:${GRAY}">${text}</div></td>
</tr></table>`;
}
function button(href,label){
  return `<p style="margin:24px 0 4px" align="center"><a href="${href}" style="display:inline-block;padding:13px 40px;background-color:#2563eb;background-image:linear-gradient(120deg,#3a7bd5,#8a63d2);border-radius:999px;box-shadow:0 8px 22px rgba(99,102,241,.38),inset 0 1px 0 rgba(255,255,255,.35);font-size:15px;font-weight:700;color:#ffffff;text-decoration:none">${esc(label)}</a></p>`;
}
function loginMethods({email,hasPassword=true}={}){
  const m=[];
  if(hasPassword) m.push({name:'密码登录',desc:'邮箱或用户名 + 密码'});
  if(email) m.push({name:'验证码登录',desc:'绑定邮箱 + 验证码'});
  return m;
}
function escEmail(e){return esc(e).replace('@','@<wbr>');}
function fmtTime(ts){return ts?new Intl.DateTimeFormat('zh-CN',{timeZone:'Asia/Shanghai',year:'numeric',month:'long',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false}).format(new Date(ts)):null;}
function accountCard({username,email,registeredAt,hasPassword=true,meta={}}){
  const date=fmtTime(registeredAt);
  const methods=loginMethods({email,hasPassword});
  const methodsHtml=methods.map((m,i)=>`<div style="${i?'margin-top:7px;':''}line-height:1.6"><span style="display:inline-block;width:7px;height:7px;border-radius:50%;background-color:${i?'#8b5cf6':BLUE};vertical-align:2px;margin-right:8px"></span><b style="color:${INK}">${esc(m.name)}</b><span style="color:${GRAY}"> · ${esc(m.desc)}</span></div>`).join('');
  const rows=[['用户名',esc(username),true],email?['绑定邮箱',escEmail(email)]:null,date?['注册时间',esc(date)]:null,
    meta.ip?['IP 地址',esc(meta.ip)]:null,meta.location?['位置（估算）',esc(meta.location)]:null,meta.device?['设备',esc(meta.device)]:null,
    methods.length?['登录方式',methodsHtml]:null,
    hasPassword?['密码','已设置 · 出于安全原因，不在邮件中显示']:null].filter(Boolean);
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#eaf1fe" style="background-color:#eaf1fe;background-image:linear-gradient(120deg,rgba(56,189,248,.10),rgba(59,130,246,.07) 38%,rgba(139,92,246,.10) 78%,rgba(217,70,239,.06));border:1px solid ${LINE};border-radius:16px;box-shadow:inset 0 1px 0 rgba(255,255,255,.90)">
<tr><td style="padding:0"><div style="height:5px;border-radius:16px 16px 0 0;background-color:#3b82f6;background-image:${STRIP}"></div></td></tr>
<tr><td style="padding:18px 20px 4px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
<td style="font-size:13px;font-weight:800;color:${INK}">账号信息</td>
<td align="right" style="font-size:12px;color:${AMBER}">注册成功</td></tr></table></td></tr>
${rows.map(([k,v,bold],i)=>`<tr><td style="padding:12px 20px;${i?'border-top:1px solid '+LINE+';':''}">
<div style="font-size:12px;line-height:1.5;color:${GRAY}">${esc(k)}</div>
<div style="margin-top:3px;font-size:14px;line-height:1.65;overflow-wrap:anywhere;color:${bold?BLUE:INK};font-weight:${bold?800:600}">${v}</div></td></tr>`).join('')}
<tr><td style="padding:10px 20px 18px;font-size:12px;line-height:1.7;color:${FAINT}">这封信留着，以后忘了用户名可以回来查。${meta.location?'位置根据 IP 估算，可能不准确。':''}</td></tr>
</table>`;
}
const siteUrl=new URL(process.env.EMAIL_AUTH_SITE_URL || 'https://linverse.us.ci/');
if(!['http:','https:'].includes(siteUrl.protocol)) throw new Error('Invalid EMAIL_AUTH_SITE_URL');
const SITE=siteUrl.origin+'/';
function securityBlock({warnText}){
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#fff7e8" style="margin-top:24px;background-color:#fff7e8;background-image:linear-gradient(120deg,rgba(251,191,36,.14),rgba(249,115,22,.06));border:1px solid rgba(217,119,6,.35);border-left:5px solid #f59e0b;border-radius:16px">
<tr><td style="padding:18px 20px">
<div style="font-size:16px;font-weight:800;color:${INK}">⚠ 如果不是你本人操作</div>
<div style="margin-top:8px;font-size:14px;line-height:1.75;color:${GRAY}">${warnText}</div>
</td></tr></table>
<p style="margin:18px 0 0" align="center"><a href="${SITE}" style="display:block;padding:14px 20px;background-color:#3a7bd5;background-image:linear-gradient(120deg,#3a7bd5,#8a63d2);border-radius:999px;box-shadow:0 8px 22px rgba(99,102,241,.30),inset 0 1px 0 rgba(255,255,255,.35);font-size:15px;font-weight:700;color:#ffffff;text-decoration:none">管理账号安全</a></p>
<p style="margin:10px 0 0" align="center"><a href="${SITE}#/recover" style="display:block;padding:13px 20px;background:rgba(255,255,255,.65);border:1px solid ${LINE};border-radius:999px;font-size:15px;font-weight:700;color:${BLUE};text-decoration:none">找回密码</a></p>
<p style="margin:16px 0 0;font-size:13px;line-height:1.7;color:${GRAY}"><span style="display:inline-block;width:18px;height:18px;line-height:18px;text-align:center;vertical-align:-4px;margin-right:6px;border-radius:50%;background-color:#3a7bd5;color:#ffffff;font-size:12px;font-weight:800">i</span>安全提示：Linverse 绝不会以任何理由向你索要验证码或密码。</p>`;
}
function richFooter({email,why}){
  return `<span style="font-size:14px;font-weight:800;color:${INK}">Linverse</span><br>`
    +`<a href="${SITE}" style="color:${BLUE};text-decoration:none">${esc(siteUrl.host)}</a>${email?` · 绑定邮箱 ${escEmail(email)}`:''}<br>`
    +`这是一封系统自动发送的邮件，请勿直接回复。<br>${why}`;
}

const templates={
  code({code,purpose}){
    const label={registration:'注册验证',login:'登录验证',recovery:'找回密码','old_email':'换绑邮箱验证（旧邮箱）','new_email':'换绑邮箱验证（新邮箱）'}[purpose]||'邮箱验证';
    return {subject:`Linverse ${label}验证码：${code}`,
      text:`你的 Linverse ${label}验证码是 ${code}，10 分钟内有效。\n在页面里填入这 6 位数字即可。\n\n【如果不是你本人操作】\n如果你未曾发起此请求，可能有人正在尝试访问你的账号。请直接忽略这封邮件，验证码 10 分钟后自动失效，你的账号不会有任何变化；不要把验证码告诉任何人。如账号有异常，可用找回密码（${SITE}#/recover）通过邮箱验证码重置密码。\n安全提示：Linverse 绝不会以任何理由向你索要验证码或密码。\n\nLinverse · ${SITE}\n这是一封系统自动发送的邮件，请勿直接回复。\n你收到这封信，是因为有人在 Linverse 用这个邮箱发起了${label}。`,
      html:shell({tag:label,title:`确认是你本人，填入验证码`,
        intro:`有人正在 Linverse 用这个邮箱进行${label}。把下面这 6 位数字填回页面，就能继续。`,
        body:keyCard({label:`${label}验证码`,status:'10 分钟内有效',value:code,hint:'长按数字可复制 · 不要把验证码告诉任何人'})
          +securityBlock({warnText:'如果你未曾发起此请求，<b style="color:'+INK+'">可能有人正在尝试访问你的账号</b>。请直接忽略这封邮件，验证码 10 分钟后自动失效，你的账号不会有任何变化；不要把验证码告诉任何人。如账号有异常，可用「找回密码」通过邮箱验证码重置密码。'}),
        footer:richFooter({why:`你收到这封信，是因为有人在 Linverse 用这个邮箱发起了${label}。`})})};
  },
  welcome({username,email,registeredAt,hasPassword=true,meta={}}){
    const date=fmtTime(registeredAt);
    const methods=loginMethods({email,hasPassword});
    const count=['','一种','两种'][methods.length]||`${methods.length} 种`;
    const info=[`用户名：${username}`,email?`绑定邮箱：${email}`:null,date?`注册时间：${date}`:null,
      meta.ip?`IP 地址：${meta.ip}`:null,meta.location?`位置（估算）：${meta.location}（根据 IP 估算，可能不准确）`:null,meta.device?`设备：${meta.device}`:null,
      methods.length?`登录方式：\n${methods.map(m=>`  · ${m.name}（${m.desc}）`).join('\n')}`:null,
      hasPassword?'密码：已设置 · 出于安全原因，不在邮件中显示':null].filter(Boolean).join('\n');
    return {subject:'欢迎来到 Linverse',
      text:`欢迎来到 Linverse！账号已经建好。\n\n【账号信息】\n${info}\n这封信留着，以后忘了用户名可以回来查。\n\n01 问问题，答案带教材出处：直接提问，回答会标明出自哪本课本、哪一页。\n02 33 本课本都在：必修加选修共 33 本，原书可以在线看，也可以下载。\n03 查漏补缺：做题定位薄弱知识点，知道先补哪里。\n04 ${count}方式登录：${methods.map(m=>`${m.name}（${m.desc}）`).join('；')}。${hasPassword&&email?'忘密码时用验证码找回。':''}\n\n打开 Linverse：${SITE}\n\nLinverse · ${SITE}\n这是一封系统自动发送的邮件，请勿直接回复。\n你收到这封信，是因为有人使用 ${email||'这个邮箱'} 在 Linverse 注册了账号。`,
      html:shell({tag:'注册成功',title:`欢迎来到 Linverse，${username}`,
        intro:'账号已经建好，信息在下面，留着以后查。',
        body:accountCard({username,email,registeredAt,hasPassword,meta})
          +section('01','问问题，答案带教材出处','直接提问，回答会标明出自哪本课本、哪一页，不用自己翻书核对。')
          +section('02','33 本课本都在','必修加选修共 33 本，原书可以在线看，也可以下载到手机里。')
          +section('03','查漏补缺','做几道题就能定位薄弱知识点，知道先补哪里，不用整本书重看。')
          +(methods.length?section('04',`${count}方式登录`,methods.map(m=>`<b style="color:${INK}">${esc(m.name)}</b>：${esc(m.desc)}。`).join('<br>')+(hasPassword&&email?'<br>忘密码时用验证码找回。':'')):'')
          +button(SITE,'打开 Linverse'),
        footer:richFooter({email,why:`你收到这封信，是因为有人使用 ${esc(email||'这个邮箱')} 在 Linverse 注册了账号。`})})};
  },
  security({event,at,email}){
    const safeEvent=esc(event),date=at==null?'未提供时间':fmtTime(new Date(at));
    const details=`发生时间：${esc(date)}（Asia/Shanghai，北京时间）`;
    const warning='如果你未曾发起这项操作，你的账号可能已被他人访问。请立即使用「找回密码」通过绑定邮箱重置密码，再登录 Linverse 管理账号安全，检查绑定邮箱是否仍由你掌控；如邮箱也出现异常，请同时保护邮箱账号。不要将密码或验证码告诉任何人。';
    return {subject:`Linverse 账号安全通知：${safeEvent}`,
      text:`你的 Linverse 账号发生了以下操作：${safeEvent}。\n${details}${email?`\n账号邮箱：${esc(email)}`:''}\n\n【是你本人操作？】\n不用做任何事，这封信只是留个记录。\n\n【如果不是你本人操作】\n${warning}\n找回密码：${esc(SITE)}#/recover\n管理账号安全：${esc(SITE)}\n安全提示：Linverse 绝不会以任何理由向你索要验证码或密码。\n\n你收到这封信，是因为你的 Linverse 账号发生了安全相关操作。不用回复这封邮件。`,
      html:shell({tag:'安全通知',title:'你的账号有一项安全操作',
        intro:`你的 Linverse 账号发生了以下操作：<b style="color:${INK}">${safeEvent}</b>。`,
        body:keyCard({label:'安全操作记录',value:event,hint:details,size:20,spacing:0})
          +(email?section('01','账号邮箱',esc(email)):'')
          +section(email?'02':'01','是你本人操作？','不用做任何事，这封信只是留个记录。')
          +securityBlock({warnText:warning}),
        footer:richFooter({email,why:'你收到这封信，是因为你的 Linverse 账号发生了安全相关操作。'})})};
  },
};
class FakeMailer{
  constructor(){this.sent=[];}
  async send(msg){this.sent.push({...msg});return {id:`fake-${this.sent.length}`};}
}
class ResendMailer{
  constructor({apiKey,from,fetchImpl=globalThis.fetch}){this.apiKey=apiKey;this.from=from;this.fetchImpl=fetchImpl;}
  async send({to,subject,html,text}){
    const r=await this.fetchImpl('https://api.resend.com/emails',{method:'POST',
      headers:{Authorization:`Bearer ${this.apiKey}`,'Content-Type':'application/json'},
      body:JSON.stringify({from:this.from,to:[to],subject,html,text})});
    if(!r.ok) throw new Error(`resend_failed_${r.status}`);
    return r.json().catch(()=>({}));
  }
}

function parseFrom(from){
  const m=String(from||'').match(/^\s*(.*?)\s*<([^>]+)>\s*$/);
  return m?{name:m[1]||'Linverse',email:m[2].trim()}:{name:'Linverse',email:String(from||'').trim()};
}
class BrevoMailer{
  constructor({apiKey,from,fetchImpl=globalThis.fetch}){this.apiKey=apiKey;this.from=from;this.fetchImpl=fetchImpl;}
  async send({to,subject,html,text}){
    const r=await this.fetchImpl('https://api.brevo.com/v3/smtp/email',{method:'POST',
      headers:{'api-key':this.apiKey,'Content-Type':'application/json',Accept:'application/json'},
      body:JSON.stringify({sender:parseFrom(this.from),to:[{email:to}],subject,htmlContent:html,textContent:text})});
    if(!r.ok) throw new Error(`brevo_failed_${r.status}`);
    return r.json().catch(()=>({}));
  }
}
module.exports={templates,FakeMailer,ResendMailer,BrevoMailer,parseFrom,loginMethods};
