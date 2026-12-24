"""Compare cast-every-corner with face reuse: work done, estimated 68000 fps, wrong corners.
Setup: pip install playwright (uses your installed Chrome). Run: python tools/measure_reuse.py"""
import asyncio
from pathlib import Path
PAGE=(Path(__file__).resolve().parent.parent/"prototype"/"index.html").as_uri()
from playwright.async_api import async_playwright
JS='''()=>{const T=__t,o=T.o,out=[];o.bots=false;const cy=()=>{const [r,s,e,t,f,c,g]=T.stat();return r*350+s*70+e*350+t*120+f*700+c*100+g*40};
const run=(name,re,e,c,fps)=>{o.reuse=re;T.knob(e,c);let A=[0,0,0,0,0,0,0,0],C=0,mx=0,bad=0,tot=0,wf=0,ms=0,pers=0,prev=new Set();const M=300;
 for(let n=0;n<M+3;n++){for(let q=0;q<Math.round(60/fps);q++)T.step();const t0=performance.now();T.render();ms+=performance.now()-t0;if(n<3)continue;const st=T.stat();st.forEach((v,i)=>A[i]+=v/M);C+=cy()/M;mx=Math.max(mx,cy());
  let b=0;const now=new Set();for(let j=0;j<25;j++)for(let i=0;i<37;i++){tot++;if(T.truth(i,j)!==T.cI[j*37+i]){b++;now.add(j*37+i);if(prev.has(j*37+i))pers++}}prev=now;bad+=b;if(b>9)wf++}
 out.push([name,'rays '+A[0].toFixed(0),'steps '+(A[1]/A[0]).toFixed(1),'edges '+A[2].toFixed(0),'faces '+A[4].toFixed(0),'culled '+A[5].toFixed(0),'fills '+A[6].toFixed(0),'fps '+(7.67e6/C).toFixed(1),'worst '+(7.67e6/mx).toFixed(1),'wrong% '+(100*bad/tot).toFixed(3),'frames>1%wrong '+wf,'persist '+(pers/Math.max(1,bad)).toFixed(2),'ms '+(ms/M).toFixed(2)].join('  '))};
run('old',false,1,8,12);run('reuse sib c8',true,1,8,12);run('reuse nosib c8',true,0,8,12);run('sib c16',true,1,16,12);run('nosib c16',true,0,16,12);run('nosib c32',true,0,32,12);run('sib none',true,1,999,12);run('nosib c16 8fps',true,0,16,8);return out.join('\\n')}'''
async def m():
 async with async_playwright() as p:
  b=await p.chromium.launch(channel='chrome');g=await b.new_page(viewport={'width':400,'height':860})
  g.on('pageerror',lambda e:print('ERR',e))
  await g.goto(PAGE,wait_until='domcontentloaded');await g.wait_for_timeout(300)
  print(await g.evaluate(JS))
asyncio.run(m())
