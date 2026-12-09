import {embedMarkup, viewerURL} from './share.js';

const frame = document.getElementById('viewer');
const stage = document.getElementById('stage');
const openView = document.getElementById('open-view');
const status = document.getElementById('status');
let fragment = location.hash.startsWith('#view=') ? location.hash : '';
frame.src = viewerURL(fragment);
openView.href = viewerURL(fragment, true);

window.addEventListener('message', event => {
  if (event.source !== frame.contentWindow || event.origin !== location.origin ||
      typeof event.data?.view !== 'string' || !event.data.view.startsWith('#view=')) return;
  fragment = event.data.view;
  openView.href = viewerURL(fragment, true);
});
openView.addEventListener('click', async event => {
  if (!document.fullscreenEnabled || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  try { await stage.requestFullscreen(); }
  catch { location.assign(openView.href); }
});
document.getElementById('embed').addEventListener('click', async () => {
  // Read at click time as a wheel update can precede delivery of its message.
  const current = frame.contentWindow.location.hash || fragment;
  const markup = embedMarkup(current);
  try {
    await navigator.clipboard.writeText(markup);
    document.getElementById('copy-fallback').hidden = true;
    status.textContent = 'Embed code copied.';
  } catch {
    const input = document.getElementById('markup');
    document.getElementById('copy-fallback').hidden = false;
    input.value = markup;
    input.select();
    status.textContent = 'Select and copy the embed code.';
  }
});
