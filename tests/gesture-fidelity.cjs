// Runs in the browser. Each frame contains the central 256-pixel crop at
// (640,384) and its camera [left, top, world units per pixel].
function installFidelityMeter() {
  window.gestureFidelity = framesRead => {
    const at = (f,x,y,c) => framesRead[f].pixels[4*(256*y+x)+c];
    function contrast(f) {
      let sum=0;
      for(let y=16;y<240;y++) for(let x=16;x<239;x++) for(let c=0;c<3;c++)
        sum+=Math.abs(at(f,x+1,y,c)-at(f,x,y,c))+Math.abs(at(f,y,x+1,c)-at(f,y,x,c));
      return sum/(2*224*223*3);
    }
    function sample(f,x,y,c) {
      const a=framesRead[0].cam,b=framesRead[f].cam,r=a[2]/b[2];
      const px=(a[0]+640+x+.5)*r-b[0]-640.5, py=(a[1]+384+y+.5)*r-b[1]-384.5;
      const ix=Math.floor(px),iy=Math.floor(py),dx=px-ix,dy=py-iy;
      if (ix<0 || iy<0 || ix>=255 || iy>=255) throw Error('World-space probe outside the captured crop');
      return (at(f,ix,iy,c)*(1-dx)+at(f,ix+1,iy,c)*dx)*(1-dy)+
        (at(f,ix,iy+1,c)*(1-dx)+at(f,ix+1,iy+1,c)*dx)*dy;
    }
    function excursions(f) {
      let count=0, sites=0;
      for(let y=26;y<229;y+=2) for(let x=26;x<229;x+=2) {
        sites++;
        for(let c=0;c<3;c++) {
          const v=sample(f,x+.371,y+.629,c);
          const a=v-sample(f-1,x+.371,y+.629,c), b=v-sample(f+1,x+.371,y+.629,c);
          if(a*b>0 && Math.min(Math.abs(a),Math.abs(b))>20) {count++;break;}
        }
      }
      return {count, sites, percent:100*count/sites};
    }
    return {contrast:framesRead.map((_,i)=>contrast(i)), excursions:[excursions(8),excursions(24)]};
  };
}
module.exports = {installFidelityMeter};
