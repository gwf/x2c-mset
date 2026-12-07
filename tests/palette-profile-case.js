async page=>{
 const o=CASE,context=await page.context().browser().newContext({viewport:{width:2056,height:1329},deviceScaleFactor:2});
 const p=await context.newPage(),errors=[];p.on('pageerror',e=>errors.push(e.message));
 await p.addInitScript(()=>{const Native=window.Worker;window.workerRequests=0;window.activeJobs=0;window.Worker=class extends Native{constructor(...a){super(...a);this.addEventListener('message',()=>window.activeJobs--);}postMessage(...a){if(!a[0]?.releaseOrbits){window.workerRequests++;window.activeJobs++;}return super.postMessage(...a);}};});
 const wait=async(pause=true)=>{await p.waitForFunction(()=>performance.getEntriesByName('still-done').length>0&&window.activeJobs===0,null,{timeout:120000});if(pause)await p.waitForTimeout(250);};
 const flush=()=>p.evaluate(()=>{document.querySelector('canvas').getContext('2d').getImageData(0,0,1,1);return performance.now();});
 const stats=()=>p.evaluate(()=>({requests:window.workerRequests,state:window.mandelbrotPalette?.diagnostics()}));
 try{
  const start=Date.now();await p.goto('http://127.0.0.1:4415/'+o.variant+'/still.html?fullscreen=1&iterations='+o.iterations+'&test#view='+o.view);await wait();const initialMs=Date.now()-start;
  const cdp=await context.newCDPSession(p);await cdp.send('HeapProfiler.collectGarbage');const heapBefore=await cdp.send('Runtime.getHeapUsage');
  const before=await stats();const controls=await p.evaluate(()=>!!window.mandelbrotControls);
  if(!controls){await p.locator('.footer-zone').hover();await p.locator('.frame-palette').focus();}
  const paletteStart=await p.evaluate(()=>performance.now());if(controls)await p.evaluate(()=>window.mandelbrotControls.rotate(5));else await p.locator('.frame-palette').press('ArrowRight');
  if(o.variant==='candidate')await p.waitForFunction(()=>window.mandelbrotPalette.diagnostics().recolors>0&&!window.mandelbrotPalette.diagnostics().palettePending);else await wait(false);
  const paletteMs=await flush()-paletteStart,after=await stats();await wait();await cdp.send('HeapProfiler.collectGarbage');const heapAfter=await cdp.send('Runtime.getHeapUsage');
  const image=await p.evaluate(async()=>{const c=document.querySelector('canvas'),b=c.getContext('2d').getImageData(0,0,c.width,c.height).data;return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',b)),v=>v.toString(16).padStart(2,'0')).join('');});
  const recovery={};
  for(const input of ['pan','zoom']){
   const last=await p.evaluate(()=>performance.now());
   if(input==='pan'){await p.mouse.move(1028,660);await p.mouse.down();await p.mouse.move(1060,660);await p.mouse.up();}else{await p.mouse.move(1028,660);await p.mouse.wheel(0,-600);}
   await wait(false);recovery[input]=await flush()-last;await wait();
  }
  const final=await stats();
  if(o.variant==='candidate'&&(before.requests!==after.requests||before.state.samplePoints!==after.state.samplePoints||before.state.generation!==after.state.generation))throw Error('Palette change restarted sampling');
  if(errors.length)throw Error(errors.join(';'));
  return {options:o,initialMs,paletteMs,before,after,recovery,heapBefore,heapAfter,final,image,errors};
 }catch(error){await p.screenshot({path:'/Users/gary/Git/x2c-ux/mandelbrot/builds/palette-recoloring-20261205/profile-failure.png'});throw error;}finally{await context.close();}
}
