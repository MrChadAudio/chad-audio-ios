// a loud synthetic song (same numbers on every machine): kick, bass, chords, voice-like lead, snare, hats, one ringing resonance
var SR = 44100, SECS = 40, n = SR * SECS, out = new Float32Array(2 * n);
var seed = 1;
function rnd() { seed = (seed * 16807) % 2147483647; return seed / 1073741823.5 - 1; }
var P = 2 * Math.PI, spb = Math.round(SR * 60 / 124), lp = 0, hp = 0, ph = [0, 0, 0, 0, 0], prev = 0;
var ch = [[220, 261.6, 329.6], [174.6, 220, 261.6], [130.8, 164.8, 196], [196, 246.9, 293.7]];
for (var i = 0; i < n; i++) {
  var b = Math.floor(i / spb), tb = (i % spb) / SR, bar = Math.floor(b / 4), c = ch[bar % 4], loud = Math.floor(bar / 4) % 3 === 0 ? 0.55 : 1;
  var kick = Math.sin(P * (48 * tb + 5.5 * (1 - Math.exp(-tb * 28)))) * Math.exp(-tb * 7) * 0.75;
  ph[0] += c[0] / 4 / SR; var bass = Math.tanh(2.2 * Math.sin(P * ph[0])) * 0.24 * (1 - Math.exp(-tb * 14));
  var L = 0, R = 0;
  for (var k = 0; k < 3; k++) { ph[1 + k] += c[k] / SR; for (var h = 1; h < 9; h++) { var s = Math.sin(P * ph[1 + k] * h) / h * 0.05; L += s * (1 + 0.3 * Math.sin(k + h)); R += s * (1 - 0.3 * Math.sin(k + h)); } }
  var w = rnd(), w2 = rnd();
  hp = w - prev; prev = w;
  var hat = hp * 0.16 * Math.exp(-((i % (spb >> 1)) / SR) * 55), sn = b % 2 ? (w * 0.32 + Math.sin(P * 190 * tb) * 0.25) * Math.exp(-tb * 17) : 0;
  ph[4] += c[1] * 2 * (1 + 0.006 * Math.sin(P * 5.2 * i / SR)) / SR;
  var env = Math.max(0, Math.sin(P * i / SR * 0.9)), v = 0; for (var q = 1; q < 14; q++) v += Math.sin(P * ph[4] * q) * Math.exp(-Math.pow((c[1] * 2 * q - 1900) / 1500, 2)) * 0.09;
  lp += (w2 - lp) * 0.5; v = v * env + (w2 - lp) * 0.09 * Math.max(0, Math.sin(P * i / SR * 1.7) - 0.8) * 5;
  var ring = Math.sin(P * 3300 * i / SR) * 0.02 * env, m = (kick + bass + sn + v + ring) * loud;
  out[2 * i] = Math.max(-0.99, Math.min(0.99, 1.15 * (m + (L + hat) * loud))); out[2 * i + 1] = Math.max(-0.99, Math.min(0.99, 1.15 * (m + (R + hat * 0.8) * loud)));
}
