// The cloud publisher signs IDT1 packages. No phone login is required.
const publicKey = "MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAvHJsdckvNZs1pWbZEgSPnOSNQtCD0unxyabMbmEWPQkJI7sJ1s+YYLarlXZwzGszH/i44fa4AB51oN9TCcTW1JoJ3XlGsZMd2zj91LS8vXKTuwQh8XMIClW+BEd4dsuf6f6xBmlKyknuyZeydLErshtbX444Qzh8MsYKkc2odJXnU2spKVEr9VxQaUnNiPYUeRGUOrMvEcoAruazx2YRcVtwlcru1akng/42BmT93C/4rsm5CxYBVII6S7CrZG4OzjUP2ZxsuWHavjXY+uGlcU+fVsmu+qNTxHIixWFj56aG9J4gTv66adRMZB6zji6BznJIPFHdmsi769D/ZIvsfJj9G7Co6sfZB0rk3iBFbyyJm6HKgzBJL71tf5To/du37YPgFCupkiBPLVE3gfw8QcLA7dkQEO3aqDsB11AkWkKUByXch8n71xBrr4nBFoLVJwixopGkgUCTYA2k+obdqQ+gndW1PaoUJJ3tDWFtBWGFLF687sD7rGyM4Tjrl9cPAgMBAAE=";
const key = crypto.subtle.importKey("spki", Uint8Array.from(atob(publicKey), c=>c.charCodeAt(0)),
  {name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"}, false, ["verify"]);
const bucket = "signalsafe-history-v1";
const object = "/object/"+bucket+"/current.bin";
const base = Deno.env.get("SUPABASE_URL")+"/storage/v1";
const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const auth = {apikey:secret,Authorization:"Bearer "+secret};
const headers = {"Cache-Control":"no-store","Content-Type":"application/octet-stream"};
const max = 32*1024*1024;
const reply = (status:number)=>new Response(null,{status,headers});
async function reserve(bytes:number){
  const r=await fetch(Deno.env.get("SUPABASE_URL")+"/rest/v1/rpc/idt_worker",{
    method:"POST",headers:{...auth,"Content-Type":"application/json"},
    body:JSON.stringify({op:"allow",payload:{bytes}})});
  return r.ok && await r.json()===true;
}
async function current(path=object) {
  const r = await fetch(base+path,{headers:{...auth,Range:"bytes=0-7"}});
  if (!r.ok) { await r.body?.cancel(); return null; }
  return new DataView(await r.arrayBuffer()).getBigUint64(0);
}
Deno.serve(async req=>{
  try {
    if (req.method==="GET") {
      const internal=!!Deno.env.get("HISTORY_JOB_TOKEN") &&
        req.headers.get("x-job")===Deno.env.get("HISTORY_JOB_TOKEN");
      if (!internal && !await reserve(0)) return reply(429);
      const query=new URL(req.url).searchParams;
      const id=query.get("region");
      if(id!==null && (!/^[0-9]{3,4}$/.test(id)||+id<233||+id>1848||+id%100<33||+id%100>48))
        return reply(400);
      const path=id===null?object:"/object/"+bucket+"/region-"+id+".bin";
      const version = query.get("version");
      if (version && String(await current(path))===version) return reply(304);
      if (!internal) {
        const meta=await fetch(base+path,{method:"HEAD",headers:auth});
        if(id && (meta.status===400||meta.status===404))return reply(204);
        const size=Number(meta.headers.get("content-length"));
        if(!meta.ok||!size)return reply(503);
        if(!await reserve(size))return reply(429);
      }
      const r = await fetch(base+path,{headers:auth});
      if (!r.ok) { await r.body?.cancel(); return reply(503); }
      return new Response(r.body,{headers});
    }
    if (req.method!=="POST") return reply(405);
    if (!Deno.env.get("HISTORY_JOB_TOKEN")||
        req.headers.get("x-job")!==Deno.env.get("HISTORY_JOB_TOKEN"))return reply(403);
    const length = Number(req.headers.get("content-length"));
    if (length<412 || length>max || (length-396)%16) return reply(400);
    const p = new Uint8Array(await req.arrayBuffer());
    if (p.length!==length || new DataView(p.buffer).getUint32(8)!==0x49445431 ||
        !await crypto.subtle.verify("RSASSA-PKCS1-v1_5",await key,p.slice(-384),p.slice(0,-384)))
      return reply(403);
    const check = await fetch(base+"/bucket/"+bucket,{headers:auth});
    await check.body?.cancel();
    if (!check.ok) {
      const create = await fetch(base+"/bucket",{method:"POST",headers:{...auth,"Content-Type":"application/json"},
        body:JSON.stringify({id:bucket,name:bucket,public:false,file_size_limit:max})});
      await create.body?.cancel();
      if (!create.ok) return reply(503);
    }
    const old = await current();
    const version = new DataView(p.buffer).getBigUint64(0);
    if (old!==null && old>=version) return reply(old===version?204:409);
    const r = await fetch(base+object,{method:"POST",headers:{...auth,...headers,"x-upsert":"true"},body:p});
    await r.body?.cancel();
    return reply(r.ok?204:503);
  } catch { return reply(503); }
});
