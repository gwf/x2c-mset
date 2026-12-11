import {formatAppFailure} from './app-support.js';
import {appIdentity} from './app-identity.js';
import createRenderer from './render.js';

const ready = createRenderer();
async function compute(data) {
  const core = await ready;
  const start = Number(core._view_jobs());
  core.HEAPU8.set(new Uint8Array(data), start);
  core._view_run();
  new Uint8Array(data).set(core.HEAPU8.subarray(start, start + data.byteLength));
  self.postMessage(data, [data]);
}

self.onmessage = ({data}) => compute(data).catch(error => self.postMessage({report: formatAppFailure(appIdentity, error)}));
