// Authentication for enrollment is handled by the coverage_consent RPC.
// Each background job gets only an upload capability, never a Supabase refresh token.
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const hash = async (text: string) => Array.from(
  new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))),
  x => x.toString(16).padStart(2,"0")).join("");
function reply(status:number, body:unknown={}) {
  return Response.json(body,{status,headers:{"Cache-Control":"no-store"}});
}
Deno.serve(async req => {
  try {
    if (req.method!=="POST") return reply(405);
    const url=new URL(req.url);
    const op=url.searchParams.get("op");
    const key=req.headers.get("x-field-key")||"";
    if (!/^[a-f0-9]{64}$/.test(key)) return reply(403);
    const digest=await hash(key);
    let arg:Record<string,unknown>={};
    if (op==="put") {
      const trip=url.searchParams.get("trip")||"";
      const size=Number(req.headers.get("content-length"));
      if (!uuid.test(trip) || !Number.isInteger(size) || size<400 || size>1400000) return reply(400);
      const body=await req.text();
      if (body.length!==size || !/^[A-Za-z0-9+/]+={0,2}$/.test(body)) return reply(400);
      arg={hash:digest,trip,body};
    } else {
      if (digest!==Deno.env.get("FIELD_READ_HASH")) return reply(403);
      if (op==="revoked") {
        const ids=await req.json();
        if (!Array.isArray(ids) || ids.length>200 || !ids.every(x=>typeof x==="string" && uuid.test(x))) return reply(400);
        arg={ids};
      } else if (op==="get" || op==="ack") {
        const id=url.searchParams.get("id")||"";
        if (!uuid.test(id)) return reply(400);
        arg={id};
      } else if (op!=="list") return reply(400);
    }
    const service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const r=await fetch(Deno.env.get("SUPABASE_URL")+"/rest/v1/rpc/coverage_relay",{
      method:"POST",redirect:"error",
      headers:{apikey:service,Authorization:"Bearer "+service,"Content-Type":"application/json"},
      body:JSON.stringify({op,arg}),
    });
    if(!r.ok) return reply(502);
    const result=await r.json();
    if(result?.denied) return reply(403);
    if(result?.limited) return reply(429);
    return reply(200,result);
  } catch { return reply(503); }
});
