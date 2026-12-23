import {VectorTile} from "npm:@mapbox/vector-tile@2.0.4";
import Pbf from "npm:pbf@4.0.1";

async function tile(path:string) {
  const r=await fetch("https://tiles.trai.gov.in/idt/data/"+path+".pbf",{
    redirect:"error",signal:AbortSignal.timeout(14000),
    headers:{"User-Agent":"SignalSafe-IDT/1.0 (research; single worker)"}});
  if(r.status===204)return null;
  if(r.status!==200){
    const retry=r.headers.get("retry-after")||"";
    const delay=Number(retry)||Math.ceil((Date.parse(retry)-Date.now())/1000)||0;
    throw Object.assign(Error("TRAI HTTP "+r.status),{delay});
  }
  let bytes=new Uint8Array(await r.arrayBuffer());
  if(bytes[0]===31 && bytes[1]===139)bytes=new Uint8Array(await new Response(
    new Blob([bytes]).stream().pipeThrough(new DecompressionStream("gzip"))).arrayBuffer());
  const layers=Object.values(new VectorTile(new Pbf(bytes)).layers);
  if(layers.length!==1)throw Error("Unexpected tile");
  return layers[0];
}
const host=Deno.env.get("SUPABASE_URL")!;
const admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const token=Deno.env.get("HISTORY_JOB_TOKEN");
async function rpc(op:string,payload:unknown={}) {
  const r=await fetch(host+"/rest/v1/rpc/idt_worker",{method:"POST",
    headers:{apikey:admin,Authorization:"Bearer "+admin,"Content-Type":"application/json"},
    body:JSON.stringify({op,payload})});
  if(!r.ok) {
    const info=await r.json();
    throw Error("Database "+op+" "+r.status+" "+info.code);
  }
  return r.json();
}

function observations(layer:any,path:string,groups:Map<number,Map<number,number[]>>) {
  const [name,,xx,yy]=path.split("/");
  const op="1452".indexOf(name[0]);
  if(op<0)throw Error("Unknown operator");
  const seen=new Set<string>();
  for(let i=0;i<layer.length;i++){
    const f=layer.feature(i),p=f.properties;
    if(f.type!==1)throw Error("Invalid geometry");
    const {x,y}=f.loadGeometry()[0][0], e=f.extent;
    if(x<0||y<0||x>=e||y>=e)continue;
    const tech=p.Technology;
    if(tech!=="4G"&&tech!=="5G")continue;
    const dbm=Number(tech==="5G"?p.ssRsrp:p.rsrp);
    if(!(dbm>=-150&&dbm<=-30))continue;
    const m=String(p.Date??p["\uFEFFDate"]??"").trim().replace(/^'|'$/g,"").trim()
      .match(/^(\d\d?)-(\d\d?)-(\d{4}) (\d\d?):(\d\d):(\d\d)$/);
    if(!m)continue;
    const stamp=Date.UTC(+m[3],+m[2]-1,+m[1],+m[4],+m[5],+m[6])/1000;
    if(stamp<1577836800||stamp>Date.now()/1000+86400)continue;
    const lat=180/Math.PI*Math.atan(Math.sinh(Math.PI*(1-2*(+yy+y/e)/32768)));
    const lng=(+xx+x/e)*360/32768-180;
    if(lat<6||lat>38||lng<68||lng>98)continue;
    const id=JSON.stringify([x,y,stamp,tech,p.rxlev,p.rxqual,p.rxqul,p.rscp,p.ecio,
      p.rsrp,p.rsrq,p.sinr,p.ssRsrp,p.ssRsrq,p.ssSinr,p["DL(Mbps)"],p["UL (Mbps)"]]);
    if(seen.has(id))continue;
    seen.add(id);
    const k=(Math.floor(lat*444)*16000+Math.floor(lng*424)-28000)*8+op*2+Number(tech==="5G");
    if(!groups.has(k))groups.set(k,new Map());
    const times=groups.get(k)!;
    if(!times.has(stamp))times.set(stamp,[]);
    times.get(stamp)!.push(-dbm);
  }
}
function pack(groups:Map<number,Map<number,number[]>>){
  return Array.from(groups,([k,times])=>[k,Array.from(times,([t,a])=>{
    a.sort((a,b)=>a-b);
    const median=(a[(a.length-1)>>1]+a[a.length>>1])/2;
    return String(BigInt(t)*10000000n+BigInt(Math.round(median*10000)));
  })]);
}
const decode=(s:string)=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
async function publish(){
  let after=-1, size=12;
  const chunks=[];
  while(true){
    const page=await rpc("page",{after});
    if(!page.data)break;
    const block=decode(page.data);
    size+=block.length;
    if(size>3900000||page.last<=after)throw Error("Package limit");
    chunks.push(block);
    after=page.last;
  }
  const feed=host+"/functions/v1/coverage-history";
  const auth={"x-job":token!};
  const old=await fetch(feed,{headers:auth});
  if(!old.ok)throw Error("Previous feed unavailable");
  const prev=new Uint8Array(await old.arrayBuffer());
  if(prev.length>size+384||size<28)throw Error("Snapshot regression");
  const version=Math.max(Date.now(),Number(new DataView(prev.buffer).getBigUint64(0))+1);
  const out=new Uint8Array(size+384);
  const view=new DataView(out.buffer);
  view.setBigUint64(0,BigInt(version));
  view.setUint32(8,0x49445431);
  let offset=12;
  for(const c of chunks){out.set(c,offset);offset+=c.length}
  const prior=new DataView(prev.buffer);
  for(let a=12,b=12;a<prev.length-384;a+=16){
    const k=prior.getUint32(a,true);
    while(b<size&&view.getUint32(b,true)<k)b+=16;
    if(b>=size||view.getUint32(b,true)!==k||view.getUint32(b+6,true)<prior.getUint32(a+6,true))
      throw Error("Lost measurements");
  }
  const key=await crypto.subtle.importKey("pkcs8",decode(Deno.env.get("HISTORY_SIGNING_PKCS8")!),
    {name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"},false,["sign"]);
  out.set(new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5",key,out.subarray(0,size))),size);
  const post=await fetch(feed,{method:"POST",headers:auth,body:out});
  if(!post.ok)throw Error("Publish HTTP "+post.status);
  const read=await fetch(feed,{headers:auth});
  const data=new Uint8Array(await read.arrayBuffer());
  if(!read.ok||data.length!==out.length||!out.every((x,i)=>x===data[i]))throw Error("Readback failed");
  await rpc("published",{version,size:data.length});
}
Deno.serve(async req=>{
  if(!token||req.method!=="POST"||req.headers.get("x-job")!==token)return new Response(null,{status:403});
  const cmd=await req.json();
  // Only supported during initial migration. Postgres also locks these
  // operations permanently once the seed count has been verified.
  if(cmd.op==="seed"||cmd.op==="enable"){
    if((await rpc("status")).ready)return new Response(null,{status:409});
    return Response.json(await rpc(cmd.op,cmd.op==="seed"
      ? {jobs:cmd.jobs,cells:cmd.cells,token} : {count:cmd.count}));
  }
  if(cmd.op!=="run")return Response.json(await rpc("status"));
  const batch=await rpc("claim");
  if(!batch.paths)return Response.json({paused:true});
  const done:string[]=[],children:string[]=[],groups=new Map<number,Map<number,number[]>>();
  let path="",delay=0;
  const start=Date.now();
  try{
    for(path of batch.paths){
      if(Date.now()-start>65000)break;
      const layer=await tile(path);
      const [name,z,x,y]=path.split("/");
      if(layer?.length){
        if(+z===15)observations(layer,path,groups);
        else for(let i=0;i<4;i++)children.push([name,+z+1,+x*2+i%2,+y*2+(i>>1)].join("/"));
      }
      done.push(path);
      await new Promise(r=>setTimeout(r,1100));
    }
    path="";
    const changed=await rpc("save",{done,children,cells:pack(groups)});
    if(batch.publish&&(changed||batch.dirty))await publish();
    await rpc("finish");
    return Response.json({tiles:done.length,groups:groups.size,changed});
  }catch(e){
    const reason=String(e).slice(0,80);
    if(/HTTP 40[13]/.test(reason))delay=86400;
    await rpc("failure",{reason,path,delay:Math.max(delay,Number((e as any).delay)||0)});
    return Response.json({error:reason},{status:503});
  }
});
