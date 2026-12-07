async page=>{
 const context=await page.context().browser().newContext({viewport:{width:766,height:510},deviceScaleFactor:1});
 const p=await context.newPage(),errors=[];p.on('pageerror',e=>errors.push(e.message));
 await p.addInitScript(()=>{const Native=window.Worker;window.workerRequests=0;window.Worker=class extends Native{postMessage(...args){window.workerRequests++;return super.postMessage(...args);}};});
 try{
  await p.goto('http://127.0.0.1:4415/candidate/still.html?fullscreen=1&iterations=512&test#view=-0.6789885087176368,0.3422573003072447,12.67636563576087');
  await p.waitForFunction(()=>performance.getEntriesByName('still-done').length>0,null,{timeout:30000});
  await p.waitForTimeout(500);
  const before=await p.evaluate(()=>({state:window.mandelbrotPalette.diagnostics(),requests:window.workerRequests}));
  const original=await p.locator('canvas').screenshot();
  await p.evaluate(()=>window.mandelbrotPalette.setPalette({seed:0,stops:12,contrast:100,phase:90}));
  await p.waitForFunction(()=>window.mandelbrotPalette.diagnostics().recolors===1);
  const after=await p.evaluate(()=>({state:window.mandelbrotPalette.diagnostics(),requests:window.workerRequests}));
  await p.screenshot({path:'/Users/gary/Git/x2c-ux/mandelbrot/builds/palette-recoloring-20261205/recolored.png'});
  if(before.requests!==after.requests||before.state.sampleJobs!==after.state.sampleJobs||before.state.generation!==after.state.generation)throw Error('Palette change restarted numerical work');
  await p.evaluate(()=>window.mandelbrotPalette.setPalette({seed:0,stops:12,contrast:100,phase:0}));
  await p.waitForFunction(()=>window.mandelbrotPalette.diagnostics().recolors===2);
  const restored=await p.locator('canvas').screenshot();
  if(!original.equals(restored))throw Error('Returning to the original palette changed the image');
  if(errors.length)throw Error(errors.join(';'));
  return {before,after,restoredIdentical:true,errors};
 }catch(error){await p.screenshot({path:'/Users/gary/Git/x2c-ux/mandelbrot/builds/palette-recoloring-20261205/failure.png'});throw error;}finally{await context.close();}
}
