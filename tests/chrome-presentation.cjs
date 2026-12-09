// Trace only the renderer main thread's camera submissions and Chrome's
// presentation feedback. Canvas readback would change the workload.
const assert = require('node:assert/strict');

async function startTrace(cdp, page, shared) {
  const events = [];
  cdp.on('Tracing.dataCollected', ({value}) => events.push(...value));
  await page.evaluate(() => {
    let sequence = 0;
    window.addEventListener('wheel', e => {
      if (!e.isTrusted) return;
      sequence++;
      performance.mark('mset-input/' + sequence, {startTime: e.timeStamp});
      performance.mark('mset-received/' + sequence);
      (window.packetCounts ??= []).push(window.sharedViewer?.stats().transfers ?? 0);
    }, true);
    window.addEventListener('wheel', () => performance.mark('mset-target/' + sequence + '/' + window.targetZoom()));
    window.markCamera = zoom => performance.mark('mset-camera/' + zoom);
  });
  await cdp.send('Tracing.start', {categories: 'devtools.timeline,blink.user_timing', transferMode: 'ReportEvents'});
  return async (selected = []) => {
    const complete = new Promise(resolve => cdp.once('Tracing.tracingComplete', resolve));
    await cdp.send('Tracing.end');
    await complete;
    return summarize(events, shared, selected);
  };
}

function summarize(events, shared, selected) {
  const marks = events.filter(e => e.name.startsWith('mset-')).sort((a,b) => a.ts - b.ts);
  const {pid, tid} = marks[0];
  const main = events.filter(e => e.pid === pid && e.tid === tid).sort((a,b) => a.ts - b.ts);
  const frames = [], presented = new Map(), wheels = new Map();
  let frame;
  for (const e of main) {
    if (e.name === 'AnimationFrame' && e.ph === 'b') {
      frame = {id: e.args.id, start: e.ts};
    } else if (e.name === 'AnimationFrame' && e.ph === 'e' && frame) {
      frames.push(frame);
      frame = null;
    } else if (e.name === 'AnimationFrame::Presentation') {
      presented.set(e.args.id, e.ts);
    } else if (e.name.startsWith('mset-camera/') && frame) {
      frame.zoom = Number(e.name.split('/')[1]);
      frame.draw = e.ts;
    } else if (/^mset-(input|received|target)\//.test(e.name)) {
      const [kind, seq, zoom] = e.name.slice(5).split('/');
      const w = wheels.get(seq) ?? {};
      w[kind] = kind === 'target' ? Number(zoom) : e.ts;
      wheels.set(seq, w);
    }
  }
  function distribution(us) {
    const sorted = us.sort((a,b) => a-b);
    return [.5,.95].map(q => +(sorted[Math.ceil(q*sorted.length)-1] / 1000).toFixed(2));
  }
  const inputs = [...wheels.values()].sort((a,b) => a.received-b.received);
  const selectedMs = {}, selectedStages = {};
  const delivered = [], endToEnd = [], queue = [], after = [], submit = [], compositor = [], intervals = [];
  for (const [i,w] of inputs.entries()) {
    queue.push(w.received - w.input);
    const next = inputs[i+1]?.received ?? Infinity;
    // A later wheel can revisit the same zoom on a reversal.
    const f = frames.find(f => f.draw >= w.received && f.draw < next &&
      Math.abs(f.zoom / w.target - 1) < 1e-12 && presented.has(f.id));
    if (!f) continue;
    const end = presented.get(f.id);
    if (selected.includes(i+1)) {
      selectedMs[i+1] = (end-w.received)/1000;
      selectedStages[i+1] = {dispatchToCanvasMs:(f.draw-w.received)/1000, canvasToPresentationMs:(end-f.draw)/1000};
    }
    delivered.push(end);
    endToEnd.push(end - w.input);
    after.push(end - w.received);
    submit.push(f.draw - w.received);
    compositor.push(end - f.draw);
  }
  assert.ok(delivered.length > inputs.length / 2, 'too few camera submissions matched Chrome presentation feedback');
  for (let i=1; i<delivered.length; i++) if (delivered[i] > delivered[i-1]) intervals.push(delivered[i]-delivered[i-1]);
  return {...(selected.length && {selectedMs, selectedStages}), inputs: inputs.length, matched: delivered.length, queueMs: distribution(queue),
    dispatchToPresentationMs: distribution(after), inputToPresentationMs: distribution(endToEnd),
    presentedGapMs: distribution(intervals),
    ...(shared && {dispatchToCanvasMs: distribution(submit), canvasToPresentationMs: distribution(compositor)})};
}
module.exports = {startTrace};
