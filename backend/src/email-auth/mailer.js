// 邮件发送抽象层：Brevo（现行，mail.linverse.us.ci 已认证）/ Resend + 测试假发送。默认关闭时根本不会构造发送。
function esc(s){return String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
const templates={
  code({code,purpose}){
    const label={registration:'注册验证',login:'登录验证',recovery:'找回密码','old_email':'换绑邮箱验证（旧邮箱）','new_email':'换绑邮箱验证（新邮箱）'}[purpose]||'邮箱验证';
    return {subject:`Linverse ${label}验证码：${code}`,
      text:`你的 Linverse ${label}验证码是 ${code}，10 分钟内有效。\n不是你操作？忽略这封邮件即可。Linverse 绝不会向你索要验证码。`,
      html:`<div style="font-family:sans-serif;max-width:480px;margin:auto"><h2>Linverse ${esc(label)}</h2><p>你的验证码是：</p><p style="font-size:36px;letter-spacing:6px;font-weight:700">${esc(code)}</p><p>10 分钟内有效。不是你操作？忽略这封邮件即可。Linverse 绝不会向你索要验证码。</p></div>`};
  },
  welcome({username}){
    return {subject:'欢迎来到 Linverse',
      text:`欢迎来到 Linverse！你的用户名是 ${username}。\n你可以用用户名+密码、邮箱+密码、邮箱+验证码三种方式登录。`,
      html:`<div style="font-family:sans-serif;max-width:480px;margin:auto"><h2>欢迎来到 Linverse</h2><p>你的用户名是 <b>${esc(username)}</b>。</p><p>你可以用用户名+密码、邮箱+密码、邮箱+验证码三种方式登录。</p></div>`};
  },
  security({event}){
    return {subject:'Linverse 账号安全通知',
      text:`你的 Linverse 账号发生了以下操作：${event}。\n不是你操作？请尽快找回密码并联系站长。`,
      html:`<div style="font-family:sans-serif;max-width:480px;margin:auto"><h2>账号安全通知</h2><p>你的 Linverse 账号发生了以下操作：${esc(event)}。</p><p>不是你操作？请尽快找回密码并联系站长。</p></div>`};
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
