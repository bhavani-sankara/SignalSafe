// The cloud publisher signs EVD1 packages. No phone login is required.
const publicKey = "MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAvHJsdckvNZs1pWbZEgSPnOSNQtCD0unxyabMbmEWPQkJI7sJ1s+YYLarlXZwzGszH/i44fa4AB51oN9TCcTW1JoJ3XlGsZMd2zj91LS8vXKTuwQh8XMIClW+BEd4dsuf6f6xBmlKyknuyZeydLErshtbX444Qzh8MsYKkc2odJXnU2spKVEr9VxQaUnNiPYUeRGUOrMvEcoAruazx2YRcVtwlcru1akng/42BmT93C/4rsm5CxYBVII6S7CrZG4OzjUP2ZxsuWHavjXY+uGlcU+fVsmu+qNTxHIixWFj56aG9J4gTv66adRMZB6zji6BznJIPFHdmsi769D/ZIvsfJj9G7Co6sfZB0rk3iBFbyyJm6HKgzBJL71tf5To/du37YPgFCupkiBPLVE3gfw8QcLA7dkQEO3aqDsB11AkWkKUByXch8n71xBrr4nBFoLVJwixopGkgUCTYA2k+obdqQ+gndW1PaoUJJ3tDWFtBWGFLF687sD7rGyM4Tjrl9cPAgMBAAE=";
const key = crypto.subtle.importKey("spki", Uint8Array.from(atob(publicKey), c=>c.charCodeAt(0)),
  {name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"}, false, ["verify"]);
const bucket = "signalsafe-history-v1";

const base = Deno.env.get("SUPABASE_URL")+"/storage/v1";
const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const auth = {apikey:secret,Authorization:"Bearer "+secret};
const headers = {"Cache-Control":"no-store","Content-Type":"application/octet-stream"};
const max = 3900000;
const reply = (status:number)=>new Response(null,{status,headers});
async function reserve(bytes:number){
  const r=await fetch(Deno.env.get("SUPABASE_URL")+"/rest/v1/rpc/idt_worker",{
    method:"POST",headers:{...auth,"Content-Type":"application/json"},
    body:JSON.stringify({op:"allow",payload:{bytes}})});
  return r.ok && await r.json()===true;
}
async function current(path:string) {
  const r = await fetch(base+path,{headers:{...auth,Range:"bytes=0-7"}});
  if (!r.ok) { await r.body?.cancel(); return null; }
  return new DataView(await r.arrayBuffer()).getBigUint64(0);
}

Deno.serve(async req=>{
  try {
    const params=new URL(req.url).searchParams;
    const id=Number(params.get("area"));
    if(!Number.isSafeInteger(id)||Math.floor(id/128)<88||Math.floor(id/128)>99||id%128<49||id%128>62) return reply(400);
    const object="/object/"+bucket+"/evidence-"+id+".bin";
    if(req.method==="GET"){
      if(!await reserve(0))return reply(429);
      const stamp=await current(object);
      if(stamp===null)return reply(204);
      const version=params.get("version")??"0";
      if(!/^\d{1,18}$/.test(version))return reply(400);
      if(stamp<=BigInt(version))return reply(304);
      const res=await fetch(base+object,{headers:auth});
      if(!res.ok)return reply(503);
      const size=Number(res.headers.get("content-length"));
      if(!size||size>max||!await reserve(size)){
        await res.body?.cancel();
        return reply(429);
      }
      return new Response(res.body,{headers});
    }
    if(req.method!=="POST")return reply(405);
    if(!Deno.env.get("HISTORY_JOB_TOKEN")||req.headers.get("x-job")!==Deno.env.get("HISTORY_JOB_TOKEN"))return reply(403);
    const n=Number(req.headers.get("content-length"));
    if(n<404||n>max)return reply(400);
    const p=new Uint8Array(await req.arrayBuffer());
    const view=new DataView(p.buffer);
    if(p.length!==n||view.getUint32(8)!==0x45564431||view.getUint32(12)!==id||
      !await crypto.subtle.verify("RSASSA-PKCS1-v1_5",await key,p.slice(-384),p.slice(0,-384)))return reply(403);
    const version=view.getBigUint64(0);
    const old=await current(object);
    if(old!==null&&old>=version)return reply(old===version?204:409);
    const res=await fetch(base+object,{method:"POST",headers:{...auth,...headers,"x-upsert":"true"},body:p});
    await res.body?.cancel();
    return reply(res.ok?204:503);
  }catch{return reply(503);}
});
