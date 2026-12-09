// Compare the first wheel burst, the handoff at rest, and input during refinement.
const assert = require('node:assert/strict');
const {chromium} = require('playwright');
const base = process.argv[2];
assert.ok(base, 'Supply a local shared.html URL');

async function pixels(page) {
  const hash = await page.evaluate(async () => {
    const c = document.querySelector('canvas');
    const rgba = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
    return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', rgba)));
  });
  return Buffer.from(hash).toString('hex');
}
const settled = page => page.waitForFunction(() => {
  const s = window.sharedViewer?.stats();
  return s?.completed && !s.pendingWorkers && !s.fading;
});
async function main() {
  const browser = await chromium.launch({channel:'chrome'});
  try {
    const page = await browser.newPage({viewport:{width:640,height:400}});
    // Withhold real worker replies until the next camera has been requested.
    await page.addInitScript(() => {
      const pending = [];
      window.releaseReplies = () => {
        window.hold = false;
        while (pending.length) pending.shift()();
      };
      window.Worker = class extends Worker {
        constructor(...args) {
          super(...args);
          this.addEventListener('message', event => {
            if (!window.hold) return;
            event.stopImmediatePropagation();
            pending.push(() => this.dispatchEvent(new MessageEvent('message', {data:event.data})));
          }, true);
        }
      };
    });
    const start = base + '?layers&page&test#view=-0.5468087837409003,0.5534959793891939,538424.9067286028';
    await page.goto(start);
    await settled(page);
    const original = await pixels(page);
    await page.mouse.move(313,201);
    await page.mouse.wheel(0,24);
    await page.waitForFunction(() => sharedViewer.stats().cachedDraws > 0);
    assert.notEqual(await pixels(page), original, 'wheel must change visible pixels');
    await page.mouse.wheel(0,-24);
    await settled(page);
    assert.equal(await pixels(page), original, 'inverse wheel restores the settled grid');

    await page.evaluate(() => {
      window.hold = true;
      sharedViewer.seek(-.738,.135,24);
    });
    await page.waitForFunction(() => sharedViewer.stats().pendingWorkers && sharedViewer.stats().step);
    const before = await page.evaluate(() => sharedViewer.stats().cachedDraws);
    await page.mouse.wheel(0,16);
    await page.mouse.wheel(0,-8);
    assert.equal(await page.evaluate(() => sharedViewer.stats().cachedDraws), before,
      'a projected settled frame must not replace active refinement');
    await page.evaluate(() => releaseReplies());
    await settled(page);
    const after = await pixels(page), link = page.url();
    await page.goto('about:blank');
    await page.goto(link.replace('?layers&', '?'));
    await settled(page);
    assert.equal(await pixels(page), after, 'interrupted refinement must match a cold software render');
    await page.setViewportSize({width:320,height:240});
    await page.goto(start.replace('-0.5468087837409003,0.5534959793891939,538424.9067286028',
      '-1.1955202441689496,0.31139516744986184,2263677651772.9004'));
    await settled(page);
    const deep = await pixels(page);
    await page.mouse.move(163,119);
    await page.mouse.wheel(0,-16);
    await page.waitForFunction(() => sharedViewer.stats().cachedDraws > 0);
    await page.mouse.wheel(0,16);
    await settled(page);
    assert.equal(await pixels(page), deep, 'deep reversal must return to the same pixel grid');
    console.log('Checked deep reversal, cached input, inverse wheel, interrupted refinement and settled RGBA against software.');
  } finally { await browser.close(); }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
