// Run against a served still.html or shared.html. CDP injects trusted input
// at a fixed rate regardless of how quickly the renderer handles each event.
const assert = require('node:assert/strict');
const {setTimeout: delay} = require('node:timers/promises');
const {chromium} = require('playwright');
const palette = '1740915533,0,3,3,67,144,118';
const boundary = [-.5190637251986551, .47663772949624233];
const baselineZoom = 40.93833443467833;

async function replay(browser, url, kind, edges) {
  const shared = url.pathname.endsWith('/shared.html');
  const script = shared ? 'shared' : 'still';
  const page = await browser.newPage({viewport: {width: 768, height: 512}, deviceScaleFactor: 2});
  try {
    // Observe the camera drawn to the canvas. The URL can lead the display.
    await page.route('**/' + script + '.js*', async route => {
      const response = await route.fetch();
      let body = await response.text();
      if (shared) {
        const draw = 'ctx.putImageData(new ImageData(bytes, canvas.width, canvas.height), 0, 0);';
        assert.ok(body.includes(draw));
        body = body.replace(draw, draw + '\nwindow.drawn = [core._view_real(), core._view_imaginary(), core._view_zoom()];');
        body += '\nwindow.readCamera = () => window.drawn;';
      } else {
        body += '\nwindow.readCamera = () => displayedCamera && [(displayedCamera.left + width/2) * displayedCamera.scale, -(displayedCamera.top + height/2) * displayedCamera.scale, homeScale / displayedCamera.scale];';
      }
      await route.fulfill({response, body});
    });
    const pan = kind === 'pan';
    if (edges) await page.addInitScript(() => {
      window.Worker = class extends Worker {
        constructor(...args) {
          super(...args);
          this.addEventListener('message', e => { if (window.holdReplies) e.stopImmediatePropagation(); }, true);
        }
      };
    });
    const start = pan || edges ? [-1.6, .8, 32] : [...boundary, kind === 'out' ? baselineZoom : baselineZoom / 8];
    url.searchParams.set('page', '');
    url.hash = 'view=' + start + '&palette=' + palette;
    await page.goto(String(url));
    await page.waitForFunction(name => window.readCamera?.() && performance.getEntriesByName(name + '-done').length, script);
    await page.waitForTimeout(550);
    const canvas = await page.locator('canvas').first().evaluate(c => [c.width, c.height]);
    assert.deepEqual(canvas, [1536, 1024]);
    await page.evaluate(edges => {
      window.holdReplies = edges;
      window.black = 0;
      const canvas = document.querySelector('canvas');
      function checkEdges() {
        const w = canvas.width, h = canvas.height, d = 4, ctx = canvas.getContext('2d');
        for (const rect of [[0,0,w,d], [0,h-d,w,d], [0,d,d,h-2*d], [w-d,d,d,h-2*d]]) {
          const {data} = ctx.getImageData(...rect);
          for (let i = 0; i < data.length; i += 4) if (!(data[i] | data[i+1] | data[i+2])) black++;
        }
      }
      window.trace = [];
      window.inputStart = null;
      function input(event) {
        if (event.isTrusted && (event.buttons || event.type === 'wheel')) window.inputStart ??= event.timeStamp;
      }
      addEventListener('pointermove', input, true);
      addEventListener('wheel', input, true);
      let last = String(readCamera());
      function frame() {
        const camera = readCamera();
        if (String(camera) !== last) {
          last = String(camera);
          trace.push([performance.now(), ...camera]);
          if (edges) checkEdges();
        }
        requestAnimationFrame(frame);
      }
      requestAnimationFrame(frame);
    }, edges);
    const session = await page.context().newCDPSession(page);
    const x = pan ? 115 : 384;
    const mouse = options => session.send('Input.dispatchMouseEvent', {x, y: 256, ...options});
    await mouse({type: 'mouseMoved'});
    if (pan) await mouse({type: 'mousePressed', button: 'left', buttons: 1, clickCount: 1});
    const begin = performance.now(), events = [];
    for (let i = 1; i <= 48; i++) {
      await delay(Math.max(0, begin + i * 1000 / 60 - performance.now()));
      events.push(mouse(pan ? {type: 'mouseMoved', x: x + 11*i, button: 'left', buttons: 1} :
        {type: 'mouseWheel', deltaX: 0, deltaY: (kind === 'out' ? 1 : -1) * 600*Math.LN2 / (48*Math.log(1.2))}));
    }
    await Promise.all(events);
    if (pan) await mouse({type: 'mouseReleased', x: x + 528, button: 'left', clickCount: 1});
    await page.waitForTimeout(600);
    const {trace, inputStart, black} = await page.evaluate(() => ({trace, inputStart, black}));
    if (edges) assert.equal(black, 0, "uncolored pixel in the exterior border");
    assert.ok(inputStart !== null && trace.length > 1);
    const [,real,imaginary,zoom] = trace.at(-1);
    const end = pan ? [-1.6966552734375,.79998779296875,32] :
      edges ? [-1.599609375, .7998046875, 4] :
      kind === 'out' ? [-.5192642249263757,.47632616884095325,baselineZoom/8] :
        [-.5192642249263757,.47689867625542554,baselineZoom];
    // CDP serializes wheel deltas as floats. Both endpoints must agree to
    // a hundredth of a backing pixel and a tenth of a part per million in scale.
    const pixel = (3 / 1024) / zoom;
    assert.ok(Math.hypot(real - end[0], imaginary - end[1]) < .01 * pixel);
    assert.ok(Math.abs(zoom / end[2] - 1) < 1e-7);
    const intervals = trace.slice(1).map((row,i) => row[0]-trace[i][0]).sort((a,b) => a-b);
    const quantile = q => intervals[Math.ceil(q*intervals.length)-1];
    console.log(JSON.stringify({viewer: url.origin + url.pathname, kind, edges, cameras: trace.length, medianMs: quantile(.5),
      p95Ms: quantile(.95), firstMs: trace[0][0]-inputStart, lastMs: trace.at(-1)[0]-inputStart}));
  } finally { await page.close(); }
}

(async () => {
  const edges = process.argv.includes('--edges');
  const urls = process.argv.slice(2).filter(a => a !== '--edges');
  assert.ok(urls.length, 'Supply one or more local viewer URLs');
  const browser = await chromium.launch({channel: 'chrome'});
  try {
    for (const url of urls) for (const kind of (edges ? ['pan','out'] : ['pan','out','in'])) {
      await replay(browser, new URL(url), kind, edges);
    }
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exitCode = 1; });
