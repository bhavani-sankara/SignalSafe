// Only opaque AES-GCM packets enter Storage. No plaintext GPS or pairing keys.
const bucket = "signalsafe-field-relay-v1";
const url = Deno.env.get("SUPABASE_URL") + "/storage/v1";
const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const limit = 4194304 + 28;
const hex = (b: ArrayBuffer) => Array.from(new Uint8Array(b), x => x.toString(16).padStart(2, "0")).join("");
const digest = async (b: ArrayBuffer) => hex(await crypto.subtle.digest("SHA-256", b));
const keyPattern = /^[a-f0-9]{64}$/;
function reply(status: number, value: unknown = {}) {
  return Response.json(value, {status, headers: {"Cache-Control":"no-store"}});
}
async function storage(path: string, method = "GET", json?: unknown, bytes?: ArrayBuffer) {
  return await fetch(url + path, {
    method, redirect:"error",
    headers: {apikey: service, Authorization:"Bearer "+service,
      "Content-Type": bytes ? "application/octet-stream" : "application/json",
      "Cache-Control":"no-store"},
    body: bytes ?? JSON.stringify(json),
  });
}
Deno.serve(async req => {
  try {
    const args = new URL(req.url).searchParams;
    const op = args.get("op");
    const token = req.headers.get("x-field-key") ?? "";
    const expected = Deno.env.get(op==="put" ? "FIELD_WRITE_HASH" : "FIELD_READ_HASH");
    if (!keyPattern.test(token) || !expected ||
        await digest(new TextEncoder().encode(token).buffer) !== expected) return reply(403);
    if (req.method!=="POST") return reply(405);
    if (op==="init") {
      let r=await storage("/bucket/"+bucket);
      if (r.status===400 || r.status===404) {
        r=await storage("/bucket","POST",{id:bucket,name:bucket,public:false,file_size_limit:limit});
        if (!r.ok) return reply(502);
        r=await storage("/bucket/"+bucket);
      }
      return r.ok && (await r.json()).public===false ? reply(200) : reply(502);
    }
    if (op==="list") {
      const r=await storage("/object/list/"+bucket,"POST",{prefix:"",limit:100,sortBy:{column:"created_at",order:"asc"}});
      if(!r.ok) return reply(502);
      return reply(200,(await r.json()).map((x:{name:string})=>x.name).filter((n:string)=>keyPattern.test(n)));
    }
    const id=args.get("id")??"";
    if(!keyPattern.test(id)) return reply(400);
    const path="/object/"+bucket+"/"+id;
    if (op==="put") {
      const size=Number(req.headers.get("content-length"));
      if (!(size>28 && size<=limit)) return reply(413);
      const bytes=await req.arrayBuffer();
      if(bytes.byteLength!==size || await digest(bytes)!==id) return reply(400);
      const r=await storage(path,"POST",undefined,bytes);
      if(!r.ok) {
        const prior=await storage(path);
        if(!prior.ok || await digest(await prior.arrayBuffer())!==id) return reply(502);
      }
      return reply(200,{id});
    }
    if (op==="get") {
      const r=await storage(path);
      return r.ok ? new Response(r.body,{headers:{"Content-Type":"application/octet-stream","Cache-Control":"no-store"}}) : reply(502);
    }
    if (op==="ack") {
      const r=await storage("/object/"+bucket,"DELETE",{prefixes:[id]});
      return reply(r.ok?200:502);
    }
    return reply(400);
  } catch {return reply(503);}
});
