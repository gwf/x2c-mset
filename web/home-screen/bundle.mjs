// WebKit can fetch imports in dedicated workers outside the offline cache.
// Give the page and its workers the same self-contained renderer module.
import {writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {build} from 'rolldown';

const viewer = process.argv[2];
const bundle = await build({
  input:join(import.meta.dirname, 'renderer.mjs'),
  resolve:{alias:{viewer}}, platform:'browser', write:false,
  output:{format:'esm', codeSplitting:false, minify:true}
});
writeFileSync(join(viewer, 'shared-worker.js'), bundle.output[0].code);
writeFileSync(join(viewer, 'render.js'), "export {default} from './shared-worker.js';\n");
