// Measure main-thread input handling separately from presentation or refinement.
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
    await page.locator('#brightness').focus();
    await page.evaluate(() => {
      window.brightnessSteps = [];
      let start;
      document.addEventListener('input', event => {
        if (event.isTrusted && event.target.id === 'brightness') start = performance.now();
      }, true);
      document.addEventListener('input', event => {
        if (event.isTrusted && event.target.id === 'brightness')
          brightnessSteps.push({value: event.target.valueAsNumber, ms: performance.now() - start});
      });
    });
    for (let i = 0; i < 8; i++) {
      await page.keyboard.press('ArrowUp');
      await page.waitForTimeout(100);
    }
    const steps = await page.evaluate(() => brightnessSteps);
    assert.deepEqual(steps.map(step => step.value), [119,120,121,122,123,124,125,126]);
    console.log(JSON.stringify({viewer: address, steps}));
  } finally { await page.close(); }
}

(async () => {
  const addresses = process.argv.slice(2);
  assert(addresses.length, 'Supply viewer URLs in the desired replay order.');
  const browser = await chromium.launch({channel: 'chrome'});
  try { for (const address of addresses) await measure(browser, address); }
  finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
