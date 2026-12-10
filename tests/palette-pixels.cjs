// Compare Chrome's composited image and the actual Download image file against native RGBA.
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const fs = require('node:fs/promises');

async function checkDialPixels(browser, url) {
  const width = 320, height = 240, size = width * height * 4;
  const cases = [[100,120], [50,120], [200,120], [200,0], [0,200], [100,100]];
  const native = await fs.readFile('builds/checks/dials.rgba');
  assert.equal(native.length, cases.length * size);
  for (const mode of process.env.MSET_GPU_TEST ? ['layers','software','gpu'] : ['layers','software']) {
    const page = await browser.newPage({viewport:{width,height}});
    try {
      // Hold the first worker replies to exercise the software update during refinement.
      await page.addInitScript(() => {
        const pending = [];
        window.holdPaletteJobs = true;
        window.releasePaletteJobs = () => {
          window.holdPaletteJobs = false;
          for (const send of pending.splice(0)) send();
        };
        window.Worker = class extends Worker {
          constructor(...args) {
            super(...args);
            this.addEventListener('message', e => {
              if (!window.holdPaletteJobs) return;
              e.stopImmediatePropagation();
              pending.push(() => this.dispatchEvent(new MessageEvent('message',{data:e.data})));
            },true);
          }
        };
      });
      await page.goto(url + '?page&test&' + mode + '#view=-0.738,0.135,16&palette=42,90,6,4,100,100,100');
      await page.waitForFunction(() => window.sharedViewer?.stats().step > 0 && sharedViewer.stats().pendingWorkers > 0);
      await page.addStyleTag({content:'#controls-overlay {visibility:hidden}'});
      for (const [i, values] of cases.entries()) {
        const previous = mode === 'gpu' ? await page.evaluate(() => sharedViewer.stats().gpuPaletteFrames) : 0;
        await page.evaluate(values => {
          for (const [j,id] of ['saturation','brightness'].entries()) {
            const dial = document.getElementById(id);
            dial.value = values[j];
            dial.dispatchEvent(new Event('input'));
          }
        },values);
        if (i === 0) {
          await page.evaluate(() => releasePaletteJobs());
          await page.waitForFunction(() => sharedViewer.stats().completed && !sharedViewer.stats().pendingWorkers);
        }
        // Return to the cached camera after a non-neutral adjustment.
        if (i === 1) {
          const hash = new URL(page.url()).hash;
          await page.mouse.move(125,90);
          await page.mouse.wheel(0,48);
          await page.waitForFunction(old => location.hash !== old,hash);
          await page.mouse.wheel(0,-48);
          await page.waitForFunction(old => location.hash === old && sharedViewer.stats().completed,hash);
        }
        if (mode === 'gpu')
          await page.waitForFunction(before => sharedViewer.stats().gpuPaletteFrames > before &&
                                             !document.getElementById('gpu-projection').hidden, previous);
        const screen = await page.screenshot();
        const download = page.waitForEvent('download');
        await page.locator('#download-image').evaluate(b => b.click());
        const png = await fs.readFile(await (await download).path());
        const expected = createHash('sha256').update(native.subarray(i*size,(i+1)*size)).digest('hex');
        for (const [name,bytes] of [['display',screen],['PNG',png]]) {
          const hash = await page.evaluate(async base64 => {
            const image = await createImageBitmap(await (await fetch('data:image/png;base64,'+base64)).blob());
            const ctx = new OffscreenCanvas(image.width,image.height).getContext('2d');
            ctx.drawImage(image,0,0);
            image.close();
            const rgba = ctx.getImageData(0,0,ctx.canvas.width,ctx.canvas.height).data;
            return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',rgba)), x=>x.toString(16).padStart(2,'0')).join('');
          },bytes.toString('base64'));
          assert.equal(hash,expected,mode + ' ' + name + ' saturation/brightness ' + values);
        }
      }
    } finally { await page.close(); }
  }
  console.log('Matched Chrome display and downloaded PNG to native for six saturation/brightness settings on each presentation path.');
}
module.exports = {checkDialPixels};
