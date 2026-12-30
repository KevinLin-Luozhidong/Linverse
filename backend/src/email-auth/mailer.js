// 邮件发送抽象层：Brevo（现行，mail.linverse.us.ci 已认证）/ Resend + 测试假发送。默认关闭时根本不会构造发送。
// 邮件 UI 按 OpenCELST 学习笔记（2026-12-28）P0：一套壳三封信——白卡细边框大圆角、
// 顶部品牌+右侧小标签、大标题一句话、关键信息卡（左上标签/右上琥珀状态/中间超大主色数字/下方操作提示）、
// 编号小节、主色实心胶囊按钮、安全段落、页脚交代为什么收到。主色用 Linverse 自己的 --blue-deep #2563eb，不抄对方品牌色/文案。
function esc(s){return String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
const BLUE='#2563eb',INK='#111827',GRAY='#4b5563',FAINT='#9ca3af',LINE='#e5e7eb',AMBER='#d97706';
function shell({tag,title,intro,body,footer}){
  return `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
<body style="margin:0;padding:24px 12px;background:#f3f6fc;font-family:-apple-system,'PingFang SC','Microsoft YaHei',sans-serif">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center">
<table role="presentation" width="560" cellpadding="0" cellspacing="0" style="max-width:560px;width:100%;background:#ffffff;border:1px solid ${LINE};border-radius:24px">
<tr><td style="padding:28px 32px 0">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
<td style="font-size:18px;font-weight:800;color:${INK}">Linverse</td>
<td align="right"><span style="display:inline-block;padding:4px 12px;border:1px solid ${LINE};border-radius:999px;font-size:12px;color:${GRAY}">${esc(tag)}</span></td>
</tr></table>
<h1 style="margin:24px 0 8px;font-size:26px;line-height:1.35;color:${INK}">${esc(title)}</h1>
<p style="margin:0;font-size:15px;line-height:1.7;color:${GRAY}">${intro}</p>
</td></tr>
<tr><td style="padding:20px 32px 0">${body}</td></tr>
<tr><td style="padding:24px 32px 28px">
<p style="margin:0;padding-top:16px;border-top:1px solid ${LINE};font-size:12px;line-height:1.7;color:${FAINT}">${footer}</p>
</td></tr>
</table></td></tr></table></body></html>`;
}
function keyCard({label,status,value,hint,size=40,spacing=8}){
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f8fafc;border:1px solid ${LINE};border-radius:18px">
<tr><td style="padding:18px 20px 4px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>
<td style="font-size:12px;color:${GRAY}">${esc(label)}</td>
<td align="right" style="font-size:12px;color:${AMBER}">${esc(status)}</td>
</tr></table></td></tr>
<tr><td align="center" style="padding:10px 20px 2px;font-size:${size}px;font-weight:800;letter-spacing:${spacing}px;word-break:break-all;color:${BLUE}">${esc(value)}</td></tr>
<tr><td align="center" style="padding:4px 20px 18px;font-size:12px;color:${FAINT}">${esc(hint)}</td></tr>
</table>`;
}
function section(no,title,text){
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin-top:18px"><tr>
<td width="34" valign="top" style="font-size:13px;font-weight:700;color:${BLUE}">${no}</td>
<td><div style="font-size:15px;font-weight:700;color:${INK}">${esc(title)}</div>
<div style="margin-top:4px;font-size:14px;line-height:1.7;color:${GRAY}">${text}</div></td>
</tr></table>`;
}
function button(href,label){
  return `<p style="margin:24px 0 4px" align="center"><a href="${href}" style="display:inline-block;padding:13px 40px;background:${BLUE};border-radius:999px;font-size:15px;font-weight:700;color:#ffffff;text-decoration:none">${esc(label)}</a></p>`;
}
const SITE='https://next.linverse.us.ci/';
const templates={
  code({code,purpose}){
    const label={registration:'注册验证',login:'登录验证',recovery:'找回密码','old_email':'换绑邮箱验证（旧邮箱）','new_email':'换绑邮箱验证（新邮箱）'}[purpose]||'邮箱验证';
    return {subject:`Linverse ${label}验证码：${code}`,
      text:`你的 Linverse ${label}验证码是 ${code}，10 分钟内有效。\n在页面里填入这 6 位数字即可。\n不是你操作？忽略这封邮件即可，你的账号不会有任何变化。Linverse 绝不会向你索要验证码或密码。\n你收到这封信，是因为有人在 Linverse 用这个邮箱发起了${label}。不用回复这封邮件。`,
      html:shell({tag:label,title:`确认是你本人，填入验证码`,
        intro:`有人正在 Linverse 用这个邮箱进行${label}。把下面这 6 位数字填回页面，就能继续。`,
        body:keyCard({label:`${label}验证码`,status:'10 分钟内有效',value:code,hint:'长按数字可复制 · 不要把验证码告诉任何人'})
          +section('01','不是你本人操作？','直接忽略这封邮件即可，你的账号不会有任何变化。验证码过期后自动失效。')
          +section('02','我们绝不会向你要验证码','Linverse 不会通过邮件、电话或聊天向你索要验证码或密码。有人向你要，就是骗子。'),
        footer:`你收到这封信，是因为有人在 Linverse 用这个邮箱发起了${label}。不用回复这封邮件。`})};
  },
  welcome({username}){
    return {subject:'欢迎来到 Linverse',
      text:`欢迎来到 Linverse！你的用户名是 ${username}。\n\n01 问问题，答案带教材出处：直接提问，回答会标明出自哪本课本、哪一页。\n02 33 本课本都在：必修加选修共 33 本，原书可以在线看，也可以下载。\n03 查漏补缺：做题定位薄弱知识点，知道先补哪里。\n04 三种方式登录：用户名+密码、邮箱+密码、邮箱+验证码，记得哪个用哪个。\n\n打开 Linverse：${SITE}\n你收到这封信，是因为你刚在 Linverse 注册了账号。不用回复这封邮件。`,
      html:shell({tag:'注册成功',title:`欢迎来到 Linverse，${username}`,
        intro:'账号已经建好。下面四件事，知道就能开始用。',
        body:keyCard({label:'你的用户名',status:'注册成功',value:username,size:32,spacing:2,hint:'登录时填这个用户名，或填你的邮箱都可以'})
          +section('01','问问题，答案带教材出处','直接提问，回答会标明出自哪本课本、哪一页，不用自己翻书核对。')
          +section('02','33 本课本都在','必修加选修共 33 本，原书可以在线看，也可以下载到手机里。')
          +section('03','查漏补缺','做几道题就能定位薄弱知识点，知道先补哪里，不用整本书重看。')
          +section('04','三种方式登录','用户名+密码、邮箱+密码、邮箱+验证码，记得哪个用哪个；忘密码用验证码找回。')
          +button(SITE,'打开 Linverse'),
        footer:'你收到这封信，是因为你刚在 Linverse 注册了账号。不用回复这封邮件。'})};
  },
  security({event}){
    return {subject:'Linverse 账号安全通知',
      text:`你的 Linverse 账号发生了以下操作：${event}。\n是你本人操作？不用做任何事。\n不是你操作？请尽快用邮箱验证码找回密码，并联系站长。Linverse 绝不会向你索要验证码或密码。\n你收到这封信，是因为你的 Linverse 账号发生了安全相关操作。不用回复这封邮件。`,
      html:shell({tag:'安全通知',title:'你的账号有一项安全操作',
        intro:`你的 Linverse 账号发生了以下操作：<b style="color:${INK}">${esc(event)}</b>。`,
        body:section('01','是你本人操作？','不用做任何事，这封信只是留个记录。')
          +section('02','不是你操作？','请尽快用邮箱验证码找回密码，并联系站长。Linverse 绝不会向你索要验证码或密码，有人向你要就是骗子。')
          +button(SITE,'打开 Linverse'),
        footer:'你收到这封信，是因为你的 Linverse 账号发生了安全相关操作。不用回复这封邮件。'})};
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
module.exports={templates,FakeMailer,ResendMailer,BrevoMailer,parseFrom};
