import {build} from "./model.ts";
const base=Deno.env.get("SUPABASE_URL")!;
const admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const token=Deno.env.get("HISTORY_JOB_TOKEN");
const headers={apikey:admin,Authorization:"Bearer "+admin};
const decode=(s:string)=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
async function rpc(op:string,p:unknown={}){
  const r=await fetch(base+"/rest/v1/rpc/idt_region_job",{method:"POST",
    headers:{...headers,"Content-Type":"application/json"},body:JSON.stringify({op,p})});
  if(!r.ok)throw Error("Region RPC "+op+" "+r.status);
  return r.json();
}
Deno.serve(async req=>{
  if(!token||req.method!=="POST"||req.headers.get("x-job")!==token)return new Response(null,{status:403});
  if((await req.json()).op==="status")return Response.json(await rpc("status"));
  const job=await rpc("claim");
  if(!job.id)return Response.json({idle:true});
  const {id,revision}=job;
  try{
    const {data,metrics}=build(decode(job.data),id);
    const compressed=new Uint8Array(await new Response(new Blob([data]).stream()
      .pipeThrough(new CompressionStream("gzip"))).arrayBuffer());
    const version=Math.max(Date.now(),Number(job.version)+1);
    const size=16+compressed.length;
    if(size+384>3900000||data.length>16000000)throw Error("Region too large");
    const out=new Uint8Array(size+384), view=new DataView(out.buffer);
    view.setBigUint64(0,BigInt(version));view.setUint32(8,0x52474e31);view.setUint32(12,id);
    out.set(compressed,16);
    const key=await crypto.subtle.importKey("pkcs8",decode(Deno.env.get("HISTORY_SIGNING_PKCS8")!),
      {name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"},false,["sign"]);
    out.set(new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5",key,out.subarray(0,size))),size);
    const url=base+"/storage/v1/object/signalsafe-history-v1/region-"+id+".bin";
    const post=await fetch(url,{method:"POST",headers:{...headers,"x-upsert":"true",
      "Content-Type":"application/octet-stream","Cache-Control":"no-store"},body:out});
    await post.body?.cancel();
    if(!post.ok)throw Error("Region upload "+post.status);
    const r=await fetch(url,{headers});
    const check=new Uint8Array(await r.arrayBuffer());
    if(!r.ok||check.length!==out.length||!out.every((b,i)=>check[i]===b))throw Error("Readback failed");
    await rpc("done",{id,revision,version,bytes:out.length,metrics});
    return Response.json({id,bytes:out.length,measured:metrics.measured,estimated:metrics.estimated});
  }catch(e){
    await rpc("error",{id,error:String(e)});
    return Response.json({failed:id},{status:503});
  }
});
