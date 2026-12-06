"""A room photo behind the face: a view out of a panorama, out of focus.

The panorama (equirectangular, tone-mapped JPG) is the same room whose HDR
lights the head, so light and background agree. The view is a pinhole
camera looking at `--centre` (fraction of the panorama's width) on the
horizon, tall like a phone screen, blurred as a portrait lens would and a
little darker so the face stays in front.

Usage: build_room.py <panorama.jpg> <out.jpg> [--centre U] [--fov DEGREES]
"""
import argparse

import numpy as np
from PIL import Image, ImageEnhance, ImageFilter

parser = argparse.ArgumentParser()
parser.add_argument("panorama")
parser.add_argument("out")
parser.add_argument("--centre", type=float, default=0.27, help="where the view looks, 0…1 of the width")
parser.add_argument("--pitch", type=float, default=-4.0, help="degrees, negative looks down")
parser.add_argument("--fov", type=float, default=62.0, help="vertical field of view, degrees")
parser.add_argument("--size", type=int, nargs=2, default=(720, 1440), help="width height")
parser.add_argument("--blur", type=float, default=7.0, help="Gaussian radius in output pixels")
parser.add_argument("--brightness", type=float, default=0.78)
args = parser.parse_args()

Image.MAX_IMAGE_PIXELS = None
panorama = Image.open(args.panorama)
panorama.draft("RGB", (panorama.width // 2, panorama.height // 2))  # JPEG decodes at half size
source = np.asarray(panorama.convert("RGB"), dtype=np.float32)
height, width = source.shape[:2]

w, h = args.size
tan_v = np.tan(np.radians(args.fov) / 2)
tan_h = tan_v * w / h
x = ((np.arange(w) + 0.5) / w * 2 - 1) * tan_h
y = (1 - (np.arange(h) + 0.5) / h * 2) * tan_v
x, y = np.meshgrid(x, y)
z = np.ones_like(x)
# Pitch about the camera's x axis, then yaw to the centre.
p = np.radians(args.pitch)
y, z = y * np.cos(p) + z * np.sin(p), -y * np.sin(p) + z * np.cos(p)
longitude = np.arctan2(x, z) + (args.centre - 0.5) * 2 * np.pi
latitude = np.arctan2(y, np.hypot(x, z))
u = (longitude / (2 * np.pi) + 0.5) % 1 * width - 0.5
v = (0.5 - latitude / np.pi) * height - 0.5

# Bilinear sampling, wrapping around horizontally.
u0 = np.floor(u).astype(int)
v0 = np.clip(np.floor(v).astype(int), 0, height - 2)
fu, fv = (u - u0)[..., None], (v - v0)[..., None]
u1 = (u0 + 1) % width
u0 %= width
view = (source[v0, u0] * (1 - fu) * (1 - fv) + source[v0, u1] * fu * (1 - fv)
        + source[v0 + 1, u0] * (1 - fu) * fv + source[v0 + 1, u1] * fu * fv)

image = Image.fromarray(np.clip(view, 0, 255).astype(np.uint8))
image = image.filter(ImageFilter.GaussianBlur(args.blur))
image = ImageEnhance.Brightness(image).enhance(args.brightness)
image.save(args.out, quality=88, optimize=True)
print(f"{args.out}: {w}×{h}, centre {args.centre}, {args.fov}° high")
