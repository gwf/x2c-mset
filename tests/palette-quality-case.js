async page=>{
 const root='/Users/gary/Git/x2c-ux/mandelbrot/builds/palette-recoloring-20261205',results=[];
 const context=await page.context().browser().newContext({viewport:{width:766,height:510},deviceScaleFactor:1});
 const p=await context.newPage(),errors=[];p.on('pageerror',e=>errors.push(e.message));
 await p.addInitScript(()=>{const Native=window.Worker;window.workerRequests=0;window.Worker=class extends Native{postMessage(...args){window.workerRequests++;return super.postMessage(...args);}};});
 const wait=async()=>{await p.waitForFunction(()=>performance.getEntriesByName('still-done').length>0,null,{timeout:60000});await p.waitForTimeout(250);};
 const capture=()=>p.evaluate(()=>Array.from(document.querySelector('canvas').getContext('2d').getImageData(0,0,766,510).data));
 const replay=()=>p.evaluate(()=>{
  const api=window.mandelbrotPalette,c=document.querySelector('canvas'),ctx=c.getContext('2d'),before=ctx.getImageData(0,0,c.width,c.height).data,state=api.diagnostics();
  api.replaySamePalette();const after=ctx.getImageData(0,0,c.width,c.height).data;let maximum=0,changed=0;
  for(let i=0;i<before.length;i++){const d=Math.abs(before[i]-after[i]);maximum=Math.max(maximum,d);if(d)changed++;}
  return {maximum,changed,fading:state.fading,state:api.diagnostics()};
 });
 try{
  for(const blur of [100,50,200]){
   await p.goto('http://127.0.0.1:4415/candidate/still.html?fullscreen=1&iterations=512&test&blur='+blur+'#view=-0.6789885087176368,0.3422573003072447,12.67636563576087');await wait();
   let r=await replay();if(r.maximum)throw Error('Cold replay changed pixels: '+JSON.stringify({blur,...r}));results.push({blur,stage:'cold',...r});
   await p.mouse.move(383,255);await p.mouse.wheel(0,-300);await p.waitForFunction(()=>window.mandelbrotPalette.diagnostics().fading);
   r=await replay();if(r.maximum)throw Error('Fade replay changed pixels: '+JSON.stringify({blur,...r}));results.push({blur,stage:'active-fade',...r});await wait();
   await p.mouse.wheel(0,600);await wait();r=await replay();if(r.maximum)throw Error('Zoom-out reuse replay changed pixels: '+JSON.stringify({blur,...r}));results.push({blur,stage:'zoom-out',...r});
   await p.mouse.down();await p.mouse.move(463,280,{steps:12});await p.mouse.up();await wait();r=await replay();if(r.maximum)throw Error('Pan replay changed pixels: '+JSON.stringify({blur,...r}));results.push({blur,stage:'pan',...r});
   const before=await capture(),requests=await p.evaluate(()=>window.workerRequests),generation=await p.evaluate(()=>window.mandelbrotPalette.diagnostics().generation);
   for(const phase of [90,355,0]){
    const n=await p.evaluate(()=>window.mandelbrotPalette.diagnostics().recolors);await p.evaluate(phase=>window.mandelbrotPalette.setPalette({seed:0,stops:12,contrast:100,phase}),phase);await p.waitForFunction(n=>window.mandelbrotPalette.diagnostics().recolors>n,n);
   }
   const after=await capture();let maximum=0;for(let i=0;i<before.length;i++)maximum=Math.max(maximum,Math.abs(before[i]-after[i]));
   if(maximum||requests!==await p.evaluate(()=>window.workerRequests)||generation!==await p.evaluate(()=>window.mandelbrotPalette.diagnostics().generation))throw Error('Palette round trip restarted work or changed reused pixels at blur '+blur);
  }
  await p.goto('http://127.0.0.1:4415/candidate/still.html?fullscreen=1&iterations=512&test#view=-0.6789885087176368,0.3422573003072447,12.67636563576087');await wait();const cold=await capture();
  const reference=await context.newPage();await reference.goto('http://127.0.0.1:4415/baseline/still.html?fullscreen=1&iterations=512#view=-0.6789885087176368,0.3422573003072447,12.67636563576087');await reference.waitForFunction(()=>performance.getEntriesByName('still-done').length>0);const expected=await reference.evaluate(()=>Array.from(document.querySelector('canvas').getContext('2d').getImageData(0,0,766,510).data));let maximum=0;for(let i=0;i<cold.length;i++)maximum=Math.max(maximum,Math.abs(cold[i]-expected[i]));if(maximum)throw Error('The unmodified palette differs from b7df347');await reference.close();
  const colorReference=await p.evaluate(async()=>{
   const {PaletteImages}=await import('/candidate/palette-images.js'),cache=new PaletteImages({seed:0,stops:12,contrast:100,phase:0}),worker=new Worker('/palette-reference-worker.js',{type:'module'}),result=[];
   for(const seed of [0,123456])for(const stops of [2,12,24])for(const contrast of [50,100,175])for(const phase of [0,1,90,355])for(const cycles of [1,2,10]){
    const palette={seed,stops,contrast,phase,cycles},values=new Float32Array(4096);for(let i=0;i<values.length;i++)values[i]=i%17===0?-1:Math.fround(i*15.731+(i%11)/13);
    const actual=new Uint8Array(cache.colors(values,palette).buffer),expected=await new Promise(resolve=>{worker.onmessage=e=>resolve(e.data);worker.postMessage({values,palette},[values.buffer]);});let maximum=0;for(let i=0;i<actual.length;i++)maximum=Math.max(maximum,Math.abs(actual[i]-expected[i]));if(maximum)throw Error('Palette formula differs from the WASM colorizer: '+JSON.stringify({palette,maximum}));result.push({palette,maximum});
   }worker.terminate();return {cases:result.length,samples:result.length*4096,maximum:0};
  });
  if(errors.length)throw Error(errors.join(';'));
  return {results,unchangedBaselinePixels:true,noOrbitsOnPaletteChange:true,colorReference,errors};
 }catch(error){await p.screenshot({path:root+'/quality-failure.png'});throw error;}finally{await context.close();}
}
