// CI: the page's own PEQ math (index.html: NO_GAIN, bqCoef, bandCoef), taken out of the page and run here, so the Mac app's
// filters are checked against exactly what the page does.   node pagemath.js index.html < in.json > out.json
// in: { coefs: [{ b, fs }], resp: [{ fs, f, preamp, bands }] }  out: { coefs: [k | null], resp: [dB] }
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
function grab(name){
  const i = src.indexOf("function " + name + "(");
  if (i < 0) throw new Error("no " + name + " in the page");
  let d = 0;
  for (let k = src.indexOf("{", i); k < src.length; k++){
    if (src[k] === "{") d++;
    else if (src[k] === "}" && --d === 0) return src.slice(i, k + 1);
  }
  throw new Error("unclosed " + name);
}
const ng = src.match(/const NO_GAIN = \{[^}]*\}/);
if (!ng) throw new Error("no NO_GAIN in the page");
const { bandCoef } = new Function(ng[0] + ";\n" + grab("bqCoef") + "\n" + grab("bandCoef") + "\nreturn { bqCoef, bandCoef };")();
function gainDB(bands, f, fs){
  const w = 2 * Math.PI * f / fs;
  let db = 0;
  for (const b of bands){
    const k = bandCoef(b, fs); if (!k) continue;
    const [b0, b1, b2, a1, a2] = k;
    const nr = b0 + b1 * Math.cos(w) + b2 * Math.cos(2 * w), ni = -(b1 * Math.sin(w) + b2 * Math.sin(2 * w));
    const dr = 1 + a1 * Math.cos(w) + a2 * Math.cos(2 * w), di = -(a1 * Math.sin(w) + a2 * Math.sin(2 * w));
    db += 10 * Math.log10((nr * nr + ni * ni) / (dr * dr + di * di));
  }
  return db;
}
const inp = JSON.parse(fs.readFileSync(0, "utf8"));
const out = {
  coefs: (inp.coefs || []).map(r => bandCoef(r.b, r.fs)),
  resp: (inp.resp || []).map(r => gainDB(r.bands, r.f, r.fs) + (r.preamp || 0)),
};
process.stdout.write(JSON.stringify(out));
