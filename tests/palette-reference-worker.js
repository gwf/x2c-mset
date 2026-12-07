import createSampler from './candidate/sampler.js';
import {paletteWithStops,maxStopCount} from './candidate/palettes.js';
const ready=createSampler();
self.onmessage=async({data:{values,palette}})=>{
 const w=await ready,count=values.length;
 const input=BigInt(w._malloc(count*4)),output=BigInt(w._malloc(count*4));
 const map=BigInt(w._malloc(maxStopCount*4)),positions=BigInt(w._malloc(maxStopCount*4));
 const p=paletteWithStops(palette.seed,palette.stops,palette.contrast);
 w.HEAPF32.set(values,Number(input)/4);w.HEAPU8.set(p.colors,Number(map));w.HEAPF32.set(p.positions,Number(positions)/4);
 w._colorize_cyclic(output,input,BigInt(count),map,positions,palette.stops,palette.phase/360,.125*(palette.cycles ?? 1));
 const rgba=w.HEAPU8.slice(Number(output),Number(output)+count*4);
 for(const at of [input,output,map,positions])w._free(at);
 self.postMessage(rgba,[rgba.buffer]);
};
