import sys, math, random, struct, wave
sr = 44100; N = sr * 60; x = [random.gauss(0, .001) for _ in range(N)]
b = 0
while True:
    p = int((.3 + b * 60 / 128) * sr)
    if p + 6000 > N: break
    # a break without kicks before the drop at beat 64
    for i in range(6000):
        t = i / sr
        if b % 2 == 0:
            if not 56 <= b < 64: x[p + i] += .7 * math.sin(2 * math.pi * (55 * t + 4 * (1 - math.exp(-t * 30)))) * math.exp(-t * 18)
        else: x[p + i] += random.gauss(0, .2) * math.exp(-t * 25)
    b += 1
w = wave.open(sys.argv[1], 'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
w.writeframes(b''.join(struct.pack('<h', int(max(-1, min(1, v)) * 32000)) for v in x)); w.close()
print('drop at', .3 + 64 * 60 / 128)
