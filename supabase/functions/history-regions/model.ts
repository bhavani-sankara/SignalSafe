// IDT grid cells are about 250 m. No cross-region or cross-layer training.
export const region=(g:number)=>Math.floor(g/16000/888)*100+Math.floor((g%16000+28000)/848);
const block=(g:number)=>Math.floor(g/32000)*8000+Math.floor((g%16000)/2);
const band=(v:number)=>v>=-950?2:v>=-1100?1:0;
const offsets=[-16000,16000,-1,1,-16001,-15999,15999,16001,-32000,32000,-2,2];

export function predict(train:Map<number,number>,g:number,holdout=false){
  // Distance-weighted 3-NN. Require at least one directly adjacent cell,
  // consistent signal class and a maximum spread of 12 dB.
  let n=0,sum=0,weight=0,lo=0,hi=-2000;
  for(let i=0;i<offsets.length;i++){
    if(i===4&&!n)return null;
    const other=g+offsets[i];
    if(holdout&&block(other)===block(g))continue;
    const v=train.get(other);
    if(v===undefined)continue;
    const w=i<4?1:i<8?Math.SQRT1_2:0.5;
    lo=Math.min(lo,v);hi=Math.max(hi,v);
    if(hi-lo>120||band(hi)!==band(lo))return null;
    sum+=v*w;weight+=w;
    if(++n===3)return Math.round(sum/weight);
  }
  return null;
}
export function build(raw:Uint8Array,id:number){
  const rows=new Map<number,Uint8Array>();
  const layers=Array.from({length:8},()=>new Map<number,number>());
  if(!raw.length||raw.length%16)throw Error("Invalid measurement block");
  const input=new DataView(raw.buffer,raw.byteOffset,raw.length);
  for(let i=0;i<raw.length;i+=16){
    const k=input.getUint32(i,true),g=Math.floor(k/8);
    if(region(g)!==id||!input.getUint32(i+6,true)||rows.has(k))throw Error("Invalid cell");
    rows.set(k,raw.subarray(i,i+16));
    layers[k%8].set(g,input.getInt16(i+4,true));
  }
  const measured=rows.size;
  const scores=layers.map((train,layer)=>{
    const blocks=new Set<number>();
    let count=0,right=0,error=0,filled=0;
    // Mask the entire target's 2x2 block for each prediction. Neighbours
    // are always measured. Predictions never enter training or validation.
    for(const [g,actual] of train){
      const value=predict(train,g,true);
      if(value===null)continue;
      blocks.add(block(g)); count++; error+=Math.abs(value-actual);
      if(band(value)===band(actual))right++;
    }
    const accuracy=count?Math.floor(right*100/count):0;
    const mae=count?error/(10*count):null;
    const pass=count>=40&&blocks.size>=12&&accuracy>=80&&mae!==null&&mae<=8;
    if(pass){
      const tried=new Set<number>();
      for(const g of train.keys())for(const delta of offsets.slice(0,4)){
        const target=g+delta,k=target*8+layer;
        if(rows.has(k)||region(target)!==id||tried.has(target))continue;
        tried.add(target);
        const v=predict(train,target);
        if(v===null)continue;
        const row=new Uint8Array(16),view=new DataView(row.buffer);
        view.setUint32(0,k,true);view.setInt16(4,v,true);
        // Zero samples marks an estimate. Accuracy is a validation metric,
        // never a probability for an individual location.
        view.setUint16(10,accuracy,true);
        rows.set(k,row);filled++;
      }
    }
    return {layer,train:train.size,count,blocks:blocks.size,accuracy,mae,pass,filled};
  });
  const data=new Uint8Array(4+16*rows.size);
  data.set([73,68,84,49]);
  let i=4;
  for(const key of [...rows.keys()].sort((a,b)=>a-b)){
    data.set(rows.get(key)!,i);i+=16;
  }
  return {data,metrics:{model:"knn3-v1",scores,measured,estimated:rows.size-measured,
    tested:scores.filter(s=>s.train>0).length,accepted:scores.filter(s=>s.pass).length}};
}
