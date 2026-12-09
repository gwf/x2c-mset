// Measure main-thread dial handling and presentation of the next Chrome animation frame.
const assert = require('node:assert/strict');
const {chromium} = require('playwright');

async function measure(browser, address) {
  const page = await browser.newPage({viewport: {width: 768, height: 512}, deviceScaleFactor: 2});
  try {
    const url = new URL(address);
    url.searchParams.set('page', '');
    url.searchParams.set('test', '');
    url.hash = 'view=-0.738,0.135,16&palette=1740915533,0,3,3,67,144,118';
    await page.goto(url.href);
    await page.waitForFunction(() => window.sharedViewer
      ? sharedViewer.stats().completed && !sharedViewer.stats().pendingWorkers
      : performance.getEntriesByName('still-done').length);
    await page.waitForTimeout(750);
    await page.locator('#tray').evaluate(button => button.click());
    const cdp = await page.context().newCDPSession(page);
    const trace = [];
    cdp.on('Tracing.dataCollected', ({value}) => trace.push(...value));
    await cdp.send('Tracing.start', {categories:'devtools.timeline,blink.user_timing',transferMode:'ReportEvents'});
    const rows = [];
    for (const [dial, initial] of [['brightness',118], ['saturation',67]]) {
      await page.locator('#' + dial).focus();
      await page.evaluate(dial => {
        window.dialSteps = [];
        let start;
        const input = document.getElementById(dial);
        input.addEventListener('input', event => {
          if (!event.isTrusted) return;
          start = performance.now();
          const label = dial + '/' + input.value;
          performance.mark('dial-input/' + label, {startTime:event.timeStamp});
          requestAnimationFrame(() => performance.mark('dial-frame/' + label));
        }, true);
        document.addEventListener('input', event => {
          if (event.isTrusted && event.target === input)
            dialSteps.push({value: input.valueAsNumber, ms: performance.now() - start});
        });
      }, dial);
      for (let i = 0; i < 8; i++) {
        await page.keyboard.press('ArrowUp');
        await page.waitForTimeout(100);
      }
      const steps = await page.evaluate(() => dialSteps);
      assert.deepEqual(steps.map(step => step.value), Array.from({length:8}, (_,i) => initial+i+1));
      rows.push({viewer:address, dial, steps});
    }
    const stopped = new Promise(resolve => cdp.once('Tracing.tracingComplete',resolve));
    await cdp.send('Tracing.end');
    await stopped;
    // Match each input to Chrome's presentation feedback for its next animation frame.
    const events = trace.filter(e => e.name.startsWith('dial-') || e.name.startsWith('AnimationFrame'))
      .sort((a,b) => a.ts-b.ts);
    const {pid,tid} = events.find(e => e.name.startsWith('dial-input/'));
    const inputs = new Map(), frames = new Map(), presented = new Map();
    let frame;
    for (const e of events.filter(e => e.pid === pid && e.tid === tid)) {
      if (e.name === 'AnimationFrame' && e.ph === 'b') frame = e.args.id;
      if (e.name === 'AnimationFrame' && e.ph === 'e') frame = undefined;
      if (e.name === 'AnimationFrame::Presentation') presented.set(e.args.id,e.ts);
      if (e.name.startsWith('dial-input/')) inputs.set(e.name.slice(11),e.ts);
      if (e.name.startsWith('dial-frame/') && frame !== undefined) frames.set(e.name.slice(11),frame);
    }
    for (const row of rows) {
      for (const step of row.steps) {
        const label = row.dial + '/' + step.value;
        const shown = presented.get(frames.get(label));
        step.presentationMs = shown ? (shown-inputs.get(label))/1000 : null;
      }
      console.log(JSON.stringify(row));
    }
  } finally { await page.close(); }
}

(async () => {
  const addresses = process.argv.slice(2);
  assert(addresses.length, 'Supply viewer URLs in the desired replay order.');
  const browser = await chromium.launch({channel: 'chrome'});
  try { for (const address of addresses) await measure(browser, address); }
  finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
