// Replay a small in/out/in wheel gesture at the deep filament. The optional
// controls remove one operation from the served original viewer for comparison.
const assert = require('node:assert/strict');
const {chromium} = require('playwright');
const args = process.argv.slice(2), urls = args.filter(a => !a.startsWith('--'));
assert.ok(urls.length, 'Supply at least one still.html or shared.html URL');
const hold = args.includes('--hold-refinement'), omit = args.includes('--omit-overlay');
const interrupt = args.includes('--interrupt'), timing = args.includes('--timing'), exterior = args.includes('--edges');
const cycles = Number(args.find(s => s.startsWith('--cycles='))?.slice(9) ?? 1);
assert.ok(Number.isInteger(cycles) && cycles>=1 && (cycles===1 || (interrupt && timing)),
  'Repeated cycles require --interrupt --timing');
const {installFidelityMeter} = require('./gesture-fidelity.cjs');
const {startTrace, afterSoftwarePaint} = require('./chrome-presentation.cjs');
const center = exterior ? [-1.6,.8,32] : [-.6445365216307005,.4238504960836727,349897759.4806196];
const palette = '1740915533,0,3,3,67,144,118';

async function replay(browser, address) {
  const url = new URL(address);
  const html = await fetch(url);
  const shared = (await html.text()).includes('src="./shared.js');
  assert.ok(!shared || !(omit || hold), 'The ablation switches apply to the original viewer');
  url.searchParams.set('test','');
  url.searchParams.set('page','');
  url.hash = 'view=' + center + '&palette=' + palette;
  const page = await browser.newPage({viewport:{width:768,height:512},deviceScaleFactor:2});
  try {
    await page.addInitScript(installFidelityMeter);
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
        body = afterSoftwarePaint(body, mark);
        if (!url.searchParams.has('software')) replace('cachedDraws++;', 'cachedDraws++;'+mark);
        // The shared raster reports the next pitch. A transition to four means
        // that the eight-pixel grid has just been published.
        if (interrupt) replace('core._view_accept();',
          'core._view_accept(); if(!projecting)window.passPublished(Math.max(4/canvas.width,3/canvas.height)/core._view_zoom(),2*core._view_step());');
        body += '\nwindow.cameraRead = () => window.drawnCamera; window.targetZoom=()=>core._view_zoom();';
      } else {
        if (interrupt) replace("    performance.mark(step === 1 ?", "    window.passPublished(view.scale,step); performance.mark(step === 1 ?");
        if (timing) body=body.replaceAll('displayedCamera = view;', 'displayedCamera = view;window.markCamera?.(homeScale/view.scale);');
        body+='\nwindow.targetZoom=()=>homeScale/camera.scale;';
        if (cycles>1) body+='\nwindow.settledAtCamera=()=>!activeFade && cache.includes(visibleView) && sameView(visibleView.view,camera);';
        if (hold) replace('} else if (!navigationFrame) navigationFrame = requestAnimationFrame(() => {',
          `} else if (wheel && !pointers.size) {
            cancelAnimationFrame(navigationFrame); navigationFrame=0;
            panIdleTimer=setTimeout(()=>render(),100);
          } else if (!navigationFrame) navigationFrame = requestAnimationFrame(() => {`);
        if (omit) replace('paintFade(screen, view, now);', '{}');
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
    const initialScale=scale;
    for (let event=0; event<32*cycles; event++) {
      const i=event%32;
      if (!i && event) {
        await page.waitForTimeout(550);
        await page.waitForFunction(({file,initialScale}) => {
          if (Math.abs(cameraRead()[2]/initialScale-1)>1e-12) return false;
          if (file==='still') return settledAtCamera();
          const s=sharedViewer.stats();
          return s.completed && !s.fading && !s.pendingWorkers;
        }, {file,initialScale}, {timeout:120000});
      }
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
        const c=document.querySelector('canvas'), w=c.width,h=c.height;
        const g=new OffscreenCanvas(w,h).getContext('2d');
        g.drawImage(c,0,0);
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
      const selected=Array.from({length:cycles}, (_,i)=>[32*i+9,32*i+25]).flat();
      const presentation=await finish(selected);
      assert.equal(presentation.inputs, 32*cycles, 'Chrome did not dispatch every wheel event');
      if (cycles===1) assert.ok(selected.every(i => i in presentation.selectedMs), 'missing reversal presentation feedback');
      console.log(JSON.stringify({viewer:address,turns,presentation,cachedDraws:await page.evaluate(()=>window.sharedViewer?.stats().cachedDraws)}));
      return;
    }
    if (exterior) assert.equal(blackEdges, 0, 'exterior camera exposed black border pixels');
    const metrics = await page.evaluate(() => {
      const {contrast,excursions}=gestureFidelity(framesRead);
      return {contrast:[contrast[8],contrast[24]], excursions, cachedDraws:window.sharedViewer?.stats().cachedDraws};
    });
    console.log(JSON.stringify({viewer:address, hold, omit, turns, ...(exterior && {blackEdges}), ...metrics}));
  } finally { await page.close(); }
}
(async()=>{
  const browser=await chromium.launch({channel:'chrome'});
  try { for(const url of urls) await replay(browser,url); } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
