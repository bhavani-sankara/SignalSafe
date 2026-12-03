"""Cut, zoom and encode one recorded help clip.
post.py <frames dir> <log.json> <out.mp4>"""
import json, subprocess, sys
import numpy as np
from PIL import Image
src, logf, out = sys.argv[1:4]
log = json.load(open(logf))
W, H = 780, 1600
OW, OH = 540, 1108
FPS = 25
start, end = log['start'], log['end']

def ease(x):
    x = min(max(x, 0.0), 1.0)
    return 4 * x ** 3 if x < .5 else 1 - (-2 * x + 2) ** 3 / 2

zs = log['zooms']
def state(t):
    cur = (zs[0]['s'], zs[0]['cx'], zs[0]['cy'])
    for z in zs[1:]:
        if t < z['t']:
            break
        k = ease((t - z['t']) / z['dur']) if z['dur'] else 1
        cur = tuple(a + (b - a) * k for a, b in zip(cur, (z['s'], z['cx'], z['cy'])))
    return cur

enc = subprocess.Popen(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{OW}x{OH}',
                        '-r', str(FPS), '-i', '-', '-c:v', 'libx264', '-preset', 'slow', '-crf', '27',
                        '-pix_fmt', 'yuv420p', '-profile:v', 'main', '-movflags', '+faststart', '-an', out],
                       stdin=subprocess.PIPE)
import bisect, os
ft = [f[0] for f in log['frames']]
fid = [f[1] for f in log['frames']]
n = 0
cache = {}
while True:
    t = start + n / FPS
    if t > end:
        break
    i = max(0, bisect.bisect_right(ft, t) - 1)
    if i not in cache:
        cache.clear()
        cache[i] = Image.open(os.path.join(src, f'{fid[i]:05d}.jpg')).convert('RGB')
    im = cache[i]
    if im.size != (W, H):
        im = im.resize((W, H), Image.LANCZOS)
    s, cx, cy = state(t)
    w, h = W / s, H / s
    x0 = min(max(cx - w / 2, 0), W - w); y0 = min(max(cy - h / 2, 0), H - h)
    out_im = im.resize((OW, OH), Image.LANCZOS, box=(x0, y0, x0 + w, y0 + h))
    enc.stdin.write(out_im.tobytes())
    n += 1
enc.stdin.close(); enc.wait()
print(out, n, 'frames')
