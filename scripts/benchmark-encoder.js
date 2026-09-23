// Local encoder measurements only: no credentials, network upload, or speed claim.
const fs=require('node:fs'),path=require('node:path'),cp=require('node:child_process'),{performance}=require('node:perf_hooks');
const root=path.resolve(__dirname,'..'),dir=path.join(root,'dist/review/encoder-baseline');fs.mkdirSync(dir,{recursive:true});
const ref=process.argv[2]||'4065c22';
for(const file of ['src.js','package.json'])fs.writeFileSync(path.join(dir,file),cp.execFileSync('git',['show',ref+':helper/'+file],{cwd:root}));
const old=require(path.join(dir,'src.js')).encodePng,now=require('../helper/src').encodePng;
const rows=[];
for(const size of [256,512,1024]){
 const rgba=Buffer.alloc(size*size*4);for(let y=0;y<size;y++)for(let x=0;x<size;x++){let i=(y*size+x)*4;rgba[i]=x%256;rgba[i+1]=y%256;rgba[i+2]=(x*y)%256;rgba[i+3]=x>size/4&&x<size*3/4?255:0;}
 for(const count of [1,12]){let row={size,count};for(const [label,encode] of [['baseline',old],['candidate',now]]){encode(rgba,size,size);let times=[];for(let r=0;r<5;r++){let t=performance.now();for(let i=0;i<count;i++)encode(rgba,size,size);times.push(performance.now()-t);}times.sort((a,b)=>a-b);row[label+'Ms']=Number(times[2].toFixed(2));}row.encodedBytes=now(rgba,size,size).length;rows.push(row);}
}
const report={baselineRef:ref,node:process.version,platform:process.platform,arch:process.arch,method:'Median of five runs after warmup; deterministic RGBA; sequential; local PNG encode only',rows};
fs.writeFileSync(path.join(root,'dist/review/encoder-timings.json'),JSON.stringify(report,null,2)+'\n');console.log(JSON.stringify(report,null,2));
