// Exercise the viewer's iteration control in fresh browser processes. The two
// directories are prepared by tools/prepare-mandelbrot-checkpoints.py.
const {chromium} = require('playwright');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {execFileSync} = require('node:child_process');
const path = require('node:path');
const output = path.resolve(__dirname, '../builds/orbit-checkpoints');
const origin = process.env.VIEWER_ORIGIN || 'http://127.0.0.1:4437';
const deep = '-0.5522696483636875,0.47275670058914804,1517637.661476397';
const suite = process.argv[2] || 'small';
const retina = suite.endsWith('retina');
const memory = suite.startsWith('memory');
const audit = suite.startsWith('audit');
const interrupt = suite === 'interrupt';
const control = suite.startsWith('control');
const coverage = suite === 'coverage-retina';
const limits = audit ? [512,2048,8192,512,65536] : memory ? [2048,8192,65536] : [2048,8192];
const trials = Number(process.env.TRIALS || (audit || interrupt ? 1 : 3));

// Compare the actual workers, including indexed waves that regroup points.
// A hash per job checks every Float32 bit and the resulting palette bytes.
async function sampleChecks(page) {
  return page.evaluate(async () => {
    const worker = new Worker('./still-worker.js',{type:'module'});
    const send = job => new Promise((resolve,reject) => {
      worker.onmessage = ({data}) => data.error ? reject(Error(data.error)) : resolve(data);
      worker.onerror = event => reject(Error(event.message));
      worker.postMessage(job);
    });
    const digest = async array => Array.from(new Uint8Array(
      await crypto.subtle.digest('SHA-256',array)),v=>v.toString(16).padStart(2,'0')).join('');
    const hashes = [];
    try {
      const palette={seed:123456,stops:12,contrast:100,phase:95};
      for (const [left,top,scale,offset] of [
        [-85,-4,1/96,.5],
        [-742598783,-635682738,7.437006870662162e-10,.5],
        [-(2**52),2**52,2**-53,0]
      ]) {
        for (const stride of [1,4,32]) {
          const width=47,height=8;
          const job={left,top,scale,offsetX:offset,offsetY:offset,stride,width,height,palette};
          for (const iterations of [512,2048,8192]) {
            const indices=stride===1 ? Uint16Array.from(Array.from({length:width*height},(_,i)=>i)
              .filter(i=>iterations===8192 || (i+iterations/512)%3!==0)) : undefined;
            const result=await send({...job,indices,iterations,checkpoint:[left,top,scale,stride].join('/'),auditOrbits:true});
            hashes.push([await digest(result.escapes),await digest(result.rgba)]);
          }
        }
      }
      return hashes;
    } finally {worker.terminate();}
  });
}

async function trial(variant, i) {
  const browser = await chromium.launch({channel:'chrome',headless:true});
  try {
    const page = await browser.newPage({
      viewport:retina ? {width:2056,height:1329} : {width:896,height:576},
      deviceScaleFactor:retina ? 2 : 1,
    });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    const cdp = memory && await page.context().newCDPSession(page);
    const root = memory && await browser.newBrowserCDPSession();
    let directory = control ? 'candidate' : variant;
    if (audit || (control && variant==='baseline')) {
      await page.route(/\/still\.js\?/,async route => {
        const response = await route.fetch();
        let script = await response.text();
        if (audit) {
          const marker = '    displayedCamera = view;\n    displayed = true;';
          assert.equal(script.split(marker).length,2);
          script = script.replace(marker, marker + `
            const surface = target.image;
            const bytes = surface.getContext('2d').getImageData(0,0,surface.width,surface.height).data;
            (window.orbitStages ??= []).push(crypto.subtle.digest('SHA-256',bytes)
              .then(digest=>Array.from(new Uint8Array(digest)).join(',')));`);
        } else {
          const marker = '  startOrbitCache(view, settings.iterations);';
          assert.equal(script.split(marker).length,2);
          script = script.replace(marker, '  releaseOrbits();\n'+marker);
        }
        await route.fulfill({response,body:script});
      });
    }
    if (suite === 'fallback' && variant === 'candidate') {
      directory = 'fallback';
      const dest = path.join(output,directory);
      fs.cpSync(path.join(output,variant),dest,{recursive:true});
      for (const name of ['sampler.js','sampler.wasm'])
        fs.copyFileSync(path.join(output,'baseline',name),path.join(dest,name));
    }
    if (memory) {
      directory = 'memory-' + variant;
      const dest = path.join(output,directory);
      fs.cpSync(path.join(output,variant),dest,{recursive:true});
      const file = path.join(dest,'still-worker.js');
      const source = fs.readFileSync(file,'utf8');
      const start = '  return {wasm, map:';
      assert(source.includes(start));
      fs.writeFileSync(file,source.replace(start,'  self.wasmHeapBytes = () => wasm.HEAPU8.byteLength;\n'+start));
    }
    await page.goto(origin + '/' + directory + '/still.html?fullscreen=1&test' +
      (audit || interrupt || coverage ? '&audit-orbits' : '') + '&iterations=' + limits[0] + '#view=' + (suite==='audit-home' ? '-0.5,0,1' : deep));
    const result = [];
    for (const [index, limit] of limits.entries()) {
      if (interrupt && index === 0) {
        await page.waitForFunction(()=>performance.getEntriesByName('still-step-4').length);
        assert.equal(await page.evaluate(()=>performance.getEntriesByName('still-done').length),0);
        continue;
      }
      if (index) await page.locator('#iterations').evaluate((select, value) => {
        if (window.orbitStages) window.orbitStages.length = 0;
        select.value = String(value);
        performance.mark('limit-input');
        select.dispatchEvent(new Event('change',{bubbles:true}));
      }, limit);
      await page.waitForFunction(()=>performance.getEntriesByName('still-done').length ||
        document.querySelector('#viewer-error').textContent,null,{timeout:180000});
      const record = await page.evaluate(async changed => {
        const canvas = document.querySelector('canvas');
        const mark = name => performance.getEntriesByName(name).at(-1).startTime;
        const start = mark(changed ? 'limit-input' : 'still-start');
        const preview = mark('still-step-32') - start;
        const final = mark('still-quarter-16') - start;
        const settled = mark('still-done') - start;
        const bytes = canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data;
        const digest = await crypto.subtle.digest('SHA-256',bytes);
        return {width:canvas.width,height:canvas.height,preview,final,settled,
          hash:Array.from(new Uint8Array(digest),v=>v.toString(16).padStart(2,'0')).join(''),
          diagnostics:window.mandelbrotPalette.diagnostics(),error:document.querySelector('#viewer-error').textContent};
      }, index>0);
      if (audit) {
        record.stages = await page.evaluate(()=>Promise.all(window.orbitStages));
        assert.equal(record.stages.length,21);
      }
      if (memory) {
        await page.waitForTimeout(400);
        await cdp.send('HeapProfiler.collectGarbage');
        const heap = await cdp.send('Runtime.getHeapUsage');
        const workerHeaps = await Promise.all(page.workers().map(w=>w.evaluate(()=>self.wasmHeapBytes())));
        const {processInfo} = await root.send('SystemInfo.getProcessInfo');
        const rssKiB = execFileSync('ps',['-o','rss=','-p',processInfo.map(p=>p.id).join(',')],{encoding:'utf8'})
          .trim().split(/\s+/).reduce((sum,v)=>sum+Number(v),0);
        record.memory = {heap,workerHeaps,rssKiB};
      }
      assert.equal(record.error,'');
      if (suite==='fallback' && variant==='candidate') assert.equal(record.diagnostics.orbitBytes,0);
      assert(record.diagnostics.orbitBytes === undefined || record.diagnostics.orbitBytes <= 64*1024*1024);
      if (limit === 65536) assert.equal(record.diagnostics.orbitBytes ?? 0,0);
      result.push({limit,...record});
    }
    if ((interrupt || coverage) && variant === 'candidate') assert(result.at(-1).diagnostics.resumedOrbits > 0);
    assert.deepEqual(errors,[]);
    if (audit && variant === 'candidate') {
      assert(result[1].diagnostics.resumedOrbits > 0);
      assert(result[2].diagnostics.terminalOrbits > 0);
      assert.equal(result[3].diagnostics.resumedOrbits,result[2].diagnostics.resumedOrbits);
    }
    if (audit) result[0].workerHashes = await sampleChecks(page);
    fs.writeFileSync(path.join(output,[suite,i,variant].join('-')+'.json'),JSON.stringify(result,null,2)+'\n');
    console.log(suite,i,variant,result.map(r=>r.final.toFixed(1)).join(' / '));
    return result;
  } finally {await browser.close();}
}

(async()=>{
  for(let i=0;i<trials;i++) {
    const pair = {};
    for(const variant of i%2?['candidate','baseline']:['baseline','candidate'])
      pair[variant] = await trial(variant,i);
    assert.deepEqual(pair.candidate.map(r=>r.hash),pair.baseline.map(r=>r.hash));
    if (audit) {
      assert.deepEqual(pair.candidate[0].workerHashes,pair.baseline[0].workerHashes);
      assert.deepEqual(pair.candidate.map(r=>r.stages),pair.baseline.map(r=>r.stages));
    }
  }
})().catch(error=>{console.error(error);process.exitCode=1;});
