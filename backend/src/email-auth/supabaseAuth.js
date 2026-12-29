// Supabase Auth 适配器（后端中转，用户只连 linverse.us.ci）。
// 默认关闭时不会构造/调用；真实调用走 GoTrue REST + service role key（仅服务端）。
class SupabaseAuth{
  constructor({url,serviceKey,fetchImpl=globalThis.fetch}){this.url=url;this.key=serviceKey;this.fetchImpl=fetchImpl;}
  async call(path,{method='POST',body,ip}={}){
    const headers={apikey:this.key,Authorization:`Bearer ${this.key}`,'Content-Type':'application/json'};
    if(ip) headers['Sb-Forwarded-For']=ip; // 真实客户端 IP，防后端出口共用限流额度
    const r=await this.fetchImpl(`${this.url}/auth/v1${path}`,{method,headers,body:body?JSON.stringify(body):undefined});
    const data=await r.json().catch(()=>({}));
    if(!r.ok){const e=new Error(data.msg||data.message||`supabase_${r.status}`);e.status=r.status;e.data=data;throw e;}
    return data;
  }
  // 建未确认用户（注册第一步，不占用户名）；邮箱已存在抛 status 422
  async createUser(email,password){const d=await this.call('/admin/users',{body:{email,password,email_confirm:false}});return {id:d.id,email:d.email};}
  async confirmUser(id){await this.call(`/admin/users/${id}`,{method:'PUT',body:{email_confirm:true}});}
  async signIn(email,password,ip){const d=await this.call('/token?grant_type=password',{body:{email,password},ip});return {id:d.user?.id,email:d.user?.email};}
  async updatePassword(id,password){await this.call(`/admin/users/${id}`,{method:'PUT',body:{password}});}
  async updateEmail(id,email){await this.call(`/admin/users/${id}`,{method:'PUT',body:{email,email_confirm:true}});}
  async deleteUser(id){await this.call(`/admin/users/${id}`,{method:'DELETE'});}
}
module.exports={SupabaseAuth};
