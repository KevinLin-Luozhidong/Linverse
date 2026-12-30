// 注册请求真实元数据：IP（路由 clientIp 传入）+ Vercel 地理头 + User-Agent 设备解析。
// 没有真实数据就返回 null，模板整行不显示，绝不编造位置/设备。
function dec(v){ try{ return decodeURIComponent(String(v||'')).trim(); }catch{ return String(v||'').trim(); } }
function countryName(code){
  if(!/^[A-Za-z]{2}$/.test(code||'')) return '';
  try{ return new Intl.DisplayNames(['zh-CN'],{type:'region'}).of(code.toUpperCase())||''; }catch{ return ''; }
}
function locationLabel(headers={}){
  const parts=[countryName(dec(headers['x-vercel-ip-country'])),
    dec(headers['x-vercel-ip-country-region']),dec(headers['x-vercel-ip-city'])].filter(Boolean);
  const uniq=[...new Set(parts)];
  return uniq.length?uniq.join(' · '):null;
}
function deviceLabel(ua){
  const s=String(ua||'');
  if(!s) return null;
  let os=null;
  if(/iPhone/i.test(s)) os='iPhone';
  else if(/iPad/i.test(s)) os='iPad';
  else if(/Android/i.test(s)) os='Android';
  else if(/Macintosh|Mac OS X/i.test(s)) os='Mac';
  else if(/Windows/i.test(s)) os='Windows';
  else if(/Linux/i.test(s)) os='Linux';
  let browser=null;
  if(/MicroMessenger/i.test(s)) browser='微信';
  else if(/Edg\//i.test(s)) browser='Edge';
  else if(/CriOS|Chrome\//i.test(s)) browser='Chrome';
  else if(/FxiOS|Firefox\//i.test(s)) browser='Firefox';
  else if(/Safari\//i.test(s)) browser='Safari';
  const parts=[os,browser].filter(Boolean);
  return parts.length?parts.join(' · '):null;
}
function requestMeta(req,ip){
  const headers=(req&&req.headers)||{};
  const cleanIp=ip&&ip!=='unknown'?String(ip).slice(0,45):null;
  return {ip:cleanIp,location:locationLabel(headers),device:deviceLabel(headers['user-agent'])};
}
module.exports={requestMeta,locationLabel,deviceLabel,countryName};
