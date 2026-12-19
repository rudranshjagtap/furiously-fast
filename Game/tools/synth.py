# Generates every Phone Racer sound effect from scratch (sine/saw waves and noise),
# so they have no copyright owner and need no licence. Output: 16-bit mono WAV.
import numpy as np, wave, sys, os
SR = 22050
out = sys.argv[1]
rng = np.random.default_rng(7)

def t(sec): return np.arange(int(SR * sec)) / SR
def env(n, a=0.005, r=0.1):
    e = np.ones(n); na = max(1, int(a * SR)); nr = max(1, int(r * SR))
    e[:na] = np.linspace(0, 1, na); e[-nr:] *= np.linspace(1, 0, nr); return e
def lowpass(x, k):
    y = np.empty_like(x); acc = 0.0
    for i, v in enumerate(x): acc += k * (v - acc); y[i] = acc
    return y
def save(name, x, gain=0.8):
    x = x / (np.max(np.abs(x)) + 1e-9) * gain
    with wave.open(os.path.join(out, name), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes((x * 32767).astype("<i2").tobytes())
    print(name, len(x))

# Engine loop: 1 s, every frequency a whole number of Hz, so it loops without a click.
tt = t(1.0)
eng = sum(np.sin(2 * np.pi * 55 * h * tt + h) / h ** 1.1 for h in range(1, 14))
eng *= 0.75 + 0.25 * np.sin(2 * np.pi * 22 * tt)  # cylinder pulse wobble
save("engine.wav", eng, 0.7)

# Tyre squeal loop: band of noise, ends cross-faded so it loops cleanly.
n = int(SR * 0.6); f = int(SR * 0.05)
nz = rng.standard_normal(n + f)
sq = lowpass(nz, 0.35) - lowpass(nz, 0.08)
sq = sq * (1 + 0.3 * np.sin(2 * np.pi * 9 * np.arange(n + f) / SR))
head = sq[:f] * np.linspace(0, 1, f) + sq[n:n + f] * np.linspace(1, 0, f)
sq = np.concatenate([head, sq[f:n]])
save("drift.wav", sq, 0.5)

def tone(freq, sec, shape="sq"):
    x = t(sec); s = np.sin(2 * np.pi * freq * x)
    if shape == "sq": s = np.tanh(4 * s)
    return s * env(len(x), 0.003, sec * 0.5)
save("count.wav", tone(587, 0.22))
save("go.wav", np.concatenate([tone(1175, 0.55) + 0.5 * tone(1760, 0.55, "sin")]))
save("lap.wav", np.concatenate([tone(880, 0.12), tone(1319, 0.3)]))
notes = [523, 659, 784, 1047]
save("finish.wav", np.concatenate([tone(f, 0.13) for f in notes[:-1]] + [tone(1047, 0.7) + 0.6 * tone(784, 0.7, "sin")]))

# Boost: rising sweep + rushing noise.
x = t(0.7); fr = 180 + 900 * (x / 0.7) ** 1.5
sweep = np.tanh(3 * np.sin(2 * np.pi * np.cumsum(fr) / SR))
rush = lowpass(rng.standard_normal(len(x)), 0.25)
save("boost.wav", (sweep * 0.6 + rush * 0.8) * env(len(x), 0.02, 0.35))

# Bump: low thud + click.
x = t(0.25)
thud = np.sin(2 * np.pi * (110 - 60 * x / 0.25) * x) * np.exp(-x * 22)
click = rng.standard_normal(len(x)) * np.exp(-x * 90)
save("bump.wav", thud + 0.4 * click)

# Drift charge ready: small sparkle.
save("spark.wav", np.concatenate([tone(1568, 0.06, "sin"), tone(2093, 0.12, "sin")]), 0.5)
