// Compare two prepared static builds using a private headless Chrome instance.
const {chromium} = require('playwright');
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const output = process.env.REUSE_OUTPUT || path.resolve(__dirname, '../builds/interrupted-view');
const origin = process.env.VIEWER_ORIGIN || 'http://127.0.0.1:4426';
const mode = process.argv[2] || 'time';
const deep = '-0.5522696483636875,0.47275670058914804,1517637.661476397';

function instrument(source, opts) {
  function edit(before, after) {
    if (source.split(before).length !== 2) throw Error('Unexpected instrumentation site: ' + before);
    source = source.replace(before, () => after);
  }
  // Keep scheduling on the real clock. Only the comparison of fade pixels uses
  // a common presentation clock so both viewers blend identical stage histories.
  if (opts.mode === 'quality') {
    edit('function frame(now) {\n    if (paintFade', 'function frame(now) {\n    now = q.clock;\n    if (paintFade');
    edit('startFade(view, target, performance.now()', 'startFade(view, target, q.clock');
    edit('function present() {', 'function present() { q.clock += 75;');
    edit('function paintNavigation(view, layers) {\n  const now = performance.now();',
         'function paintNavigation(view, layers) {\n  const now = q.clock;');
  }
  edit('const workers = [];', `const q = window.probe = {options:${JSON.stringify(opts)}, clock:0, hashes:[], stages:[]};
    async function hashCanvas(label, image) {
      const bytes = image.getContext('2d').getImageData(0,0,image.width,image.height).data;
      const digest = await crypto.subtle.digest('SHA-256', bytes);
      return [label, Array.from(new Uint8Array(digest), v => v.toString(16).padStart(2,'0')).join('')];
    }
    function qualityFrame(label, target) {
      q.hashes.push(hashCanvas(label + '/screen', canvas));
      q.hashes.push(hashCanvas(label + '/target', target.image));
      if (activeFade) for (const age of [0,.25,.5,.875,1]) {
        const surface = new OffscreenCanvas(width,height), ctx = surface.getContext('2d');
        ctx.drawImage(canvas,0,0);
        paintFade(ctx,camera,activeFade.started + age * activeFade.duration);
        q.hashes.push(hashCanvas(label + '/fade-' + age, surface));
      }
    }
    const workers = [];`);
  edit('    displayedCamera = view;\n    displayed = true;', `    displayedCamera = view;
    displayed = true;
    const label = step === 1 ? 'detail-' + (level-levels.length+1) : 'step-' + step;
    q.label = label;
    if (!q.start) (q.cold ??= []).push([label,performance.now()-performance.getEntriesByName('still-start')[0].startTime]);
    if (q.start) q.stages.push([label,performance.now()-q.start]);
    if (q.options.mode === 'quality') qualityFrame((q.start?'after/':'before/') + label,target);`);
  edit('      present();\n      if (++level < stageCount) startLevel();', `      present();
      const next = () => { if (++level < stageCount) startLevel(); };
      if (!q.start && q.label === q.options.stage) {
        const move = () => {
          q.clock += 40;
          q.start = performance.now();
          if (q.options.mode === 'gesture') { window.dragAtStage(); return; }
          moveView(camera, {x:width/2,y:height/2}, {x:width/2+q.options.dx*density,y:height/2+q.options.dy*density});
          q.navigation = performance.now()-q.start;
          if (q.options.mode === 'quality') q.hashes.push(hashCanvas('navigation',canvas));
        };
        if (q.options.mode === 'memory') window.sampleMemory('before-pan').then(move);
        else move();
      } else if (q.start && q.options.mode === 'memory' && (q.label === 'step-32' || q.label === 'detail-15')) {
        window.sampleMemory(q.label === 'step-32' ? 'first-preview' : 'before-final-detail').then(next);
      } else {
        if (q.options.mode === 'quality' && q.start && target.complete) q.clock += fadeMs;
        next();
      }`);
  edit("    performance.mark('still-done');", `    performance.mark('still-done');
    if (q.start) q.settled = performance.now()-q.start;
    else if (q.options.stage === 'settled') {
      const pan = () => {
        if (marginPending) {setTimeout(pan,20);return;}
        q.start = performance.now();
        moveView(camera,{x:width/2,y:height/2},{x:width/2+q.options.dx*density,y:height/2});
        q.navigation = performance.now()-q.start;
      };
      setTimeout(pan,0);
    }`);
  return source;
}

async function run(variant, opts, trial) {
  const browser = await chromium.launch({channel:'chrome',headless:true});
  try {
    const context = await browser.newContext({viewport:opts.retina?{width:2056,height:1329}:{width:896,height:576},
      deviceScaleFactor:opts.retina?2:1});
    const p = await context.newPage(), errors = [], memory = {};
    p.on('pageerror', e => errors.push(e.message));
    const cdp = await context.newCDPSession(p);
    if (opts.mode === 'memory') {
      const root = await browser.newBrowserCDPSession();
      await p.exposeFunction('sampleMemory', async label => {
        await cdp.send('HeapProfiler.collectGarbage');
        const heap = await cdp.send('Runtime.getHeapUsage');
        const {processInfo} = await root.send('SystemInfo.getProcessInfo');
        const pids = processInfo.map(v=>v.id).join(',');
        const rssKiB = execFileSync('ps',['-o','rss=','-p',pids],{encoding:'utf8'})
          .trim().split(/\s+/).reduce((sum,v)=>sum+Number(v),0);
        memory[label] = {heap,rssKiB,cacheBytes:await p.evaluate(()=>window.mandelbrotPalette.diagnostics().interruptedBytes || 0)};
      });
    }
    if (opts.mode === 'gesture') await p.exposeFunction('dragAtStage', async () => {
      await p.mouse.move(440,280);
      await p.mouse.down();
      await p.mouse.move(471,271);
      await p.mouse.up();
    });
    await p.route(/\/still\.js\?/, async route => {
      const res = await route.fetch();
      await route.fulfill({response:res,body:instrument(await res.text(),opts)});
    });
    await p.goto(origin+'/'+variant+'/still.html?fullscreen=1&test&iterations='+opts.cap+'&blur='+opts.blur+'&fade='+opts.fade+'#view='+deep);
    await p.waitForFunction(()=>window.probe?.settled && !document.querySelector('#viewer-error').textContent,null,{timeout:240000});
    if(opts.mode==='memory') {
      await p.waitForTimeout(400);
      await p.evaluate(()=>window.sampleMemory('settled'));
    }
    const result = await p.evaluate(async () => {
      const q = window.probe;
      const canvas = document.querySelector('canvas'), bytes = canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data;
      const hash = await crypto.subtle.digest('SHA-256',bytes);
      return {dimensions:[canvas.width,canvas.height],navigation:q.navigation,cold:q.cold,preview:q.stages[0],final:q.stages.at(-1),
        settled:q.settled, hash:Array.from(new Uint8Array(hash)).join(','), hashes:await Promise.all(q.hashes),
        metrics:window.mandelbrotPalette.diagnostics()};
    });
    if (opts.mode === 'gesture') {
      // Exercise palette replay on the image that was finished with saved samples.
      const canvasHash = () => p.evaluate(async () => {
        const c = document.querySelector('canvas');
        const data = c.getContext('2d').getImageData(0,0,c.width,c.height).data;
        return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',data))).join(',');
      });
      const input = p.locator('.frame-palette');
      await p.locator('.footer-zone').hover();
      await input.focus();
      for (const key of ['ArrowRight','ArrowLeft']) {
        const previous = await p.evaluate(()=>window.mandelbrotPalette.diagnostics().recolors);
        await input.press(key);
        await p.waitForFunction(n=>window.mandelbrotPalette.diagnostics().recolors>n,previous);
        if (key==='ArrowRight') result.changedPalette = await canvasHash();
      }
      if (await canvasHash()!==result.hash || result.changedPalette===result.hash)
        throw Error('Palette round trip changed the settled pixels or did not change palette');
    }
    if(errors.length || result.preview[0]!=='step-32' || result.final[0]!=='detail-16') throw Error(JSON.stringify({errors,result}));
    return {variant,trial,opts,...result,memory};
  } finally {await browser.close();}
}

(async () => {
  const retina = process.argv.includes('retina');
  const trials = Number(process.env.TRIALS || (mode==='time'?5:mode==='memory'?3:1));
  const stages = process.env.STAGES?.split(',') || (mode==='time' && !retina?['step-4','step-2','detail-15']:['detail-15']);
  const blurs = mode==='quality' ? (process.env.QUALITY_BLURS || '50,100,200').split(',').map(Number) : [100];
  for (const stage of stages) for (const blur of blurs) for (let i=0;i<trials;i++) {
    const opts = {mode,stage,blur,retina,fade:Number(process.env.VIEWER_FADE || 500),cap:Number(process.env.ITERATIONS || (retina?2048:65536)),dx:mode==='quality'?31:32,dy:mode==='quality'?-9:0};
    const pair = {};
    for (const variant of i%2?['candidate','baseline']:['baseline','candidate']) {
      const result = pair[variant] = await run(variant,opts,i);
      const filename = [mode,retina?'retina':'small',stage,blur,i,variant].join('-')+'.json';
      fs.writeFileSync(path.join(output,filename),JSON.stringify(result,null,2)+'\n');
      console.log(filename, result.preview[1].toFixed(1),result.final[1].toFixed(1),result.metrics.reusedPoints);
    }
    if(pair.candidate.hash!==pair.baseline.hash)throw Error('Settled pixels differ');
    if(pair.baseline.changedPalette!==pair.candidate.changedPalette)throw Error('Recolored pixels differ');
    if ((stage==='settled') !== (pair.candidate.metrics.reusedPoints===0)) throw Error('Unexpected reuse count');
    if(JSON.stringify(pair.baseline.hashes)!==JSON.stringify(pair.candidate.hashes))throw Error('Intermediate pixels differ');
  }
})().catch(e=>{console.error(e);process.exitCode=1;});
