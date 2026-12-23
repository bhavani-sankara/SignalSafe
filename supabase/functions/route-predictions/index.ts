// Public read-only snapshot. The write credential is held by the Windows publisher.
const bucket = "signalsafe-predictions-v1";
const object = "/object/" + bucket + "/current.json";
const endpoint = Deno.env.get("SUPABASE_URL") + "/storage/v1";
const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const max = 4 * 1024 * 1024;
const encoder = new TextEncoder();
const headers = {"Access-Control-Allow-Origin":"*", "Cache-Control":"no-store"};
function reply(status:number, value:unknown={}) {
  return Response.json(value,{status,headers});
}
async function sha(text:string) {
  const bytes = await crypto.subtle.digest("SHA-256", encoder.encode(text));
  return Array.from(new Uint8Array(bytes), x=>x.toString(16).padStart(2,"0")).join("");
}
function store(path:string,body?:unknown) {
  return fetch(endpoint+path,{
    method:body===undefined?"GET":"POST",redirect:"error",
    headers:{apikey:secret,Authorization:"Bearer "+secret,"Content-Type":"application/json",
             "x-upsert":"true","Cache-Control":"no-store"},
    body:JSON.stringify(body),
  });
}
function valid(p:unknown) {
  return Array.isArray(p) && p.length===5 &&
    Number.isInteger(p[0]) && p[0]>=500000 && p[0]<=3800000 &&
    Number.isInteger(p[1]) && p[1]>=6700000 && p[1]<=9800000 &&
    ["airtel","jio","vi","bsnl"].includes(p[2]) && ["4G","5G"].includes(p[3]) &&
    Number.isInteger(p[4]) && p[4]>=-1500 && p[4]<=-300;
}
Deno.serve(async req=>{
  try {
    if(req.method==="GET"){
      const r=await store(object);
      if(!r.ok)return reply(503);
      const {schema,version,made,points}=await r.json();
      return reply(200,{schema,version,made,points});
    }
    if(req.method!=="POST")return reply(405);
    const key=req.headers.get("x-prediction-key")??"";
    if(!/^[a-f0-9]{64}$/.test(key) || await sha(key)!==Deno.env.get("PREDICTION_WRITE_HASH"))return reply(403);
    if(new URL(req.url).searchParams.get("op")==="init"){
      let r=await store("/bucket/"+bucket);
      if(r.status===400 || r.status===404){
        r=await store("/bucket",{id:bucket,name:bucket,public:false,file_size_limit:max+512});
        if(!r.ok)return reply(502);
        r=await store("/bucket/"+bucket);
      }
      return reply(r.ok && (await r.json()).public===false?200:502);
    }
    const n=Number(req.headers.get("content-length"));
    if(!(n>0&&n<=max))return reply(413);
    const {points,version}=await req.json();
    if(!Array.isArray(points)||!points.every(valid)||await sha(JSON.stringify(points))!==version)return reply(400);
    const snapshot={schema:1,version,made:Math.floor(Date.now()/1000),points};
    const r=await store(object,snapshot);
    return r.ok ? reply(200,{version,made:snapshot.made}) : reply(502);
  }catch{return reply(503);}
});
