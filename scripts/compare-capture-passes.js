// Replay identical real Studio passes through baseline/current math, without recapture drift.
const fs=require('node:fs'),path=require('node:path'),cp=require('node:child_process');
const {read}=require('./inspect-review-pngs');
const {encodePng}=require('../helper/src');
const root=path.resolve(__dirname,'..'),dir=path.join(root,'dist/review/replay');fs.mkdirSync(dir,{recursive:true});
const baselineRef=process.argv[2]||'4065c22';
fs.writeFileSync(path.join(dir,'Baseline.luau'),cp.execFileSync('git',['show',baselineRef+':src/CaptureMath.luau'],{cwd:root}));
const base=path.join(root,'dist/review/exports/Review diagnostics');
const rows=[];
for(const name of ['Package','Neon with holes']){
 const passes=['linearWhite','linearBlack','gradedSubject','gradedPlate'].map(p=>read(path.join(base,name+'-'+p+'.png')));
 const {w,h}=passes[0];const text=passes.map((p,i)=>`local b${i}=buffer.fromstring("${Array.from(p.rgba,x=>'\\x'+x.toString(16).padStart(2,'0')).join('')}")`).join('\n');
 const script=`local old=require('./Baseline')\nlocal new=require('../../../src/CaptureMath')\n${text}\nlocal t=os.clock()\nlocal a=old.reverseBlend(b0,b1,b2,${w},${h},b3)\nprint((os.clock()-t)*1000)\nt=os.clock()\nlocal b=new.reverseBlend(b0,b1,b2,${w},${h},b3)\nprint((os.clock()-t)*1000)\nfor _,buf in {a,b} do local hex={} for i=0,buffer.len(buf)-1 do hex[i+1]=string.format('%02x',buffer.readu8(buf,i)) end print(table.concat(hex)) end\n`;
 fs.writeFileSync(path.join(dir,'replay.luau'),script);
 const result=cp.execFileSync(process.env.LUAU||'luau',['replay.luau'],{cwd:dir,maxBuffer:128*1024*1024,encoding:'utf8'}).trim().split('\n');
 const stats={name,width:w,height:h,baselineMs:Number(result[0]),candidateMs:Number(result[1])};
 for(let j=0;j<2;j++) {const rgba=Buffer.from(result[j+2],'hex');if(rgba.length!==w*h*4)throw Error('Bad replay size');let weak=0,visible=0;for(let i=3;i<rgba.length;i+=4){if(rgba[i]>0)visible++;if(rgba[i]>0&&rgba[i]<=8)weak++;}const label=j?'candidate':'baseline';stats[label]={visiblePixels:visible,weakAlphaPixels:weak};fs.writeFileSync(path.join(dir,name+'-'+label+'.png'),encodePng(rgba,w,h));}
 rows.push(stats);
}
fs.writeFileSync(path.join(dir,'comparison.json'),JSON.stringify({baselineRef,rows},null,2)+'\n');console.log(JSON.stringify(rows,null,2));
