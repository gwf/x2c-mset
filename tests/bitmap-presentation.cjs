// Compare the visible bitmap and Canvas 2D paths with identical worker replies and fade times.
const assert = require('node:assert/strict');
const {chromium} = require('playwright');

async function replay(browser, url, force2D) {
  const page = await browser.newPage({viewport: {width: 640, height: 400}});
  try {
    await page.addInitScript(force2D => {
      if (force2D) {
        const get = HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext = function(type, ...args) {
          return type === 'bitmaprenderer' ? null : get.call(this, type, ...args);
        };
      }
      let now = 0, next = 0;
      const callbacks = new Map();
      performance.now = () => now;
      Object.defineProperty(document.timeline, 'currentTime', {get: () => now});
      window.requestAnimationFrame = cb => { callbacks.set(++next, cb); return next; };
      window.cancelAnimationFrame = id => callbacks.delete(id);
      window.frame = elapsed => {
        now += elapsed;
        const batch = [...callbacks.values()];
        callbacks.clear();
        for (const cb of batch) cb(now);
      };
      window.jobs = [];
      window.Worker = class { postMessage(data) { jobs.push([this,data]); } };
    }, force2D);

    const cdp = await page.context().newCDPSession(page);
    const clip = {x: 240, y: 140, width: 128, height: 96, scale: 1};
    await page.exposeFunction('compositedCrop', async () => (await cdp.send('Page.captureScreenshot',
      {format: 'png', fromSurface: true, clip})).data);
    url = new URL(url);
    url.search = 'layers&page&test';
    url.hash = 'view=-0.6445365216307005,0.4238504960836727,349897759.4806196&palette=1740915533,0,3,3,67,144,118';
    await page.goto(url.href);
    await page.waitForFunction(() => window.sharedViewer, null, {polling: 100});
    return await page.evaluate(async ({clip, force2D}) => {
      const canvas = document.querySelector('canvas');
      if (!!canvas.getContext('bitmaprenderer') === force2D) throw Error('Unexpected canvas presentation path');
      const {default: createRenderer} = await import('./render.js');
      const worker = await createRenderer();
      const at = Number(worker._view_jobs());
      const read = new OffscreenCanvas(canvas.width,canvas.height).getContext('2d',{willReadFrequently:true});
      const hashes = [];
      async function record(compareScreenshot = false) {
        read.drawImage(canvas, 0, 0);
        const rgba = read.getImageData(0, 0, canvas.width, canvas.height).data;
        hashes.push(Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', rgba))));
        if (!compareScreenshot) return;
        const png = await fetch('data:image/png;base64,' + await compositedCrop());
        const bitmap = await createImageBitmap(await png.blob());
        const screen = new OffscreenCanvas(clip.width,clip.height).getContext('2d');
        screen.drawImage(bitmap, 0, 0);
        bitmap.close();
        const a = screen.getImageData(0,0,clip.width,clip.height).data;
        const b = read.getImageData(clip.x,clip.y,clip.width,clip.height).data;
        if (!a.every((v,i) => v === b[i])) throw Error('Chrome screenshot differs from canvas pixels');
      }
      // Run the shipped worker routine in submission order, including replies from older cameras.
      function work(stopAtStep) {
        while (jobs.length && sharedViewer.stats().step !== stopAtStep) {
          const [slot,data] = jobs.shift();
          worker.HEAPU8.set(new Uint8Array(data), at);
          worker._view_run();
          new Uint8Array(data).set(worker.HEAPU8.subarray(at, at + data.byteLength));
          slot.onmessage({data});
        }
        if (stopAtStep && sharedViewer.stats().step !== stopAtStep) throw Error('Missing partial grid');
      }
      // Fire the wheel-idle callback explicitly so both paths start refinement at the same time.
      let idle;
      function wheel(deltaY) {
        const original = window.setTimeout;
        window.setTimeout = (callback, delay, ...args) => {
          if (delay !== 50) return original(callback, delay, ...args);
          idle = callback;
          return -1;
        };
        try { canvas.dispatchEvent(new WheelEvent('wheel', {clientX:310, clientY:202, deltaY, cancelable:true, bubbles:true})); }
        finally { window.setTimeout = original; }
      }
      work();
      frame(500);
      frame(520);
      await record(true);
      for (const dir of [-1,1]) {
        for (let i = 0; i < 4; i++) {
          frame(16); wheel(16*dir); await record();
          frame(12); await record();
        }
        idle();
        work(4); // The eight-pixel pass has published.
        frame(16); await record();
        frame(16); await record();
        wheel(-16*dir); await record(true);
        frame(16); await record();
        for (let i = 0; i < 3; i++) { frame(16); wheel(-16*dir); await record(); }
        idle(); work(); frame(75); frame(550); await record();
      }
      return hashes;
    }, {clip,force2D});
  } finally { await page.close(); }
}

(async () => {
  const [first, second = first] = process.argv.slice(2);
  assert.ok(first, 'Supply a shared viewer URL and optionally a revised viewer URL');
  const browser = await chromium.launch({channel:'chrome'});
  try {
    const control = await replay(browser, first, true);
    const bitmap = await replay(browser, second, false);
    assert.ok(new Set(control.map(hash => hash.join(','))).size > 20, 'Replay did not exercise the image transitions');
    assert.equal(bitmap.length, control.length);
    for (let i = 0; i < control.length; i++) assert.deepEqual(bitmap[i], control[i], 'frame ' + i);
    console.log(control.length + ' complete frames matched. The settled and both first reversal screenshots matched the canvas on each path.');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
