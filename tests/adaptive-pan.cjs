// Compare real drag input in fresh Chrome processes. Instrument both builds at
// the same canvas draw sites. Keep process-memory sampling outside timing runs.
const {chromium} = require('playwright');
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const out = path.resolve(__dirname, '../builds/adaptive-pan');
const origin = process.env.VIEWER_ORIGIN || 'http://127.0.0.1:4438';
const suite = process.argv[2] || 'small';
const retina = suite.endsWith('retina');
const memory = suite.startsWith('memory');
const quality = suite.startsWith('quality');
const interrupted = suite.includes('interrupt');
const trials = Number(process.env.TRIALS || (quality ? 1 : 3));
const deep = '-0.5522696483636875,0.47275670058914804,1517637.661476397';
const deeper = '-1.0378595046503776,0.24741082831787403,384744899968.98004';
const timeout = {timeout:180000};

async function canvasHash(page) {
  return page.locator('canvas').evaluate(async canvas => {
    const bytes = canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data;
    return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),
      v => v.toString(16).padStart(2,'0')).join('');
  });
}

async function run(variant, trial) {
  const browser = await chromium.launch({channel:'chrome',headless:true});
  try {
    const viewport = retina ? {width:2056,height:1329} : {width:896,height:576};
    const page = await browser.newPage({viewport,deviceScaleFactor:retina ? 2 : 1});
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    const cdp = memory && await browser.newBrowserCDPSession();
    async function rss() {
      const {processInfo} = await cdp.send('SystemInfo.getProcessInfo');
      const values = execFileSync('ps',['-o','rss=','-p',processInfo.map(p=>p.id).join(',')],{encoding:'utf8'});
      return values.trim().split(/\s+/).reduce((sum,value)=>sum+Number(value)/1024,0);
    }
    await page.route(/\/still\.js\?/,async route => {
      const res = await route.fetch();
      let source = await res.text();
      for (const [marker,extra] of [
        ['    paintNavigation(view, layers);\n  }', "performance.mark('projected-pan');"],
        ["syncControls();\nsyncDepth();", 'window.marginReady = () => !marginPending;'],
      ]) {
        assert.equal(source.split(marker).length,2);
        source = source.replace(marker, marker.startsWith('    paint') ?
          marker.replace('\n  }','\n    '+extra+'\n  }') : marker+'\n'+extra);
      }
      if (interrupted) {
        // Stop the initial queue at the same detail level in both builds,
        // before Playwright sends the first drag. The pan runs normally.
        const marker = '      present();\n      if (++level < stageCount) startLevel();';
        assert.equal(source.split(marker).length,2);
        source = source.replace(marker,marker.replace('      if (++level',
          '      if (run===1 && levels[level]===4) return;\n      if (++level'));
      }
      if (quality && variant==='candidate' && !interrupted) {
        // The last move exposes 224 CSS pixels on the left. Compare the
        // cached projection and provisional preview against the settled strip.
        source = source.replace("performance.mark('projected-pan');",
          "performance.mark('projected-pan'); window.beforeStrip = readStrip();");
        source = source.replace("    performance.mark('still-pan-preview');",
          "    performance.mark('still-pan-preview'); window.previewStrip = readStrip();");
        source += `\nfunction readStrip() {
          return screen.canvas.getContext('2d').getImageData(0,0,224*density,height).data;
        }
        window.stripQuality = () => {
          const final = readStrip(), before = window.beforeStrip, preview = window.previewStrip;
          let changed=0, previousError=0, previewError=0;
          for(let i=0;i<final.length;i+=4) {
            if(before[i]!==preview[i] || before[i+1]!==preview[i+1] || before[i+2]!==preview[i+2]) changed++;
            for(let j=i;j<i+3;j++) {
              previousError+=Math.abs(before[j]-final[j]);
              previewError+=Math.abs(preview[j]-final[j]);
            }
          }
          return {changed,pixels:final.length/4,
            projectedMeanError:previousError/(final.length*.75),previewMeanError:previewError/(final.length*.75)};
        };`;
      }
      await route.fulfill({response:res,body:source});
    });
    await page.addInitScript(() => {
      window.marks = [];
      new PerformanceObserver(list=>window.marks.push(...list.getEntries().map(e=>[e.name,e.startTime])))
        .observe({type:'mark',buffered:true});
      for(const event of ['pointermove','pointerup'])
        document.addEventListener(event,e=>{
          if(event==='pointerup' || e.buttons===1) performance.mark('input-'+event);
        },true);
    });
    const view = suite==='quality-deeper' ? deeper : deep;
    const hold = suite==='quality-hold';
    await page.goto(origin+'/'+variant+'/still.html?fullscreen=1&test'+(quality?'&audit-orbits':'')+'#view='+view);
    const stopAt = interrupted ? 'still-step-4' : 'still-done';
    await page.waitForFunction(name=>performance.getEntriesByName(name).length,stopAt,timeout);
    if (!interrupted) await page.waitForFunction(()=>window.marginReady(),null,timeout);
    const startX = Math.round(viewport.width*0.29), y = Math.round(viewport.height*.48);
    await page.mouse.move(startX,y);
    await page.mouse.down();
    const memoryBefore = memory && await rss();
    for (const dx of [128,160,192,224]) {
      await page.mouse.move(startX+dx,y);
      await page.waitForTimeout(40);
    }
    const motionRSS = memory && await rss();
    const motionBytes = memory && await page.evaluate(()=>window.mandelbrotPalette.diagnostics().orbitBytes);
    if (!hold) await page.mouse.up();
    await page.waitForFunction(()=>{
      const moved = window.marks.filter(([n])=>n==='input-pointermove').at(-1)?.[1];
      return window.marks.some(([n,t])=>n==='still-done' && t>moved) || document.querySelector('#viewer-error').textContent;
    },null,timeout);
    if (hold) await page.mouse.up();
    const result = await page.evaluate(()=>{
      const m = window.marks;
      const first = name=>m.find(([n])=>n===name)?.[1];
      const last = name=>m.filter(([n])=>n===name).at(-1)?.[1];
      const moved = first('input-pointermove'), stopped = last('input-pointermove');
      const preview = m.filter(([n,t])=>t>=moved && ['still-step-32','still-pan-preview'].includes(n));
      const end = last('still-quarter-16'), released = first('input-pointerup');
      return {projected:first('projected-pan')-moved, fresh:preview[0]?.[1]-moved,
        freshWhileMoving:preview.filter(([,t])=>t<stopped).length, finalFromStop:end-stopped,
        finalFromRelease:end-released, settledFromStop:last('still-done')-stopped,
        moves:m.filter(([n])=>n==='input-pointermove').length,
        camera:window.mandelbrotPalette.diagnostics().camera,
        reusedPoints:window.mandelbrotPalette.diagnostics().reusedPoints,
        resumed:window.mandelbrotPalette.diagnostics().resumedOrbits,
        error:document.querySelector('#viewer-error').textContent};
    });
    assert.equal(result.error,'');
    assert.equal(result.moves,4);
    assert(result.fresh>=0 && result.finalFromStop>0);
    if(variant==='candidate') assert(result.freshWhileMoving>0);
    if(hold) assert(result.finalFromRelease<0);
    if(memory) {
      await page.waitForTimeout(400);
      result.memory={beforeMiB:memoryBefore,movingMiB:motionRSS,settledMiB:await rss(),movingCheckpointBytes:motionBytes};
    }
    result.hash=await canvasHash(page);
    if(quality) {
      result.strip = await page.evaluate(()=>window.stripQuality?.());
      if (result.strip) {
        assert(result.strip.changed>0);
        assert(result.strip.previewMeanError<=result.strip.projectedMeanError);
      }
      await page.locator('#replay').evaluate(b=>b.click());
      await page.waitForFunction(()=>performance.getEntriesByName('still-done').length,null,timeout);
      assert.equal(await canvasHash(page),result.hash,'fresh 65536 render differs from the settled pan');
    }
    assert.deepEqual(errors,[]);
    fs.writeFileSync(path.join(out,[suite,trial,variant].join('-')+'.json'),JSON.stringify(result,null,2)+'\n');
    console.log(suite,trial,variant,JSON.stringify(result));
    return result;
  } finally {await browser.close();}
}
(async()=>{
  for(let i=0;i<trials;i++) {
    const pair={};
    for(const variant of i%2?['candidate','baseline']:['baseline','candidate']) pair[variant]=await run(variant,i);
    assert.deepEqual(pair.baseline.camera,pair.candidate.camera);
    assert.equal(pair.baseline.hash,pair.candidate.hash);
  }
})().catch(error=>{console.error(error);process.exitCode=1;});
