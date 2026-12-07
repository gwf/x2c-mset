async page=>{
 const context=await page.context().browser().newContext({viewport:{width:766,height:510}}),p=await context.newPage(),errors=[];
 p.on('pageerror',e=>errors.push(e.message));
 try{
  await p.goto('http://127.0.0.1:4415/candidate/still.html?fullscreen=1&iterations=65536&test#view=-0.12746836551949167,0.8781119215170081,1969.0006465115298');
  await p.waitForFunction(()=>window.mandelbrotPalette?.diagnostics().sampleJobs>5);
  const result=await p.evaluate(async()=>{
   const api=window.mandelbrotPalette,before=api.diagnostics();
   api.setPalette({seed:123456,stops:24,contrast:175,phase:90});
   await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
   const after=api.diagnostics();if(after.generation!==before.generation||after.recolors!==1)throw Error('Palette restarted the active view');return {before,after};
  });
  await p.waitForFunction(()=>performance.getEntriesByName('still-done').length>0,null,{timeout:120000});
  const replay=await p.evaluate(()=>{
   const api=window.mandelbrotPalette,c=document.querySelector('canvas'),ctx=c.getContext('2d'),before=ctx.getImageData(0,0,c.width,c.height).data;
   api.replaySamePalette();const after=ctx.getImageData(0,0,c.width,c.height).data;let maximum=0;for(let i=0;i<before.length;i++)maximum=Math.max(maximum,Math.abs(before[i]-after[i]));return maximum;
  });
  if(replay)throw Error('In-flight worker replies retained old palette colors');
  if(errors.length)throw Error(errors.join(';'));return {result,maximumReplayDifference:replay,errors};
 }finally{await context.close();}
}
