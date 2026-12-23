"""Synthesises every OutlawDuels sound (docs/GUI.md section 8, docs/FEEL.md section 3).

Python standard library only, fixed seeds, so two runs give byte-identical files.
Nothing is sampled from a recording. Output: mono 44,100 Hz 16-bit WAV under
App/Resources/Audio/. Sounds that repeat in play have numbered variants (shot_1.wav ...);
AudioPlayer.swift picks one at random, so its variant counts must match the ones here.

    python tools/make_audio.py           # write all files
    python tools/make_audio.py --check   # write, then verify length and peak against the spec
"""

import math
import random
import struct
import sys
import wave
from pathlib import Path

SR = 44100
OUT = Path(__file__).resolve().parent.parent / "App" / "Resources" / "Audio"
TAU = 2 * math.pi


# ---------- building blocks ----------

def silence(seconds):
    return [0.0] * int(round(seconds * SR))


def white(n, rng):
    return [rng.uniform(-1.0, 1.0) for _ in range(n)]


def pink(n, rng):
    """Paul Kellet's economy pink-noise filter."""
    b0 = b1 = b2 = 0.0
    out = []
    for _ in range(n):
        w = rng.uniform(-1.0, 1.0)
        b0 = 0.99765 * b0 + w * 0.0990460
        b1 = 0.96300 * b1 + w * 0.2965164
        b2 = 0.57000 * b2 + w * 1.0526913
        out.append((b0 + b1 + b2 + w * 0.1848) * 0.25)
    return out


def decay(x, tau_s, attack_s=0.0):
    """Multiply by an exponential decay with time constant tau, after a linear attack."""
    a = max(1, int(attack_s * SR))
    out = []
    for i, v in enumerate(x):
        e = math.exp(-i / (tau_s * SR))
        if attack_s > 0 and i < a:
            e *= i / a
        out.append(v * e)
    return out


def sine(n, freq, phase=0.0):
    return [math.sin(TAU * freq * i / SR + phase) for i in range(n)]


def sweep(n, f_start, f_end, vibrato_hz=0.0, vibrato_depth=0.0, exponential=True):
    """Sine whose frequency moves from f_start to f_end over n samples."""
    out = []
    phase = 0.0
    for i in range(n):
        t = i / max(1, n - 1)
        if exponential:
            f = f_start * (f_end / f_start) ** t
        else:
            f = f_start + (f_end - f_start) * t
        if vibrato_hz:
            f *= 1.0 + vibrato_depth * math.sin(TAU * vibrato_hz * i / SR)
        phase += TAU * f / SR
        out.append(math.sin(phase))
    return out


def biquad(x, kind, f0, q=0.7071):
    """RBJ cookbook low-pass or high-pass."""
    w0 = TAU * f0 / SR
    alpha = math.sin(w0) / (2 * q)
    cw = math.cos(w0)
    if kind == "lp":
        b0, b1, b2 = (1 - cw) / 2, 1 - cw, (1 - cw) / 2
    elif kind == "hp":
        b0, b1, b2 = (1 + cw) / 2, -(1 + cw), (1 + cw) / 2
    else:
        raise ValueError(kind)
    a0, a1, a2 = 1 + alpha, -2 * cw, 1 - alpha
    b0, b1, b2, a1, a2 = b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0
    x1 = x2 = y1 = y2 = 0.0
    out = []
    for v in x:
        y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1, y2, y1 = x1, v, y1, y
        out.append(y)
    return out


def bandpass(x, lo, hi):
    return biquad(biquad(x, "hp", lo), "lp", hi)


def mix(*tracks):
    """Sum (samples, gain, offset_seconds) tuples into one list."""
    n = max(len(s) + int(round(off * SR)) for s, _, off in tracks)
    out = [0.0] * n
    for s, gain, off in tracks:
        o = int(round(off * SR))
        for i, v in enumerate(s):
            out[o + i] += v * gain
    return out


def fit(x, seconds, fade_s=0.004):
    """Cut or pad to an exact length and fade the last few ms so the file ends at zero."""
    n = int(round(seconds * SR))
    x = (x + [0.0] * n)[:n]
    f = min(n, int(fade_s * SR))
    for i in range(f):
        x[n - 1 - i] *= i / f
    return x


def normalise(x, peak_db):
    peak = max(abs(v) for v in x) or 1.0
    g = (10 ** (peak_db / 20.0)) / peak
    return [v * g for v in x]


def at_rms(x, rms_db, window_s):
    """Scale so the RMS of the first window_s seconds is rms_db (0 = full scale)."""
    head = x[:int(window_s * SR)]
    g = db(rms_db) / math.sqrt(sum(v * v for v in head) / len(head))
    return [v * g for v in x]


def db(gain_db):
    return 10 ** (gain_db / 20.0)


def pluck(freq, seconds, rng, damping=0.996, brightness=0.5):
    """Karplus-Strong plucked string."""
    period = max(2, int(round(SR / freq)))
    buf = [rng.uniform(-1.0, 1.0) for _ in range(period)]
    # Soften the excitation so the pluck is not harsh.
    for i in range(1, period):
        buf[i] = brightness * buf[i] + (1 - brightness) * buf[i - 1]
    out = []
    idx = 0
    for _ in range(int(seconds * SR)):
        nxt = (idx + 1) % period
        v = buf[idx]
        out.append(v)
        buf[idx] = damping * 0.5 * (v + buf[nxt])
        idx = nxt
    return out


def click(rng, lo, hi):
    """A 3 ms noise burst, band-passed, with a short ring-out."""
    burst = white(int(0.003 * SR), rng) + [0.0] * int(0.020 * SR)
    return decay(bandpass(burst, lo, hi), 0.006)


def saturate(x, drive):
    """Soft clip. Adds the harmonics that make low sounds audible on a phone speaker."""
    return [math.tanh(drive * v) for v in x]


def ratchet_click(rng, lo=3000, hi=7000, ring=(4100, 5900), ring_tau=0.0035):
    """One tooth of a revolver cylinder: a 1 ms noise tick plus two short metal modes."""
    n = int(0.024 * SR)
    burst = white(int(0.001 * SR), rng) + [0.0] * (n - int(0.001 * SR))
    tick = normalise(bandpass(burst, lo, hi), 0.0)
    modes = [(decay(sine(n, f * rng.uniform(0.97, 1.03)), ring_tau, attack_s=0.0003), g, 0.0)
             for f, g in zip(ring, (0.40, 0.25))]
    return mix((tick, 1.0, 0.0), *modes)


def write(rel_path, samples):
    path = OUT / rel_path
    path.parent.mkdir(parents=True, exist_ok=True)
    frames = b"".join(
        struct.pack("<h", max(-32767, min(32767, int(round(v * 32767))))) for v in samples)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(frames)


# ---------- recipes (docs/GUI.md section 8) ----------

def make_draw_clicks(rng):
    """The two light clicks under "DRAW"."""
    c1 = click(rng, 2000, 6000)
    c2 = click(rng, 2000, 6000)
    return mix((c1, 1.0, 0.0), (c2, db(3), 0.070))


def make_shot(rng):
    """Crack, body and tail (docs/FEEL.md section 3.2), 0.70 s."""
    # Crack: 2 ms of noise at 2-8 kHz, the first thing the ear gets.
    n = int(0.030 * SR)
    burst = white(int(0.002 * SR), rng) + [0.0] * (n - int(0.002 * SR))
    crack = normalise(decay(bandpass(burst, 2000, 8000), 0.006), 0.0)

    # Body: a falling thump plus low-mid noise. Crack and body are clipped together, which
    # makes them one punch and gives the thump harmonics a phone speaker can play.
    n = int(0.30 * SR)
    pitch = rng.uniform(0.92, 1.08)
    sweep_n = int(0.12 * SR)
    thump = decay(sweep(sweep_n, 180 * pitch, 60 * pitch), rng.uniform(0.045, 0.055), attack_s=0.001)
    blast = decay(bandpass(white(n, rng), 200, 900), rng.uniform(0.040, 0.048), attack_s=0.001)
    blast = at_rms(blast, -10, 0.040)
    punch = saturate(mix((crack, db(rng.uniform(-1.0, 1.0)), 0.0), (thump, 0.45, 0.001),
                         (blast, 1.0, 0.001)), 3.0)
    punch = at_rms(punch, -7, 0.040)

    # Tail: low-passed noise 14 dB under the punch, and one slap off the far wall about
    # 120 ms later. Levels are RMS over the first 40 ms of each part.
    wash = decay(biquad(white(int(0.69 * SR), rng), "lp", 1200), rng.uniform(0.200, 0.240), attack_s=0.012)
    slap = decay(biquad(white(int(0.30 * SR), rng), "lp", 1200), rng.uniform(0.050, 0.070), attack_s=0.008)

    out = mix((punch, 1.0, 0.0), (at_rms(wash, -21, 0.040), 1.0, 0.008),
              (at_rms(slap, -21, 0.040), 1.0, rng.uniform(0.112, 0.128)))
    return fit(out, 0.70, fade_s=0.080)


def make_cylinder(rng):
    """Cylinder ratchet: two 1 ms clicks 18 ms apart, the second one the stop dropping in."""
    gap = 0.018 * rng.uniform(0.94, 1.06)
    return mix((ratchet_click(rng), db(-3), 0.0), (ratchet_click(rng), 1.0, gap))


def make_cock(rng):
    """Hammer pulled back: a light click, then the sear catching with a 60 Hz thump."""
    c1 = normalise(click(rng, 2000, 6000), 0.0)
    c2 = normalise(click(rng, 1500, 5000), 0.0)
    n = int(0.12 * SR)
    f = 60 * rng.uniform(0.95, 1.05)
    # 60 Hz alone is silent on a phone speaker; the 3f and 5f modes carry the weight there.
    thump = mix((decay(sine(n, f), 0.030, attack_s=0.001), 0.9, 0.0),
                (decay(sine(n, 3 * f), 0.018, attack_s=0.0005), 0.5, 0.0),
                (decay(sine(n, 5.2 * f), 0.010, attack_s=0.0005), 0.35, 0.0))
    at = 0.070 * rng.uniform(0.93, 1.07)
    return mix((c1, db(-5), 0.0), (c2, 0.9, at), (thump, 0.8, at))


def make_dry(rng):
    """Hammer on an empty chamber: a click and a short hollow tube mode, no low end."""
    n = int(0.05 * SR)
    tube = decay(sine(n, 1150 * rng.uniform(0.94, 1.06)), 0.006, attack_s=0.0005)
    return mix((normalise(click(rng, 1500, 4000), 0.0), 1.0, 0.0), (tube, 0.55, 0.001))


def make_reload(rng):
    """Six ratchet clicks over 240 ms (the HUD cylinder's spin), then the hammer."""
    parts = []
    for k in range(6):
        onset = 0.048 * k + (rng.uniform(-0.004, 0.004) if 0 < k < 5 else 0.0)
        parts.append((ratchet_click(rng), db(-7 + 0.6 * k), onset))
    return mix(*parts, (normalise(make_cock(rng), 0.0), 1.0, 0.300))


def make_hit_wood(rng):
    """A plank being struck: 320 Hz knock with one upper wood mode, plus 1-3 kHz splinter noise."""
    n = int(0.14 * SR)
    f = 320 * rng.uniform(0.95, 1.05)
    knock = mix((decay(sine(n, f), 0.022, attack_s=0.0005), 1.0, 0.0),
                (decay(sine(n, f * rng.uniform(2.3, 2.6)), 0.010, attack_s=0.0005), 0.40, 0.0))
    chip = normalise(decay(bandpass(white(n, rng), 1000, 3000), rng.uniform(0.007, 0.011)), 0.0)
    return mix((knock, 1.0, 0.0), (chip, 0.7, 0.0))


def make_ricochet(rng, f_start, f_end, vibrato_hz):
    """The whine of a bullet leaving: a falling whistle with some air in it, after a stone tick."""
    n = int(0.45 * SR)
    whine = sweep(n, f_start, f_end, vibrato_hz=vibrato_hz, vibrato_depth=0.03)
    air = biquad(white(n, rng), "lp", 60, q=0.7)
    rough = normalise(air, 0.0)
    whine = decay([w * (0.8 + 0.5 * r) for w, r in zip(whine, rough)], 0.150, attack_s=0.004)
    hiss = normalise(decay(bandpass(white(n, rng), f_end, f_start), 0.080, attack_s=0.004), 0.0)
    tick = normalise(click(rng, 2500, 7000), 0.0)
    return mix((whine, 1.0, 0.004), (hiss, 0.22, 0.004), (tick, 0.7, 0.0))


def make_hit(rng, seconds):
    n = int(seconds * SR)
    thud = normalise(decay(biquad(white(n, rng), "lp", 600 * rng.uniform(0.85, 1.15)), 0.030), -3)
    body = decay(sine(n, 140 * rng.uniform(0.93, 1.07)), 0.050 * rng.uniform(0.9, 1.1))
    return mix((thud, 1.0, 0.0), (body, 0.9, 0.0))


def make_tap(rng, freq, seconds):
    n = int(seconds * SR)
    knock = decay(sine(n, freq), 0.012)
    tick = white(int(0.002 * SR), rng)
    return mix((knock, 1.0, 0.0), (tick, 0.35, 0.0))


def recipes():
    out = {}

    def variants(name, count, seed, make, seconds, peak_db):
        """name_1.wav ... name_<count>.wav, each from its own seed."""
        for k in range(1, count + 1):
            out[f"Sfx/{name}_{k}.wav"] = (make(random.Random(seed + k)), seconds, peak_db)

    variants("shot", 4, 1010, make_shot, 0.70, -1)
    variants("cylinder", 3, 1180, make_cylinder, 0.06, -6)
    variants("cock", 3, 1050, make_cock, 0.20, -6)
    variants("dry", 2, 1060, make_dry, 0.06, -9)
    variants("reload", 2, 1190, make_reload, 0.50, -6)
    variants("hit_wood", 3, 1200, make_hit_wood, 0.14, -3)
    variants("hit", 3, 1030, lambda rng: make_hit(rng, 0.14), 0.14, -3)

    def make_bull(rng):
        n = int(0.50 * SR)
        detune = rng.uniform(0.996, 1.004)
        bell = mix((decay(sine(n, 1318 * detune), 0.180, attack_s=0.001), 0.6, 0.0),
                   (decay(sine(n, 1976 * detune), rng.uniform(0.130, 0.180), attack_s=0.001), 0.4, 0.0))
        return mix((make_hit_wood(rng), 1.0, 0.0), (bell, 0.8, 0.0))

    variants("bull", 2, 1040, make_bull, 0.50, -3)

    # Start Hz, end Hz, vibrato Hz: one falls far, one is lower and slower, one stays high.
    ricochets = [(2400, 900, 14), (1900, 700, 11), (3000, 1500, 17)]
    for k, (f_start, f_end, vibrato) in enumerate(ricochets, start=1):
        out[f"Sfx/ricochet_{k}.wav"] = (
            make_ricochet(random.Random(1020 + k), f_start, f_end, vibrato), 0.45, -6)

    rng = random.Random(107)
    n = int(0.22 * SR)
    hurt = mix((decay(sine(n, 90), 0.080), 1.0, 0.0),
               (decay(biquad(white(n, rng), "lp", 300), 0.080), 0.8, 0.0))
    out["Sfx/hurt.wav"] = (hurt, 0.22, -3)

    out["Ui/ui_tap.wav"] = (make_tap(random.Random(108), 420, 0.05), 0.05, -12)

    rng = random.Random(109)
    n = int(0.30 * SR)
    jingle = []
    for k in range(5):
        freq = 3100 + (5400 - 3100) * k / 4
        onset = rng.uniform(0.0, 0.060)
        jingle.append((decay(sine(n - int(onset * SR), freq), 0.070, attack_s=0.001), 1.0 - 0.1 * k, onset))
    out["Ui/ui_confirm.wav"] = (mix(*jingle), 0.30, -9)

    out["Ui/ui_back.wav"] = (make_tap(random.Random(110), 300, 0.08), 0.08, -12)

    # Whoosh: noise through a state-variable band-pass whose centre sweeps 400 -> 1600 -> 600 Hz.
    rng = random.Random(111)
    n = int(0.40 * SR)
    low = band = 0.0
    whoosh = []
    for i in range(n):
        t = i / n
        fc = 400 + (1600 - 400) * (t / 0.5) if t < 0.5 else 1600 + (600 - 1600) * ((t - 0.5) / 0.5)
        f = 2 * math.sin(math.pi * fc / SR)
        high = rng.uniform(-1.0, 1.0) - low - 0.6 * band
        band += f * high
        low += f * band
        whoosh.append(band * math.sin(math.pi * t))
    out["Ui/ui_whoosh.wav"] = (whoosh, 0.40, -15)

    out["Ui/count_tick.wav"] = (decay(sine(int(0.10 * SR), 660), 0.030, attack_s=0.001), 0.10, -6)

    rng = random.Random(113)
    n = int(0.35 * SR)
    out["Ui/count_draw.wav"] = (
        mix((decay(sine(n, 990), 0.090, attack_s=0.001), 1.0, 0.0), (make_draw_clicks(rng), 0.8, 0.0)), 0.35, -3)

    E2, B2, D3, E3, GS3, B3, E4, E5, FS5 = 82.41, 123.47, 146.83, 164.81, 207.65, 246.94, 329.63, 659.26, 739.99

    rng = random.Random(114)
    wn = int(0.60 * SR)
    whistle = sweep(wn, E5, FS5, vibrato_hz=5.5, vibrato_depth=0.006, exponential=False)
    whistle = [v * math.sin(math.pi * i / wn) ** 0.7 for i, v in enumerate(whistle)]
    sting = mix((pluck(E2, 1.6, rng), 1.0, 0.0), (pluck(B2, 1.4, rng), 0.9, 0.180),
                (pluck(E3, 1.2, rng), 0.9, 0.360), (pluck(GS3, 0.95, rng), 0.8, 0.620),
                (pluck(B3, 0.95, rng), 0.8, 0.620), (whistle, 0.35, 0.900))
    out["Music/sting_launch.wav"] = (fit(sting, 1.60, fade_s=0.300), 1.60, -3)

    rng = random.Random(115)
    notes = [E3, GS3, B3, E4]
    res = mix(*[(pluck(f, 1.2 - 0.110 * i, rng), 0.9, 0.110 * i) for i, f in enumerate(notes)])
    out["Music/sting_results.wav"] = (fit(res, 1.20, fade_s=0.250), 1.20, -3)

    rng = random.Random(116)
    notes = [E3, D3, B2]
    down = mix(*[(pluck(f, 1.0 - 0.160 * i, rng), 0.9, 0.160 * i) for i, f in enumerate(notes)])
    out["Music/sting_down.wav"] = (fit(down, 1.00, fade_s=0.250), 1.00, -3)

    # Desert wind, 30 s seamless loop: 31 s generated, the last 1 s cross-faded into the first.
    rng = random.Random(117)
    total = 31 * SR
    src = pink(total, rng)
    wind = []
    y1 = y2 = 0.0
    for i in range(total):
        t = i / SR
        cutoff = 475 + 225 * math.sin(TAU * 0.07 * t)
        a = 1 - math.exp(-TAU * cutoff / SR)
        y1 += a * (src[i] - y1)
        y2 += a * (y1 - y2)
        wind.append(y2 * (0.65 + 0.35 * math.sin(TAU * 0.11 * t + 1.3)))
    wind = normalise(wind, 0.0)
    hn = int(0.5 * SR)
    cry = [v * math.sin(math.pi * i / hn) for i, v in enumerate(sweep(hn, 2600, 1900))]
    wind = mix((wind, 1.0, 0.0), (cry, db(-12), 7.0), (cry, db(-12), 21.5))
    loop = wind[:30 * SR]
    for i in range(SR):
        k = i / SR
        loop[i] = loop[i] * k + wind[30 * SR + i] * (1 - k)
    out["Ambience/desert_loop.wav"] = (loop, 30.0, -18)

    return out


def main():
    check = "--check" in sys.argv
    failures = 0
    for rel, (samples, seconds, peak_db) in recipes().items():
        if rel.startswith("Ambience/"):
            data = (samples + [0.0] * int(seconds * SR))[:int(round(seconds * SR))]  # a loop is not faded
        elif rel.startswith("Music/"):
            data = samples  # already fitted with a long fade
        else:
            data = fit(samples, seconds)
        data = normalise(data, peak_db)
        write(rel, data)
        if check:
            with wave.open(str(OUT / rel), "rb") as w:
                raw = w.readframes(w.getnframes())
                length = w.getnframes() / w.getframerate()
            peak = max(abs(v[0]) for v in struct.iter_unpack("<h", raw)) / 32767
            peak_meas = 20 * math.log10(peak)
            ok = abs(length - seconds) <= 0.010 and abs(peak_meas - peak_db) <= 0.5
            failures += 0 if ok else 1
            print(f"{'ok  ' if ok else 'FAIL'} {rel:28s} {length:6.3f} s  {peak_meas:6.2f} dBFS")
    if check and failures:
        sys.exit(f"{failures} file(s) outside the spec")


if __name__ == "__main__":
    main()
