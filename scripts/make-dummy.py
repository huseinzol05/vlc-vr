#!/usr/bin/env python3
"""Makes dummy VR videos: a labelled room that shows where you look.

  make-dummy.py [output folder]        needs ffmpeg, numpy and pillow

Opened in a plain player they look like two half spheres side by side.
"""
import os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from PIL import Image, ImageDraw, ImageFont

W, H = 4096, 2048          # the whole world, equirectangular
SECONDS, FPS = 20, 30


def font(size):
    for path in ("/System/Library/Fonts/Supplemental/Arial Bold.ttf",
                 "/System/Library/Fonts/Helvetica.ttc", "DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    return ImageFont.load_default()


def world():
    """Sky above, floor below, a line every 15 degrees and a label every 30."""
    pitch = np.linspace(90, -90, H)[:, None] * np.ones((1, W))
    yaw = np.linspace(-180, 180, W)[None, :] * np.ones((H, 1))
    sky = np.clip(pitch / 90, 0, 1)
    img = np.zeros((H, W, 3), np.float32)
    up = pitch >= 0
    img[up] = (np.stack([150 - 110 * sky, 190 - 100 * sky, 235 - 50 * sky], -1))[up]

    # A chequered floor, two metres below the eye: real perspective shows here
    with np.errstate(divide="ignore", invalid="ignore"):
        far = 2 / np.tan(np.radians(np.clip(-pitch, 0.01, 90)))
    x, z = far * np.sin(np.radians(yaw)), far * np.cos(np.radians(yaw))
    tile = ((np.floor(x) + np.floor(z)) % 2)[..., None]
    floor = tile * np.array([205, 190, 160]) + (1 - tile) * np.array([110, 90, 70])
    fog = np.clip(far / 25, 0, 1)[..., None]
    img[~up] = (floor * (1 - fog) + np.array([150, 160, 165]) * fog)[~up]

    im = Image.fromarray(img.clip(0, 255).astype(np.uint8))
    d = ImageDraw.Draw(im)
    px = W / 360
    for a in range(-180, 181, 15):
        d.line([((a + 180) * px, 0), ((a + 180) * px, H)], fill=(255, 255, 255), width=3)
    for a in range(-75, 76, 15):
        d.line([(0, (90 - a) * px), (W, (90 - a) * px)], fill=(255, 255, 255), width=7 if a == 0 else 3)

    small, big = font(44), font(120)
    for a in range(-150, 181, 30):
        for p in (-60, -30, 30, 60):
            side = "" if a == 0 else ("R" if a > 0 else "L") + str(abs(a)) + " "
            text = side + ("UP" if p > 0 else "DOWN") + str(abs(p))
            d.text(((a + 180) * px, (90 - p) * px), text, font=small, fill=(20, 20, 20),
                   anchor="mm", stroke_width=5, stroke_fill=(255, 255, 255))
    for a, text, colour in ((0, "FRONT", (200, 30, 30)), (-60, "LEFT", (20, 90, 200)),
                            (60, "RIGHT", (20, 140, 60)), (180, "BACK", (120, 30, 160)),
                            (-180, "BACK", (120, 30, 160))):
        d.text(((a + 180) * px, 90 * px), text, font=big, fill=colour, anchor="mm",
               stroke_width=10, stroke_fill=(255, 255, 255))
    return im


def run(*args):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *args], check=True)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "dummy"
    os.makedirs(out, exist_ok=True)
    still = os.path.join(out, "world.png")
    world().save(still)

    ball = os.path.join(out, "ball.png")
    im = Image.new("RGBA", (200, 200))
    ImageDraw.Draw(im).ellipse([5, 5, 195, 195], fill=(255, 140, 0, 255), outline=(60, 20, 0, 255), width=10)
    im.save(ball)

    # A fisheye lens leaves a round picture on black
    mask = os.path.join(out, "mask.png")
    im = Image.new("L", (1920, 1920), 255)
    ImageDraw.Draw(im).ellipse([0, 0, 1919, 1919], fill=0)
    black = Image.new("RGBA", im.size, (0, 0, 0, 255))
    black.putalpha(im)
    black.save(mask)

    # The ball swings from side to side, so that there is something to follow
    hold = f"loop=-1:1,setpts=N/{FPS}/TB"   # one picture, decoded once
    scene = (f"[0:v]{hold}[room];[1:v]{hold}[ball];[room][ball]overlay=x='W/2-w/2+W*0.18*sin(t*0.8)':y='H*0.36-h/2+H*0.05*sin(t*2.1)'"
             ",format=yuv420p")
    eye = "v360=e:{to}:h_fov=180:v_fov=180:w={w}:h={h}:yaw={yaw}"
    source = ["-framerate", str(FPS), "-i", still, "-framerate", str(FPS), "-i", ball,
              "-f", "lavfi", "-i", "sine=frequency=220:sample_rate=48000,volume=0.05",
              "-framerate", str(FPS), "-i", mask]
    encode = ["-map", "2:a", "-t", str(SECONDS), "-c:v", "hevc_videotoolbox", "-b:v", "25M",
              "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart"]

    def stereo(name, to):
        left = eye.format(to=to, w=1920, h=1920, yaw=0)
        right = eye.format(to=to, w=1920, h=1920, yaw=1)   # a little depth
        graph = f"{scene},split[a][b];[a]{left}[l];[b]{right}[r];[l][r]hstack"
        if to == "fisheye":
            graph += f"[lr];[3:v]{hold},split[m][n];[lr][m]overlay[lm];[lm][n]overlay=x=1920,format=yuv420p"
        run(*source, "-filter_complex", graph + "[v]",
            "-map", "[v]", *encode, os.path.join(out, name))

    def sphere():
        run(*source, "-filter_complex", f"{scene},scale=3840:1920[v]", "-map", "[v]", *encode,
            os.path.join(out, "dummy_360_mono.mp4"))

    with ThreadPoolExecutor() as pool:
        for job in [pool.submit(stereo, "dummy_180_sbs.mp4", "hequirect"),
                    pool.submit(stereo, "dummy_fisheye_180_sbs.mp4", "fisheye"),
                    pool.submit(sphere)]:
            job.result()
    # The same hemisphere without a hint in the name: press V for this one
    unnamed = os.path.join(out, "dummy_no_hint.mp4")
    if os.path.exists(unnamed):
        os.remove(unnamed)
    os.link(os.path.join(out, "dummy_180_sbs.mp4"), unnamed)
    os.remove(still)
    os.remove(ball)
    os.remove(mask)


if __name__ == "__main__":
    main()
