async page=>{
 const context=await page.context().browser().newContext({viewport:{width:766,height:510},deviceScaleFactor:1,recordVideo:{dir:'/Users/gary/Git/x2c-ux/mandelbrot/builds/palette-recoloring-20261205/motion',size:{width:766,height:510}}});
 const p=await context.newPage(),errors=[];p.on('pageerror',e=>errors.push(e.message));
 const wait=async()=>{await p.waitForFunction(()=>performance.getEntriesByName('still-done').length>0,null,{timeout:60000});await p.waitForTimeout(300);};
 const cdp=await context.newCDPSession(p),samples=[];
 const sample=async stage=>{
  const maximum=await p.evaluate(()=>{const api=window.mandelbrotPalette,c=document.querySelector('canvas'),ctx=c.getContext('2d'),before=ctx.getImageData(0,0,c.width,c.height).data;api.replaySamePalette();const after=ctx.getImageData(0,0,c.width,c.height).data;let maximum=0;for(let i=0;i<before.length;i++)maximum=Math.max(maximum,Math.abs(before[i]-after[i]));return maximum;});
  if(maximum)throw Error('Recolor changed the image at '+stage+': '+maximum);
  await cdp.send('HeapProfiler.collectGarbage');samples.push({stage,maximum,heap:await cdp.send('Runtime.getHeapUsage'),state:await p.evaluate(()=>window.mandelbrotPalette.diagnostics())});
 };
 const recolor=async phase=>{if(await p.evaluate(phase=>window.mandelbrotPalette.diagnostics().palette.phase===phase,phase))return;const n=await p.evaluate(()=>window.mandelbrotPalette.diagnostics().recolors);await p.evaluate(phase=>window.mandelbrotPalette.setPalette({seed:0,stops:12,contrast:100,phase}),phase);await p.waitForFunction(n=>window.mandelbrotPalette.diagnostics().recolors>n,n);};
 try{
  await p.goto('http://127.0.0.1:4415/candidate/still.html?fullscreen=1&iterations=512&test#view=-0.6789885087176368,0.3422573003072447,12.67636563576087');await wait();await sample('initial');
  for(let i=0;i<30;i++){
   await p.mouse.move(300,250);await p.mouse.down();await p.mouse.move(332,250,{steps:4});await p.mouse.up();await wait();
   if(i%5===4){await sample('pan-'+(i+1));await recolor(i%2?90:0);}
  }
  for(let i=0;i<10;i++){await p.mouse.move(380,250);await p.mouse.wheel(0,i%2?600:-600);await wait();if(i%2)await sample('zoom-cycle-'+(i+1));}
  await p.setViewportSize({width:960,height:680});await wait();await recolor(0);await sample('resize');
  if(await p.evaluate(()=>!!window.mandelbrotControls))await p.evaluate(()=>window.mandelbrotControls.home());
  else {await p.locator('.footer-zone').hover();await p.locator('#home').click();}await p.waitForTimeout(100);await recolor(90);await wait();await sample('home');
  if(errors.length)throw Error(errors.join(';'));return {samples,errors};
 }catch(error){return {samples,errors:[...errors,error.message],failed:true};}finally{await context.close();}
}
