// Compare the first wheel burst, the handoff at rest, and input during refinement.
const assert = require('node:assert/strict');
const {chromium} = require('playwright');

async function pixels(page) {
  const hash = await page.evaluate(async () => {
    const rgba = await readPixels();
    return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', rgba)));
  });
  return Buffer.from(hash).toString('hex');
}
const settled = page => page.waitForFunction(() => {
  const s = window.sharedViewer?.stats();
  return s?.completed && !s.pendingWorkers && !s.fading;
});
async function checkCachedProjection(browser, base, renderer = 'layers') {
  const page = await browser.newPage({viewport:{width:640,height:400}});
  try {
    // Withhold real worker replies until the next camera has been requested.
    await page.addInitScript(() => {
      window.readPixels = () => {
        const c = document.querySelector('canvas');
        const ctx = new OffscreenCanvas(c.width, c.height).getContext('2d');
        ctx.drawImage(c, 0, 0);
        return ctx.getImageData(0, 0, c.width, c.height).data;
      };
      // A settled 640x400 plane stays alive in history through both wheels.
      // Count RGBA uploads of its Wasm buffer, including any redundant uploads.
      window.planeUploads = [];
      const upload = WebGL2RenderingContext.prototype.texImage2D;
      WebGL2RenderingContext.prototype.texImage2D = function(...args) {
        const [, , format, width, height, , , , pixels] = args;
        if (format === this.RGBA8 && width === 640 && height === 400 && pixels instanceof Uint8Array)
          planeUploads.push(pixels.byteOffset);
        return upload.apply(this, args);
      };
      const pending = [];
      window.releaseReplies = () => {
        window.hold = false;
        while (pending.length) pending.shift()();
      };
      window.Worker = class extends Worker {
        constructor(...args) {
          super(...args);
          this.addEventListener('message', event => {
            if (window.stopAtPass && window.sharedViewer?.stats().step === window.stopAtPass) {
              window.hold = true;
              window.stopAtPass = false;
            }
            if (!window.hold) return;
            event.stopImmediatePropagation();
            pending.push(() => this.dispatchEvent(new MessageEvent('message', {data:event.data})));
          }, true);
        }
      };
    });
    if (renderer === 'gpu') await page.route('**/shared.js*', async route => {
      const response = await route.fetch();
      const body = await response.text();
      await route.fulfill({response, body: body + `
        const readSoftware = window.readPixels;
        window.readPixels = async () => (await gpuSnapshot())?.data ?? readSoftware();
      `});
    });
    const mode = '?' + renderer + '&';
    const start = base + mode + 'page&test#view=-0.5468087837409003,0.5534959793891939,538424.9067286028';
    await page.goto(start);
    await settled(page);
    if (renderer === 'gpu') await page.waitForFunction(() => sharedViewer.stats().gpuPaletteFrames > 0);
    const frames = () => page.evaluate(selected => {
      const stats = sharedViewer.stats();
      return selected === 'gpu' ? stats.gpuZoomFrames : stats.cachedDraws;
    }, renderer);
    const drawn = (n = 0) => page.waitForFunction(({selected,before}) => {
      const stats = sharedViewer.stats();
      return (selected === 'gpu' ? stats.gpuZoomFrames : stats.cachedDraws) > before;
    }, {selected:renderer,before:n});
    const original = await pixels(page);
    const originalPlane = await page.evaluate(() => planeUploads.at(-1));
    if (renderer === 'layers') assert.ok(originalPlane > 0, 'expected a settled RGBA texture');
    await page.mouse.move(313,201);
    await page.mouse.wheel(0,24);
    await drawn();
    assert.notEqual(await pixels(page), original, 'wheel must change visible pixels');
    await page.mouse.wheel(0,-24);
    await settled(page);
    assert.equal(await pixels(page), original, 'inverse wheel restores the settled grid');

    // Pause a real worker stream at a partial pass. Capture the first reverse
    // frame in the wheel event, before any worker can repair missing detail.
    for (const delta of [24, -24]) {
      await page.evaluate(() => { window.stopAtPass = 4; });
      await page.mouse.wheel(0,delta);
      await page.waitForFunction(() => window.hold && sharedViewer.stats().pendingWorkers);
      const before = await frames();
      await page.evaluate(() => {
        window.addEventListener('wheel', () => {
          window.firstReverse = readPixels();
        }, {once:true});
      });
      await page.mouse.wheel(0,-delta);
      await drawn(before);
      await page.waitForFunction(() => !!window.firstReverse);
      const digest = await page.evaluate(async () =>
        Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', await window.firstReverse))));
      assert.equal(Buffer.from(digest).toString('hex'), original, 'first reversing wheel must restore the fine grid');
      await page.evaluate(() => { window.firstReverse = null; releaseReplies(); });
      await settled(page);
    }

    if (renderer === 'layers')
      assert.equal(await page.evaluate(ptr => planeUploads.filter(p => p === ptr).length, originalPlane), 1,
        'the settled grid must reuse its texture when it enters and leaves camera history');

    await page.evaluate(() => {
      window.hold = true;
      sharedViewer.seek(-.738,.135,24);
    });
    await page.waitForFunction(() => sharedViewer.stats().pendingWorkers && sharedViewer.stats().step);
    const before = await frames();
    await page.mouse.wheel(0,16);
    await page.mouse.wheel(0,-8);
    await drawn(before + 1);
    await page.evaluate(() => releaseReplies());
    await settled(page);
    const after = await pixels(page), link = page.url();
    await page.goto('about:blank');
    await page.goto(link.replace(mode, '?software&'));
    await settled(page);
    assert.equal(await pixels(page), after, 'interrupted refinement must match a cold software render');
    await page.setViewportSize({width:320,height:240});
    await page.goto(start.replace('-0.5468087837409003,0.5534959793891939,538424.9067286028',
      '-1.1955202441689496,0.31139516744986184,2263677651772.9004'));
    await settled(page);
    const deep = await pixels(page);
    await page.mouse.move(163,119);
    await page.mouse.wheel(0,-16);
    await drawn();
    await page.mouse.wheel(0,16);
    await settled(page);
    assert.equal(await pixels(page), deep, 'deep reversal must return to the same pixel grid');
    // Start cold and retain only a two-pixel grid. Compare its overlap after
    // moving away and back, so exact-history restoration cannot mask a loss.
    await page.addInitScript(() => { window.stopAtPass = 1; });
    await page.goto(start.replace(mode, mode + 'fade=0&'));
    await page.waitForFunction(() => window.hold && sharedViewer.stats().step === 1);
    await page.evaluate(async () => {
      await new Promise(requestAnimationFrame);
      await new Promise(requestAnimationFrame);
      window.partial = await readPixels();
    });
    await page.mouse.move(160,120);
    for (const delta of [24,-24]) {
      const count = await frames();
      await page.mouse.wheel(0,delta);
      await drawn(count);
      await page.mouse.wheel(0,-delta);
      await drawn(count + 1);
      const difference = await page.evaluate(async () => {
        const p = await readPixels(), q = window.partial;
        let error = 0, worst = 0;
        for (let i = 0; i < p.length; i++) {
          const d = Math.abs(p[i] - q[i]);
          error += d;
          worst = Math.max(worst,d);
        }
        return {mean:error/p.length, worst};
      });
      assert.ok(difference.worst <= 2 && difference.mean < .25,
        'two-pixel grid changed on reversal: ' + JSON.stringify(difference));
    }
    console.log('Checked ' + renderer + ' first reversal frames from complete and two-pixel grids, deep zoom and settled RGBA against software.');
  } finally { await page.close(); }
}
async function checkGpuViewports(browser, base) {
  const camera = '-0.5468087837409003,0.5534959793891939,538424.9067286028';
  for (const [width, height, dpr] of [[641,401,1],[513,321,2]]) {
    const page = await browser.newPage({viewport:{width,height}, deviceScaleFactor:dpr,
                                       reducedMotion:'reduce'});
    try {
      await page.goto(base + '?gpu&page&test#view=' + camera);
      const ready = () => page.waitForFunction(() => {
        const stats = window.sharedViewer?.stats();
        return stats?.completed && !stats.pendingWorkers && !stats.fading &&
          !document.getElementById('gpu-projection').hidden;
      });
      const gpu = page.locator('#gpu-projection');
      await ready();
      assert.deepEqual(await gpu.evaluate(c => [c.width,c.height]), [width*dpr,height*dpr]);
      const initial = await gpu.screenshot();
      await page.mouse.move(width / 2, height / 2);
      await page.mouse.wheel(0,24);
      await page.waitForFunction(() => sharedViewer.stats().gpuZoomFrames > 0);
      assert.notDeepEqual(await gpu.screenshot(), initial);
      await page.mouse.wheel(0,-24);
      await ready();
      assert.deepEqual(await gpu.screenshot(), initial, 'GPU reversal must restore the backing pixels');
    } finally { await page.close(); }
  }
  console.log('Checked odd and Retina GPU zoom viewports with reduced motion.');
}
module.exports = {checkCachedProjection, checkGpuViewports};
if (require.main === module) (async () => {
  const base = process.argv[2];
  assert.ok(base, 'Supply a local shared.html URL');
  const browser = await chromium.launch({channel:'chrome'});
  try { await checkCachedProjection(browser, base, process.argv[3]); }
  finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
