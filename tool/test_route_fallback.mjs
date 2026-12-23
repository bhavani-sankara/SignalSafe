import assert from "node:assert/strict";
import {fromGeoapify,routingUrl} from "../supabase/functions/route/fallback.ts";
const stops=[[78,17],[78.1,17.2],[78.2,17.3]];
const payload={features:[{geometry:{type:"MultiLineString",coordinates:[stops.slice(0,2),stops.slice(1)]},
 properties:{distance:42000,time:3200,legs:[0,1].map(()=>({steps:[{distance:21000,instruction:{text:"Continue"}}]}))}}]};
const url=routingUrl("https://example.org","test",stops,"car",["tollways","ferries"]);
assert.equal(url.searchParams.get("mode"),"drive");
assert.equal(url.searchParams.get("waypoints"),"17,78|17.2,78.1|17.3,78.2");
assert.equal(url.searchParams.get("avoid"),"tolls|ferries");
const parsed=fromGeoapify(payload,stops,[]);
assert.deepEqual(parsed.snapped,[{lat:17.2,lng:78.1}]);
assert.equal(parsed.routes[0].durationMin,53);
assert.deepEqual(parsed.routes[0].points.at(-1),[17.3,78.2]);
assert.throws(()=>fromGeoapify(payload,stops.slice(1),[]));
assert.throws(()=>fromGeoapify(payload,stops.toReversed(),[]));
payload.features[0].properties.toll=true;
assert.throws(()=>fromGeoapify(payload,stops,["tollways"]));
let handler, calls=[];
globalThis.Deno={env:{get:k=>k.endsWith("_URL")?"https://example.org":"test"},serve:f=>handler=f};
await import("../supabase/functions/route/index.ts");
const request=(options={})=>new Request("https://example.org",{method:"POST",body:JSON.stringify({from:{lng:78,lat:17},to:{lng:78.2,lat:17.3},stops:[{lat:17.2,lng:78.1}],...options})});
function mock(status){
 globalThis.fetch=async u=>{
   if(String(u).includes("take_api_calls"))return Response.json(null);
   calls.push(String(u));
   if(String(u).includes("routing?"))return Response.json(payload);
   if(!status)throw Error("Connection refused");
   return new Response("",{status});
 };
}
for(const status of [0,502,429]){
 mock(status);
 const r=await handler(request());
 assert.equal(r.status,200);
 assert.equal((await r.json()).provider,"Geoapify");
}
mock(404);
assert.equal((await handler(request())).status,404);
assert.equal(calls.length,7);
const checks = [];
globalThis.fetch = async (u, init) => {
  if (String(u).includes("take_api_calls")) {
    checks.push(...JSON.parse(init.body).checks);
    return Response.json(null);
  }
  calls.push(String(u));
  if (String(u).includes("/directions/")) return new Response("",{status:502});
  return Response.json(payload);
};
for (const mode of ["motorcycle","scooter","transit"]) {
  const before = calls.length;
  const response = await handler(request(mode === "transit" ? {mode, stops:[]} : {mode}));
  assert.equal(response.status, 200);
  const data = await response.json();
  assert.equal(data.mode, mode);
  assert.equal(calls.length, before + (mode === "transit" ? 2 : 1));
  assert.equal(new URL(calls[before]).searchParams.get("mode"), mode);
  if (mode === "transit") {
    assert.equal(new URL(calls.at(-1)).searchParams.get("mode"), "approximated_transit");
    assert.equal(new URL(calls.at(-1)).searchParams.get("details"), "instruction_details");
    assert.equal(data.itinerary,null);
    assert.ok(!data.routes);
  }
}
assert.ok(!checks.some(c => c.bucket === "budget:ors-directions"));
assert.equal(checks.filter(c => c.bucket === "budget:geoapify").length,6);
payload.features[0].properties.legs[1].steps[0].instruction={type:"Transit",text:"Take bus 10"};
const transit = await handler(request({mode:"transit",stops:[]}));
assert.equal(transit.headers.get("Cache-Control"),"no-store");
assert.deepEqual((await transit.json()).itinerary.steps.at(-1),{text:"Take bus 10",ride:true});
const fetchWithRoutes = globalThis.fetch;
globalThis.fetch = async (url, init) => new URL(url).searchParams.get("mode") === "transit"
  ? new Response("", {status: 404}) : fetchWithRoutes(url, init);
const estimated = await handler(request({mode:"transit",stops:[]}));
assert.equal((await estimated.json()).itinerary.estimated, true);
globalThis.fetch = fetchWithRoutes;
for (const mode of ["bike","bicycle"]) {
  const response = await handler(request({mode}));
  assert.match(calls.at(-2),/directions\/cycling-regular\//);
  assert.equal(new URL(calls.at(-1)).searchParams.get("mode"),"bicycle");
  assert.equal((await response.json()).mode,"bicycle");
}
const before = calls.length;
for (const options of [{mode:"bus"}, {mode:"transit"}, {mode:"scooter",avoid:["tollways"]},
  {mode:"motorcycle",avoid:["highways"]}]) {
  assert.equal((await handler(request(options))).status,400);
}
assert.equal(calls.length,before);
console.log("Independent road profiles, transit-only instructions and quota checks passed");
console.log("Fallback contract, outage, quota, stops and no-route checks passed");
