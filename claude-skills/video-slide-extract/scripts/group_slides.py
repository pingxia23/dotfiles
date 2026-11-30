#!/usr/bin/env python3
"""Group sampled video frames into slides, for the video-slide-extract skill.

Usage: group_slides.py FRAMES_DIR -o SLIDES_DIR [--mask X0,Y0,X1,Y1 ...] [--threshold 1.0]

Reads <second>.jpg frames from fetch_frames.py. A new slide starts when more
than --threshold percent of pixels change between neighbouring frames. Each
--mask is a box, in fractions of frame width and height, that is ignored when
comparing (for example a speaker webcam). The last frame of each group is kept,
so slides that build up step by step are captured complete.

Writes SLIDES_DIR/slide_NN_MMmSSs.jpg, contact_sheet_K.jpg files (36 slides
each) for visual review, and prints one line per slide. Slides built from a
single frame are marked "transition?": they are usually crossfades between
two slides.
"""

import argparse
import shutil
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

SMALL = (320, 180)
THUMB = (384, 216)
LABEL_HEIGHT = 28
COLUMNS = 6
SHEET_SIZE = 36


def load(path: Path, masks: list[tuple[float, float, float, float]]) -> np.ndarray:
    pixels = np.asarray(Image.open(path).convert("L").resize(SMALL), dtype=np.float32)
    w, h = SMALL
    for x0, y0, x1, y1 in masks:
        pixels[int(y0 * h) : int(y1 * h), int(x0 * w) : int(x1 * w)] = 0
    return pixels


def parse_mask(text: str) -> tuple[float, float, float, float]:
    x0, y0, x1, y1 = (float(v) for v in text.split(","))
    return x0, y0, x1, y1


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("frames", type=Path)
    parser.add_argument("-o", "--out", type=Path, required=True)
    parser.add_argument("--mask", type=parse_mask, action="append", default=[], help="X0,Y0,X1,Y1 in 0-1 fractions")
    parser.add_argument("--threshold", type=float, default=1.0, help="percent of changed pixels that starts a slide")
    args = parser.parse_args()

    frames = sorted(args.frames.glob("*.jpg"))
    groups, prev = [], None
    for frame in frames:
        pixels = load(frame, args.mask)
        if prev is None or (np.abs(pixels - prev) > 30).mean() * 100 > args.threshold:
            groups.append([])
        groups[-1].append(frame)
        prev = pixels

    args.out.mkdir(parents=True, exist_ok=True)
    font = ImageFont.load_default(size=22)
    thumbs = []
    for i, group in enumerate(groups, 1):
        start, end = int(group[0].stem), int(group[-1].stem)
        shutil.copy(group[-1], args.out / f"slide_{i:02d}_{end // 60:02d}m{end % 60:02d}s.jpg")
        flag = "  transition?" if len(group) == 1 else ""
        print(f"#{i:02d}  {start // 60:02d}:{start % 60:02d}-{end // 60:02d}:{end % 60:02d}  frames={len(group)}{flag}")

        thumb = Image.new("RGB", (THUMB[0], THUMB[1] + LABEL_HEIGHT), "black")
        thumb.paste(Image.open(group[-1]).convert("RGB").resize(THUMB), (0, LABEL_HEIGHT))
        label = f"#{i} {start}-{end}s n={len(group)}{flag}"
        ImageDraw.Draw(thumb).text((6, 2), label, fill="red" if flag else "white", font=font)
        thumbs.append(thumb)

    for k in range(0, len(thumbs), SHEET_SIZE):
        batch = thumbs[k : k + SHEET_SIZE]
        cell_w, cell_h = batch[0].size
        sheet = Image.new("RGB", (COLUMNS * cell_w, -(-len(batch) // COLUMNS) * cell_h), "white")
        for j, thumb in enumerate(batch):
            sheet.paste(thumb, ((j % COLUMNS) * cell_w, (j // COLUMNS) * cell_h))
        sheet.save(args.out / f"contact_sheet_{k // SHEET_SIZE + 1}.jpg", quality=80)
    print(f"{len(groups)} slides from {len(frames)} frames in {args.out}")


if __name__ == "__main__":
    main()
