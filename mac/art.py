"""Paints the sky: paper cranes, and people with papers to read.

The pictures are made by Z-Image-Turbo (Apache 2.0), an open model that runs on the Mac itself, from nothing but these words.
What follows is done by hand: more sky for wide windows, and the icon's shape. The first time it downloads about 11 GB.
Run with: uv run --python 3.13 --with mflux,scipy art.py Resources [folder to keep the raw pictures in]"""
import sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy.ndimage import binary_dilation, distance_transform_edt, gaussian_filter

STYLE = " Key visual from a high-end contemporary anime film, painted: confident thin ink contour lines, sharp graphic cel shadows with warm orange edges where light meets shade, loose dry brush strokes, torn wispy clouds painted in a few bold strokes, intense cobalt to ultramarine sky, hard sunlight, off-white and navy clothing with realistic folds, one small accent of vivid orange, slight film grain, extreme low camera angle, dynamic wind, vast empty sky, elegant editorial composition. No text, no letters, no logos, no signature."
CALM = " The whole left half of the picture is smooth, plain, cloudless ultramarine sky; clouds only at the bottom right."

# Name: width, height, seed, words, and how much of the right side goes so that the words in the app have room.
PICTURES = {
    "welcome": (1536, 960, 6, "Wide view with an immense empty sky. In the right third of the picture a large elegant paper crane folded from white printed pages soars to the upper right, a few loose pages trailing it, and far below it at the bottom right a tiny adult researcher with a backpack and a long orange scarf stands on a dark grassy ridge, looking up. The left two thirds are plain deep blue sky, with torn white clouds only along the bottom." + STYLE, 0),
    "reading": (2048, 592, 83, "On the far right, seen from below, an adult woman researcher with short dark windblown hair, a loose off-white jacket and wide navy trousers sits on the edge of a high rock with one knee up, absorbed in reading a stack of printed pages, while small white paper cranes and loose pages whirl around her in the wind. The left half is only deep blue sky." + STYLE + CALM, 160),
    "waiting": (2048, 592, 32, "Panorama with an immense empty sky. In the right third of the picture several large elegant paper cranes folded from white printed pages glide in formation towards the left, one big in front and three smaller behind it, and at the bottom right an adult woman researcher with short dark windblown hair, a loose off-white jacket and a small orange bag stands on a dark grassy ridge, seen from behind, waving at them. The left half is smooth, plain, cloudless ultramarine sky; torn white clouds only at the bottom right." + STYLE, 240),
    "done": (2048, 592, 12, "Right of the centre, seen from far below and from behind, an adult researcher in a loose off-white shirt and wide navy trousers stands on the crest of a dark rock small in the picture with plenty of sky above, the right arm stretched out to the right at shoulder height, and a loose flock of small white paper cranes flies away from the open hand to the right across the middle of the sky, well below the top edge." + STYLE + CALM, 0),
    "icon": (1024, 1024, 6, "A single white origami paper crane in flight seen from below, large and centred, filling most of the picture, clean sharp folds with blue-grey shadow planes and one wing tip in vivid orange, against a deep ultramarine blue sky with one small torn white brush-stroke cloud at the bottom. Contemporary anime key visual style, painted with bold dry brush strokes, sharp graphic cel shadows, thin ink lines, hard sunlight. Very simple, one large centred subject, readable at small size. No text, no letters, no logo, no border, no frame.", 0),
}

def paint(folder):
    missing = [name for name in PICTURES if not (folder / f"{name}.png").exists()]
    if not missing: return
    from mflux.models.common.config import ModelConfig
    from mflux.models.z_image import ZImage
    model = ZImage(model_config=ModelConfig.z_image_turbo(), model_path="mflux-community/z-image-turbo-mflux-q8")
    for name in missing:
        width, height, seed, words, _ = PICTURES[name]
        model.generate_image(seed=seed, prompt=words, num_inference_steps=9, width=width, height=height).save(path=str(folder / f"{name}.png"))

def untie(image, box=(1575, 524, 1785, 592)):
    """Takes away the orange rope that was painted over the rock beside the reader, and lets the rock go on underneath."""
    left, top, right, bottom = box
    out = np.asarray(image, float).copy()
    part = out[top:bottom, left:right]
    red, green, blue = part[..., 0], part[..., 1], part[..., 2]
    rope = binary_dilation((red - blue > 16) & (red > green * 1.12), iterations=4)
    nearest = distance_transform_edt(rope, return_distances=False, return_indices=True)
    filled = part[tuple(nearest)]
    soft = gaussian_filter(filled, (1.6, 1.6, 0))
    part[rope] = soft[rope]
    return Image.fromarray(out.astype("uint8"))

def widen(image, crop, width=4096):
    """Goes on with the sky to the left, with the same grain, so a wide window doesn't cut off heads to fill itself."""
    core = np.asarray(image, float)[:, :image.width - crop]
    height, extra, seam = core.shape[0], width - core.shape[1], 220
    # Only from above to below does the sky change. Wisps of cloud at the edge fade out.
    fade = gaussian_filter(np.median(core[:, :60], axis=1), (24, 0), mode="nearest")
    calm = core[:, :300]
    grain = calm - gaussian_filter(calm, (6, 6, 0), mode="nearest")
    # The lower part may have clouds in it.
    grain = np.concatenate([grain[:height // 2], grain[:height - height // 2][::-1]])
    tiles = [grain[:, ::-1] if i % 2 else grain for i in range((extra + seam) // 300 + 1)]
    sky = fade[:, None] + np.concatenate(tiles, axis=1)[:, :extra + seam]
    out = np.concatenate([sky[:, :extra], core], axis=1)
    mix = np.linspace(0, 1, seam)[None, :, None]
    mix = mix * mix * (3 - 2 * mix)
    out[:, extra:extra + seam] = sky[:, extra:] * (1 - mix) + core[:, :seam] * mix
    return Image.fromarray(np.clip(out, 0, 255).astype("uint8"))

def icon(image):
    """The rounded tile and soft shadow of other Mac apps."""
    size, inset, radius = 2048, 200, 372
    face = image.resize((size - 2 * inset,) * 2, Image.LANCZOS)
    mask = Image.new("L", (size * 2,) * 2)
    ImageDraw.Draw(mask).rounded_rectangle([inset * 2] * 2 + [(size - inset) * 2] * 2, radius * 2, fill=255)
    mask = mask.resize((size,) * 2, Image.LANCZOS)
    shadow = Image.new("RGBA", (size,) * 2)
    shadow.putalpha(mask.filter(ImageFilter.GaussianBlur(26)).point(lambda v: int(v * .3)))
    tile, front = Image.new("RGBA", (size,) * 2), Image.new("RGBA", (size,) * 2)
    tile.paste(shadow, (0, 22), shadow)
    front.paste(face, (inset, inset))
    tile.paste(front, (0, 0), mask)
    return tile.resize((1024, 1024), Image.LANCZOS)

if __name__ == "__main__":
    out = Path(sys.argv[1])
    raw = Path(sys.argv[2] if len(sys.argv) > 2 else "build/art")
    raw.mkdir(parents=True, exist_ok=True)
    paint(raw)
    for name, (_, _, _, _, crop) in PICTURES.items():
        image = Image.open(raw / f"{name}.png").convert("RGB")
        if name == "icon": icon(image).save(out / "icon.png")
        elif name == "welcome": image.resize((2560, 1600), Image.LANCZOS).filter(ImageFilter.UnsharpMask(1.6, 60, 2)).save(out / "welcome.jpg", quality=90)
        else: widen(untie(image) if name == "reading" else image, crop).save(out / f"{name}.jpg", quality=90)
