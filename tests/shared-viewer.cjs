// Run against the built spike and its unchanged browser reference on a private port.
const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const {createHash} = require('node:crypto');
const fs = require('node:fs/promises');
const {once} = require('node:events');
const {chromium} = require('playwright');
const {checkCachedProjection} = require('./cached-projection.cjs');

async function digest(page) {
  return page.evaluate(async () => {
    const source = document.querySelector('canvas');
    const ctx = new OffscreenCanvas(source.width, source.height).getContext('2d');
    ctx.filter = source.style.filter || 'none';
    ctx.drawImage(source, 0, 0);
    const pixels = ctx.getImageData(0, 0, source.width, source.height).data;
    return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', pixels)),
      x => x.toString(16).padStart(2, '0')).join('');
  });
}

// Replay the native interrupted passes through the shipped Wasm wheel and worker exports.
async function checkTwoWheels(page) {
  const native = await fs.readFile('builds/checks/two-wheels.rgba');
  const actual = await page.evaluate(async () => {
    const {default: createRenderer} = await import('./render.js');
    const {paletteWithStops} = await import('./palettes.js');
    const p = await (await fetch('./default-palette.json')).json();
    const palette = paletteWithStops(p.seed, p.stops, p.contrast);
    const hashes = [];
    async function start() {
      const core = await createRenderer();
      core.HEAPU8.set(palette.colors, Number(core._view_colors()));
      new Float32Array(core.HEAPU8.buffer, Number(core._view_positions()), p.stops).set(palette.positions);
      core._view_palette(p.stops, p.rotation, p.cycles, p.saturation, p.brightness);
      core._view_seek(-.5468087837409003, .5534959793891939, 538424.9067286028);
      core._view_frame(320, 240);
      return core;
    }
    async function recordFrame(core) {
      const at = Number(core._view_pixels());
      const hash = await crypto.subtle.digest('SHA-256', core.HEAPU8.slice(at, at + 320 * 240 * 4));
      hashes.push(Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2, '0')).join(''));
    }
    for (const direction of [-1, 1]) for (const pass of [8, 2, 1]) {
      const core = await start();
      for (const [index, step] of [1, pass].entries()) {
        while (core._view_step() !== step) {
          if (!core._view_take()) throw Error('Wasm refinement stopped before the requested pass');
          core._view_run();
          core._view_accept();
        }
        core._view_scroll(160, 120, direction * (pass === 1 ? .025 : .375));
        core._view_frame(320, 240);
      }
      core._view_present(2, 0);
      await recordFrame(core);
      core._view_present(2, .5);
      core._view_scroll(160, 120, -.5 * direction * (pass === 1 ? .025 : .375));
      core._view_frame(320, 240);
      for (const time of [2.1, 2.13, 2.161]) {
        core._view_present(time, .5);
        await recordFrame(core);
      }
    }
    const core = await start();
    while (core._view_step()) {
      if (!core._view_take()) throw Error('Wasm dense wheel fixture did not settle');
      core._view_run();
      core._view_accept();
    }
    core._view_present(0, .5);
    for (const [i, octaves] of [-.16, .08].entries()) {
      core._view_scroll(160, 120, octaves);
      core._view_frame(320, 240);
      core._view_present(i + 1, .5);
      await recordFrame(core);
    }
    return hashes;
  });
  const bytes = 320 * 240 * 4;
  assert.equal(native.length, actual.length * bytes);
  for (const [i, hash] of actual.entries())
    assert.equal(hash, createHash('sha256').update(native.subarray(i * bytes, (i + 1) * bytes)).digest('hex'),
      'native/Wasm interrupted two-wheel frame ' + i);
}

async function main() {
  const server = spawn('python3', ['tools/serve.py', '--port', '0', 'builds/viewer'], {stdio:['ignore','pipe','ignore']});
  let browser;
  try {
    const [line] = await once(server.stdout, 'data');
    const root = String(line).trim();
    browser = await chromium.launch({channel:'chrome'});
    const page = await browser.newPage({viewport:{width:320,height:240}});
    page.on('pageerror', e => console.error(e));
    const palette = '42,90,6,4,50,100,120';
    const fixture = '#view=-0.738,0.135,16&palette=' + palette;
    const done = () => page.waitForFunction(() => window.sharedViewer?.stats().completed);
    const stats = () => page.evaluate(() => sharedViewer.stats());
    const fileHash = async file => createHash('sha256').update(await fs.readFile(file)).digest('hex');
    await page.goto(root + 'shared.html?page&test' + fixture);
    await done();
    // The resizable same-origin embed stores the live camera in its outer URL.
    const host = await browser.newPage({viewport:{width:480,height:320}});
    try {
      await host.route('**/still.html*', route => {
        const target = new URL(route.request().url());
        target.pathname = target.pathname.replace('still.html', 'shared.html');
        return route.fulfill({status:302,headers:{location:target.href}});
      });
      await host.goto(root + 'still-embed.html?test' + fixture);
      const embedded = host.frames().find(frame => frame.parentFrame());
      await embedded.waitForFunction(() => window.sharedViewer?.stats().completed);
      const before = new URL(host.url()).hash;
      const box = await host.locator('iframe').boundingBox();
      await host.mouse.move(box.x + box.width/2,box.y + box.height/2);
      await host.mouse.wheel(0,-100);
      await host.waitForFunction(old => location.hash !== old, before);
      assert.equal(new URL(host.url()).hash, new URL(embedded.url()).hash);
      assert(Number(new URLSearchParams(new URL(host.url()).hash.slice(1)).get('view').split(',')[2]) > 16);
    } finally { await host.close(); }
    await checkTwoWheels(page);
    await checkCachedProjection(browser, root + 'shared.html');
    const first = await digest(page);
    assert.equal(first, await fileHash('builds/checks/native-filtered.rgba'));
    assert.ok((await stats()).peakWorkers > 1);
    const original = await page.evaluate(() => location.hash);
    const [cx,cy,z] = new URLSearchParams(original.slice(1)).get('view').split(',').map(Number);
    const path = [[cx + 8 * .00078125, cy, z], [-.738, .135, 32]];
    const seek = view => page.evaluate(view => sharedViewer.seek(...view), view);
    const counts = [(await stats()).points];
    for (const view of [...path, path[0], [-.738,.135,16]]) {
      await seek(view);
      await done();
      counts.push((await stats()).points);
    }
    assert.equal(await digest(page), first);
    assert.ok(counts[1] <= 8 * 240, 'pan recomputed previously visible pixels');
    assert.deepEqual(counts.slice(-2), [0,0]);
    console.log('Cold, pan, zoom, return, original sample counts:', counts.join(', '));
    // Drive real input for the nonintegral zoom-out, then reopen the same URL cold.
    await page.mouse.move(160,120);
    await page.mouse.wheel(0,200);
    await page.waitForFunction(hash => location.hash !== hash, original);
    await done();
    const zoomed = await digest(page);
    await page.reload();
    await done();
    assert.equal(await digest(page), zoomed);
    // A burst and its inverse must return to the identical pixel grid.
    const anchor = await page.evaluate(() => location.hash);
    await page.evaluate(() => {
      const canvas = document.querySelector('canvas');
      for (const dy of [-75,-75,-75,-75,75,75,75,75])
        canvas.dispatchEvent(new WheelEvent('wheel', {deltaY:dy, clientX:83, clientY:61, cancelable:true}));
    });
    await done();
    assert.equal(await page.evaluate(() => location.hash), anchor);
    assert.equal(await digest(page), zoomed);
    assert.equal((await stats()).points, 0);

    assert.equal(await page.locator('#home').count(), 0);
    const slider = page.locator('.zoom-slider');
    await slider.evaluate(el => { el.value = 0; el.dispatchEvent(new Event('input')); });
    await done();
    assert.equal(await page.evaluate(() => new URLSearchParams(location.hash.slice(1)).get('view')), '-0.5,0,1');
    // Schedule new work, then change the camera while those workers are busy.
    await page.evaluate(() => {
      sharedViewer.seek(-.7,.13,32); sharedViewer.seek(-.68,.14,64); sharedViewer.seek(-.738,.135,16);
    });
    await done();
    assert.equal(await digest(page), first);
    await page.evaluate(() => {
      const slider = document.querySelector('#rotation');
      slider.value = 0; slider.dispatchEvent(new Event('input'));
    });
    await page.waitForFunction(() => location.hash.includes('palette=42,0,'));
    await done();
    assert.notEqual(await digest(page), first);
    // Reload an odd-sized home view with the demo defaults.
    await page.setViewportSize({width:321,height:241});
    await page.goto(root + 'shared.html?page&test');
    await done();
    assert.equal(await digest(page), await fileHash('builds/checks/home.rgba'));
    await page.setViewportSize({width:768,height:512});
    let run = 0, reference;
    for (const file of ['still','shared','shared','still','still','shared']) {
      const shared = file === 'shared';
      // A zero fade separates the renderer cost from the reference's deliberate animation.
      await page.goto(root + file + '.html?page&test&fade=0&run=' + (++run) + fixture);
      const mark = shared ? 'shared-done' : 'still-done';
      await page.waitForFunction(name => performance.getEntriesByName(name).length > 0, mark);
      const measured = await page.evaluate(([first,done]) => [first,done].map(name =>
        Math.round(performance.getEntriesByName(name)[0].startTime)), [shared?'shared-preview':'still-step-32',mark]);
      const hash = await digest(page);
      console.log(file, '768x512 navigation to first pass / settled ms:', ...measured, hash);
      if (file === 'still') reference = hash;
      else assert.equal(hash, reference);
    }
    for (const file of ['still', 'shared']) {
      const margin = await browser.newPage({viewport:{width:320,height:240}});
      try {
        // Keep the first projected frame visible before any new samples arrive.
        await margin.addInitScript(() => {
          window.Worker = class extends Worker {
            constructor(...args) {
              super(...args);
              this.addEventListener('message', e => { if (window.holdReplies) e.stopImmediatePropagation(); }, true);
            }
          };
        });
        await margin.goto(root + file + '.html?page&test&fade=0#view=-1.8,0.05,8');
        await margin.waitForFunction(f => performance.getEntriesByName(f + '-done').length, file);
        await margin.waitForTimeout(1000);
        await margin.evaluate(() => { window.holdReplies = true; });
        await margin.mouse.move(160,120);
        await margin.mouse.wheel(0,200);
        await margin.waitForFunction(() => Number(new URLSearchParams(location.hash.slice(1)).get('view').split(',')[2]) < 7);
        const colored = await margin.evaluate(() => {
          const pixels = document.querySelector('canvas').getContext('2d').getImageData(0,0,320,240).data;
          let n = 0;
          for (let y = 0; y < 240; y++) for (let x = 0; x < 320; x++) {
            if (x >= 15 && x < 305 && y >= 15 && y < 225) continue;
            const i = (y * 320 + x) * 4;
            if (pixels[i] !== pixels[i+1] || pixels[i+1] !== pixels[i+2]) n++;
          }
          return n;
        });
        assert.equal(colored, 15900, file + ' exposed border');
        if (file === 'shared') {
          await margin.goto(root + 'shared.html?page&test&fade=0#view=-0.519,0.477,32');
          await margin.waitForFunction(() => window.sharedViewer?.stats().completed && !sharedViewer.stats().pendingWorkers);
          await margin.evaluate(() => { window.holdReplies = true; });
          const native = await fs.readFile('builds/checks/motion.rgba');
          const views = [[-.519, .477, 17], [-.49, .48, 17], [-1.6, .8, 8]];
          const bytes = 320 * 240 * 4;
          assert.equal(native.length, views.length * bytes);
          for (const [i, view] of views.entries()) {
            await margin.evaluate(async view => {
              sharedViewer.seek(...view);
              await new Promise(requestAnimationFrame);
            }, view);
            const expected = createHash('sha256').update(native.subarray(i * bytes, (i + 1) * bytes)).digest('hex');
            assert.equal(await digest(margin), expected, 'native/Wasm motion frame ' + (i + 1));
          }
          // Cross the old margin on a pan and zoom before the next worker reply.
          const black = await margin.evaluate(async () => {
            const canvas = document.querySelector('canvas');
            const ctx = canvas.getContext('2d');
            let total = 0;
            for (const pan of [true, false]) for (let i = 0; i <= 12; i++) {
              sharedViewer.seek(-1.6 + (pan ? .45 * i / 12 : 0), .8, pan ? 32 : 32 / 2 ** (3 * i / 12));
              await new Promise(requestAnimationFrame);
              const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
              for (let j = 0; j < pixels.length; j += 4)
                if (!(pixels[j] | pixels[j + 1] | pixels[j + 2])) total++;
            }
            return total;
          });
          assert.equal(black, 0, 'black placeholders in the exterior during sustained navigation');
          // An exterior orbit near the parabolic cusp takes over 2,048
          // iterations. Keep replies held while changing the camera.
          for (const zoom of [1e13, 5e12, 2.5e12, 5e12, 1e13]) {
            const missing = await margin.evaluate(async zoom => {
              sharedViewer.seek(.250001, 0, zoom);
              await new Promise(requestAnimationFrame);
              const canvas = document.querySelector('canvas');
              const rgba = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data;
              for (let i = 0; i < rgba.length; i += 4)
                if (!(rgba[i] | rgba[i + 1] | rgba[i + 2])) return true;
              return false;
            }, zoom);
            assert.equal(missing, false, 'unfinished deep orbit displayed as black');
          }
        }
      } finally { await margin.close(); }
    }
    for (const [label, url] of [
      ['spike', root + 'shared.html'], ['checkpoint', root + 'still.html'],
      ...(process.env.BASELINE_URL ? [['frozen', process.env.BASELINE_URL + '/still.html']] : []),
    ]) {
      const shared = label === 'spike';
      await page.setViewportSize({width:320,height:240});
      const settled = async () => {
        if (shared) return done();
        await page.waitForFunction(() => performance.getEntriesByName('still-done').length &&
          !mandelbrotPalette.diagnostics().fading);
      };
      await page.goto(url + '?test&page&fade=0' + fixture);
      await settled();
      assert.equal(await digest(page), first, label + ' direct 16x');
      await page.mouse.move(160,120);
      const start = await page.evaluate(() => location.hash);
      await page.mouse.wheel(0,200);
      await page.waitForFunction(old => location.hash !== old, start);
      await settled();
      const pathHash = await digest(page);
      const landed = page.url();
      await page.goto('about:blank');
      await page.goto(landed);
      await settled();
      const coldHash = await digest(page);
      console.log(label, 'noninteger zoom-out matches fresh reopen:', pathHash === coldHash);
      if (shared) assert.equal(pathHash, coldHash);
    }
  } finally {
    if (browser) await browser.close();
    server.kill();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
