// Replay a small in/out/in wheel gesture at the deep filament. The optional
// controls remove one operation from the served original viewer for comparison.
const assert = require('node:assert/strict');
const {chromium} = require('playwright');
const args = process.argv.slice(2), urls = args.filter(a => !a.startsWith('--'));
assert.ok(urls.length, 'Supply at least one still.html or shared.html URL');
const hold = args.includes('--hold-refinement'), omit = args.includes('--omit-overlay');
const interrupt = args.includes('--interrupt'), timing = args.includes('--timing'), exterior = args.includes('--edges');
const {startTrace} = require('./chrome-presentation.cjs');
const center = exterior ? [-1.6,.8,32] : [-.6445365216307005,.4238504960836727,349897759.4806196];
const palette = '1740915533,0,3,3,67,144,118';

async function replay(browser, address) {
  const url = new URL(address), shared = url.pathname.endsWith('shared.html');
  assert.ok(!shared || !(omit || hold), 'The ablation switches apply to the original viewer');
  url.searchParams.set('test','');
  url.searchParams.set('page','');
  url.hash = 'view=' + center + '&palette=' + palette;
  const page = await browser.newPage({viewport:{width:768,height:512},deviceScaleFactor:2});
  try {
    if (interrupt) await page.addInitScript(() => {
      const queued = [];
      window.passPublished = (scale, step) => {
        if (window.arm && scale !== window.arm && step > 0 && step <= 8) {
          window.turnPass = {scale,step};
          window.holding = true;
          window.arm = null;
        }
      };
      window.addEventListener('wheel', () => {
        if (window.holding) {
          window.holding = false;
          requestAnimationFrame(() => queued.splice(0).forEach(send => send()));
        }
      }, true);
      window.Worker = class extends Worker {
        constructor(...args) {
          super(...args);
          this.addEventListener('message', e => {
            if (!window.holding) return;
            e.stopImmediatePropagation();
            queued.push(() => this.dispatchEvent(new MessageEvent('message',{data:e.data})));
          }, true);
        }
      };
    });
    const file = shared ? 'shared' : 'still';
    await page.route('**/'+file+'.js*', async route => {
      const response = await route.fetch();
      let body = await response.text();
      function replace(before, after) {
        assert.ok(body.includes(before), 'Missing observation point: '+before);
        body = body.replace(before, after);
      }
      if (shared) {
        const mark = `window.readCamera = () => {
          const s=Math.max(4/canvas.width,3/canvas.height)/core._view_zoom();
          return [Math.round(core._view_real()/s-canvas.width/2),Math.round(-core._view_imaginary()/s-canvas.height/2),s];
        }; window.drawnCamera = readCamera(); window.markCamera?.(core._view_zoom());`;
        const upload = 'ctx.putImageData(new ImageData(bytes, canvas.width, canvas.height), 0, 0);';
        replace(upload, upload+mark);
        if (url.searchParams.has('layers')) replace('cachedDraws++;', 'cachedDraws++;'+mark);
        // The shared raster reports the next pitch. A transition to four means
        // that the eight-pixel grid has just been published.
        if (interrupt) replace('core._view_accept();',
          'core._view_accept(); if(!projecting)window.passPublished(Math.max(4/canvas.width,3/canvas.height)/core._view_zoom(),2*core._view_step());');
        body += '\nwindow.cameraRead = () => window.drawnCamera; window.targetZoom=()=>core._view_zoom();';
      } else {
        if (interrupt) replace("    performance.mark(step === 1 ?", "    window.passPublished(view.scale,step); performance.mark(step === 1 ?");
        if (timing) body=body.replaceAll('displayedCamera = view;', 'displayedCamera = view;window.markCamera?.(homeScale/view.scale);');
        body+='\nwindow.targetZoom=()=>homeScale/camera.scale;';
        if (hold) replace('} else if (!navigationFrame) navigationFrame = requestAnimationFrame(() => {',
          `} else if (wheel && !pointers.size) {
            cancelAnimationFrame(navigationFrame); navigationFrame=0;
            panIdleTimer=setTimeout(()=>render(),100);
          } else if (!navigationFrame) navigationFrame = requestAnimationFrame(() => {`);
        if (omit) replace('if (activeFade && !flightLayer) paintFade(screen, view, now);', '');
        body += '\nwindow.cameraRead=()=>displayedCamera && [displayedCamera.left,displayedCamera.top,displayedCamera.scale];';
      }
      await route.fulfill({response,body});
    });
    await page.goto(url.href);
    await page.waitForFunction(file => window.cameraRead?.() && performance.getEntriesByName(file+'-done').length &&
      (file==='still' || !sharedViewer.stats().pendingWorkers), file, {timeout:120000});
    await page.waitForTimeout(550);
    await page.evaluate(() => {
      const canvas = document.querySelector('canvas'), ctx = new OffscreenCanvas(256,256).getContext('2d',{willReadFrequently:true});
      window.framesRead = [];
      window.capture = () => {
        ctx.filter = canvas.style.filter || 'none';
        ctx.drawImage(canvas,640,384,256,256,0,0,256,256);
        const cam = cameraRead();
        framesRead.push({cam, pixels:ctx.getImageData(0,0,256,256).data});
        return cam[2];
      };
    });
    const session = await page.context().newCDPSession(page);
    const finish = timing ? await startTrace(session,page,shared) : null;
    let scale = await page.evaluate(t => t ? cameraRead()[2] : capture(), timing);
    const turns = [];
    let blackEdges = 0;
    for (let i=0; i<32; i++) {
      const turn = interrupt && (i===7 || i===23);
      if (turn) await page.evaluate(old => {window.turnPass=null;window.arm=old;},scale);
      await session.send('Input.dispatchMouseEvent', {type:'mouseWheel',x:384,y:256,deltaX:0,deltaY:i<8||i>=24?-16:16});
      await page.waitForFunction(before => cameraRead()[2]!==before, scale, {polling:'raf'});
      if (turn) {
        await page.waitForFunction(() => window.turnPass?.scale===cameraRead()[2], null, {timeout:20000,polling:'raf'});
        turns.push(await page.evaluate(()=>window.turnPass));
      }
      scale = await page.evaluate(t => t ? cameraRead()[2] : capture(),timing);
      if (exterior && !timing) blackEdges += await page.evaluate(()=>{
        const c=document.querySelector('canvas'), g=c.getContext('2d'), w=c.width,h=c.height;
        let n=0;
        for(const box of [[0,0,w,4],[0,h-4,w,4],[0,4,4,h-8],[w-4,4,4,h-8]]) {
          const p=g.getImageData(...box).data;
          for(let j=0;j<p.length;j+=4) if(!(p[j]|p[j+1]|p[j+2])) n++;
        }
        return n;
      });
    }
    if (timing) {
      await page.waitForTimeout(150);
      const presentation=await finish([9,25]);
      assert.ok([9,25].every(i => i in presentation.selectedMs), 'missing reversal presentation feedback');
      console.log(JSON.stringify({viewer:address,turns,presentation,cachedDraws:await page.evaluate(()=>window.sharedViewer?.stats().cachedDraws)}));
      return;
    }
    if (exterior) assert.equal(blackEdges, 0, 'exterior camera exposed black border pixels');
    const metrics = await page.evaluate(() => {
      const at = (f,x,y,c) => framesRead[f].pixels[4*(256*y+x)+c];
      function contrast(f) {
        let sum=0;
        for(let y=16;y<240;y++) for(let x=16;x<239;x++) for(let c=0;c<3;c++)
          sum+=Math.abs(at(f,x+1,y,c)-at(f,x,y,c))+Math.abs(at(f,y,x+1,c)-at(f,y,x,c));
        return sum/(2*224*223*3);
      }
      function sample(f,x,y,c) {
        const a=framesRead[0].cam,b=framesRead[f].cam,r=a[2]/b[2];
        const px=(a[0]+640+x+.5)*r-b[0]-640.5, py=(a[1]+384+y+.5)*r-b[1]-384.5;
        const ix=Math.floor(px),iy=Math.floor(py),dx=px-ix,dy=py-iy;
        return (at(f,ix,iy,c)*(1-dx)+at(f,ix+1,iy,c)*dx)*(1-dy)+
          (at(f,ix,iy+1,c)*(1-dx)+at(f,ix+1,iy+1,c)*dx)*dy;
      }
      function excursions(f) {
        let count=0, sites=0;
        for(let y=26;y<229;y+=2) for(let x=26;x<229;x+=2) {
          sites++;
          for(let c=0;c<3;c++) {
            const v=sample(f,x+.371,y+.629,c);
            const a=v-sample(f-1,x+.371,y+.629,c), b=v-sample(f+1,x+.371,y+.629,c);
            if(a*b>0 && Math.min(Math.abs(a),Math.abs(b))>20) {count++;break;}
          }
        }
        return {count, sites, percent:100*count/sites};
      }
      return {contrast:[contrast(8),contrast(24)], excursions:[excursions(8),excursions(24)],
        cachedDraws:window.sharedViewer?.stats().cachedDraws};
    });
    console.log(JSON.stringify({viewer:address, hold, omit, turns, ...(exterior && {blackEdges}), ...metrics}));
  } finally { await page.close(); }
}
(async()=>{
  const browser=await chromium.launch({channel:'chrome'});
  try { for(const url of urls) await replay(browser,url); } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
