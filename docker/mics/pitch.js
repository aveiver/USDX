// Pitch detector (YIN) shared by the phone page and its test.
// detect(buf, sampleRate) -> frequency in Hz, or -1 when there's no clear pitch.
function detect(buf, fs) {
  const W = 1024;                                   // integration window
  const tauMin = Math.floor(fs / 1000), tauMax = Math.min(Math.floor(fs / 70), buf.length - W - 1);
  const d = new Float32Array(tauMax + 1);
  for (let tau = 1; tau <= tauMax; tau++) {         // difference function
    let sum = 0;
    for (let i = 0; i < W; i++) { const x = buf[i] - buf[i + tau]; sum += x * x; }
    d[tau] = sum;
  }
  let run = 0;                                      // cumulative mean normalised difference
  const cm = new Float32Array(tauMax + 1); cm[0] = 1;
  for (let tau = 1; tau <= tauMax; tau++) { run += d[tau]; cm[tau] = run ? d[tau] * tau / run : 1; }
  let tau = -1;
  for (let t = tauMin; t <= tauMax; t++) {
    if (cm[t] < 0.15) { while (t + 1 <= tauMax && cm[t + 1] < cm[t]) t++; tau = t; break; }
  }
  if (tau < 0) return -1;
  let t0 = tau;                                     // parabolic interpolation
  if (tau > 1 && tau < tauMax) {
    const a = cm[tau - 1], b = cm[tau], c = cm[tau + 1], den = a + c - 2 * b;
    if (den) t0 = tau + (a - c) / (2 * den);
  }
  return fs / t0;
}
function rms(buf) { let s = 0; for (let i = 0; i < buf.length; i++) s += buf[i] * buf[i]; return Math.sqrt(s / buf.length); }
function toMidi(f) { return 69 + 12 * Math.log2(f / 440); }
// Collects the small blocks a phone's audio worklet delivers (128 samples) and
// yields one {midi, vol} frame per 1024 samples, using the last 2048 samples.
class Framer {
  constructor(sampleRate) { this.fs = sampleRate; this.buf = new Float32Array(8192); this.n = 0; this.hop = 0; }
  push(block) {
    const out = [];
    if (this.n + block.length > this.buf.length) {      // keep only the newest 2048
      this.buf.copyWithin(0, this.n - 2048, this.n); this.n = 2048;
    }
    this.buf.set(block, this.n); this.n += block.length; this.hop += block.length;
    while (this.hop >= 1024 && this.n >= 2048) {
      this.hop -= 1024;
      const win = this.buf.subarray(this.n - 2048, this.n);
      const vol = rms(win.subarray(1024));
      const f = vol > 0.008 ? detect(win, this.fs) : -1;
      out.push({ midi: f > 0 ? toMidi(f) : -1, vol: Math.min(1, vol * 4) });
    }
    return out;
  }
}
if (typeof module !== 'undefined') module.exports = { detect, rms, toMidi, Framer };
