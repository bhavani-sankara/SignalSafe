// node --experimental-strip-types tool/test_history_regions.mjs
import assert from "node:assert/strict";
import { build, predict, region } from "../supabase/functions/history-regions/model.ts";
const g=7600*16000+5300;
const id=region(g);
const rows=[];
for(let i=0;i<16;i++)for(let j=0;j<16;j++){
  if(i===8&&j===8)continue;
  const grid=g+i*16000+j;
  for(const [layer,value] of [[0,-800],[1,(i+j)%2?-770:-1200]]){
    const b=Buffer.alloc(16);
    b.writeUInt32LE(grid*8+layer); b.writeInt16LE(value,4);
    b.writeUInt32LE(1,6);b.writeUInt16LE(20100,10);b.writeUInt16LE(20100,12);b.writeUInt16LE(1,14);
    rows.push(b);
  }
}
const raw=Buffer.concat(rows);
const {data,metrics}=build(raw,id);
assert.equal(metrics.accepted,1);
assert.equal(metrics.scores[0].accuracy,100);
assert.equal(metrics.scores[1].pass,false);
assert.equal(metrics.measured,510);
assert.equal(predict(new Map([[g+1,-800],[g+16000,-800],[g+16001,-800]]),g,true),null);
assert.equal(predict(new Map([[g+1,-800],[g+16000,-800],[g+16001,-800]]),g),-800);
const records=new Map();
const output=Buffer.from(data);
for(let i=4;i<data.length;i+=16)records.set(output.readUInt32LE(i),output.subarray(i,i+16));
for(const row of rows)assert.deepEqual(records.get(row.readUInt32LE()),row);
const missing=(g+8*16000+8)*8;
assert.equal(records.get(missing).readUInt32LE(6),0);
assert.equal(records.has(missing+1),false);
assert.throws(()=>build(raw,id+1));
assert.throws(()=>build(data.slice(4),id)); // predicted rows cannot become training data
assert.equal(build(raw.slice(0,16),id).metrics.estimated,0);
console.log("Passed regional isolation, blocked validation, sparse and mixed-signal abstention, no feedback and measured precedence");
