// Compare the shipped projectors at identical poses with a single settled RGBA grid.
const assert = require('node:assert/strict');
const {installFidelityMeter} = require('./gesture-fidelity.cjs');
const {chromium} = require('playwright');
const [sharedURL, frozenURL] = process.argv.slice(2);
assert.ok(sharedURL && frozenURL, 'Supply the shared and frozen viewer URLs');
const view = '#view=-0.6445365216307005,0.4238504960836727,349897759.4806196&palette=1740915533,0,3,3,67,144,118';

async function expose(page, name, exports) {
  await page.route('**/'+name+'.js*', async route => {
    const response = await route.fetch();
    let body = await response.text();
    if (name==='shared') {
      const gate='  if (projector?.draw(ctx, fade, newPass))';
      assert.ok(body.includes(gate));
      body=body.replace(gate,'  if (window.recordFineGrid) { recordFineGrid(); return; }\n'+gate);
    }
    await route.fulfill({response, body:body+'\nwindow.gridProbe={'+exports+'};'});
  });
}
async function installMeter(page) {
  await page.addInitScript(installFidelityMeter);
  await page.addInitScript(() => {
    const crop = new OffscreenCanvas(256,256).getContext('2d',{willReadFrequently:true});
    window.sampleCrop = (canvas,x,y,scale) => {
      crop.drawImage(canvas,640,384,256,256,0,0,256,256);
      return {pixels:crop.getImageData(0,0,256,256).data, cam:[-x,-y,1/scale]};
    };
    window.digest = async rgba => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',rgba)),
      b=>b.toString(16).padStart(2,'0')).join('');
  });
}
(async () => {
  const browser = await chromium.launch({channel:'chrome'});
  try {
    const options = {viewport:{width:768,height:512},deviceScaleFactor:2};
    const shared = await browser.newPage(options);
    const frozen = await browser.newPage(options);
    for (const page of [shared, frozen]) await installMeter(page);
    await expose(shared,'shared','core,createProjector');
    await expose(frozen,'still','project,screen,paletteImages');
    await shared.goto(sharedURL.split('?')[0]+'?page&layers&test'+view);
    await shared.waitForFunction(()=>window.gridProbe && sharedViewer.stats().completed && !sharedViewer.stats().pendingWorkers, null,{timeout:120000});
    const source = await shared.evaluate(async () => {
      const {core,createProjector}=window.gridProbe;
      const count = core._view_cache_layers();
      const slot = core._view_origin_layer();
      if (slot<0) throw Error('Expected a complete grid');
      const layers=new Float64Array(core.HEAPU8.buffer,Number(core._view_layer_data()),14*count);
      const [ptr,w,h]=layers.subarray(14*slot);
      if (w!==1536 || h!==1024) throw Error('Unexpected source dimensions');
      const bytes=new Uint8ClampedArray(core.HEAPU8.slice(ptr,ptr+4*w*h));
      const src=document.createElement('canvas'); src.width=w; src.height=h;
      src.getContext('2d').putImageData(new ImageData(bytes,w,h),0,0);
      const raw=createProjector(core), fade=createProjector(core);
      const makeContext=()=>new OffscreenCanvas(w,h).getContext('2d',{alpha:false});
      const rawContext = makeContext(), fadeContext = makeContext();
      const frames = [], rawCrops = [], fadeCrops = [];
      const publication = core._view_publication();
      window.recordFineGrid = () => {
        if (core._view_publication()!==publication) throw Error('Fine grid changed during replay');
        if (!raw.draw(rawContext,0) || !fade.draw(fadeContext,.5)) throw Error('GPU projection failed');
        const d=new Float64Array(core.HEAPU8.buffer,Number(core._view_layer_data()),14*count);
        const origin=d.subarray(14*slot);
        const [x,y,scale]=origin.subarray(3,6);
        if (x>640 || y>384 || x+w*scale<896 || y+h*scale<640) throw Error('crop outside fine grid');
        const visible = core._view_project_layers();
        const front=d[14*(visible-1)+13];
        if (front!==slot) throw Error('Another source has priority over the test grid');
        frames.push({x,y,scale});
        rawCrops.push(sampleCrop(rawContext.canvas,x,y,scale));
        fadeCrops.push(sampleCrop(fadeContext.canvas,x,y,scale));
      };
      window.recordFineGrid();
      window.gridFrames=frames;
      window.gridResult=()=>({frames,raw:gestureFidelity(rawCrops),fade:gestureFidelity(fadeCrops)});
      return {png:src.toDataURL(),hash:await digest(bytes)};
    });
    const cdp=await shared.context().newCDPSession(shared);
    for (let i = 0; i < 32; i++) {
      await cdp.send('Input.dispatchMouseEvent',{type:'mouseWheel',x:384,y:256,deltaX:0,deltaY:i<8||i>=24?-16:16});
      await shared.waitForFunction(n=>gridFrames.length===n,i+2);
    }
    const data={...source, ...await shared.evaluate(()=>gridResult())};
    await shared.close();
    await frozen.goto(frozenURL.split('?')[0]+'?page&test');
    await frozen.waitForFunction(()=>window.gridProbe && performance.getEntriesByName('still-done').length);
    const result=await frozen.evaluate(async ({png,frames})=>{
      const {project,screen,paletteImages}=window.gridProbe;
      const im=await createImageBitmap(await (await fetch(png)).blob());
      const source=new OffscreenCanvas(im.width,im.height);
      const src=source.getContext('2d'); src.drawImage(im,0,0);
      paletteImages.context(source);
      const hash=await digest(src.getImageData(0,0,im.width,im.height).data);
      // Synthetic world origin avoids deep-coordinate cancellation. The destination
      // rectangles are the exact ones supplied to the GPU by Wasm.
      const layer={view:{left:0,top:0,scale:1},image:source,step:1};
      return {hash, ...gestureFidelity(frames.map(({x,y,scale})=>{
        project(screen,layer,{left:-x,top:-y,scale:1/scale});
        return sampleCrop(screen.canvas,x,y,scale);
      }))};
    }, {png:data.png,frames:data.frames});
    assert.equal(result.hash,data.hash);
    assert.ok(Math.abs(result.contrast[0]-data.raw.contrast[0])<.001,'1:1 control differs');
    console.log(JSON.stringify({hash:data.hash,frames:data.frames,raw:data.raw,fade:data.fade,frozen:result}));
  } finally {await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
