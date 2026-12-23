# tones that tell the time: 400 Hz + 10 Hz every half second (+ noise so the size is like a real song)
import array, math, random, sys
def make(path, secs, seed):
    import wave
    r = random.Random(seed); noise = [r.gauss(0, 1) for _ in range(48000)]
    w = wave.open(path, "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
    ph = 0.0
    for s in range(secs):
        a = array.array("h"); 
        for i in range(48000):
            ph += 2 * math.pi * (400 + 10 * int(2 * (s + i / 48000))) / 48000
            v = 9000 * math.sin(ph); a.append(int(v + 900 * noise[i])); a.append(int(v + 900 * noise[(i * 7 + s) % 48000]))
        w.writeframes(a.tobytes())
make(sys.argv[1], int(sys.argv[2]), int(sys.argv[3]))
