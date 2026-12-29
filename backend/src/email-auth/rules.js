// 用户名/密码/邮箱规则（纯函数，与 flutter_app/lib/auth/validation.dart 对齐）
const RESERVED = new Set(['admin','administrator','root','linverse','support','official','system','help','security','api','www','mail','owner','moderator','null','undefined']);
const WEAK = new Set(['12345678','123456789','1234567890','password','password1','password123','qwertyui','qwerty123','abc12345','iloveyou','87654321','admin123']);
const USERNAME_RE = /^[A-Za-z][A-Za-z0-9_]{3,19}$/;
const EMAIL_RE = /^[^\s@.]+(?:\.[^\s@.]+)*@(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$/;
function normalizeEmail(v){ return String(v||'').trim().toLowerCase(); }
function validEmail(v){ return EMAIL_RE.test(normalizeEmail(v)); }
function usernameError(v){
  const s=String(v||'');
  if(!USERNAME_RE.test(s)) return 'invalid_username';
  if(RESERVED.has(s.toLowerCase())) return 'reserved_username';
  return null;
}
function passwordError(v){
  const s=String(v||'');
  if([...s].length<8) return 'password_too_short';
  if(Buffer.byteLength(s,'utf8')>72) return 'password_too_long';
  if(WEAK.has(s.trim().toLowerCase())||!s.trim()||new Set([...s]).size===1) return 'password_too_weak';
  return null;
}
module.exports={RESERVED,USERNAME_RE,normalizeEmail,validEmail,usernameError,passwordError};
