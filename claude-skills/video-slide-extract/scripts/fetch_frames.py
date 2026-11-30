#!/usr/bin/env python3
"""Sample one frame every N seconds from a talk video, for the video-slide-extract skill.

Usage:
  fetch_frames.py --video talk.mp4 --every 3 -o FRAMES_DIR
  fetch_frames.py --url-template 'https://host/.../vid_sec/{t}' --duration 2465 --every 3 -o FRAMES_DIR

--video reads a local file with ffmpeg. --url-template fetches one image per
timestamp from a frame service, replacing {t} with the second. Each frame is
saved as <second>.jpg (00042.jpg is 0:42), which group_slides.py relies on.
"""

import argparse
import concurrent.futures
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path


def from_video(video: Path, every: int, out: Path) -> None:
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(video), "-vf", f"fps=1/{every}", "-q:v", "2", f"{tmp}/%06d.jpg"],
            check=True,
        )
        for frame in sorted(Path(tmp).glob("*.jpg")):
            frame.rename(out / f"{(int(frame.stem) - 1) * every:05d}.jpg")


def from_url_template(template: str, duration: int, every: int, out: Path) -> list[int]:
    def fetch(t: int) -> int | None:
        for _ in range(4):
            try:
                with urllib.request.urlopen(template.format(t=t), timeout=30) as resp:
                    (out / f"{t:05d}.jpg").write_bytes(resp.read())
                return None
            except (urllib.error.URLError, TimeoutError):
                continue
        return t

    with concurrent.futures.ThreadPoolExecutor(12) as pool:
        return [t for t in pool.map(fetch, range(0, duration, every)) if t is not None]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--video", type=Path, help="local video file")
    source.add_argument("--url-template", help="frame URL with {t} for the second")
    parser.add_argument("--duration", type=int, help="video length in seconds (required with --url-template)")
    parser.add_argument("--every", type=int, default=3, help="seconds between frames (default 3)")
    parser.add_argument("-o", "--out", type=Path, required=True, help="directory for the frames")
    args = parser.parse_args()

    args.out.mkdir(parents=True, exist_ok=True)
    if args.video:
        from_video(args.video, args.every, args.out)
    else:
        if args.duration is None:
            parser.error("--duration is required with --url-template")
        failed = from_url_template(args.url_template, args.duration, args.every, args.out)
        if failed:
            print(f"failed timestamps: {failed}", file=sys.stderr)
    print(f"{len(list(args.out.glob('*.jpg')))} frames in {args.out}")


if __name__ == "__main__":
    main()
