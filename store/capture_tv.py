#!/usr/bin/env python3
"""Ảnh chụp màn hình Android TV cho Google Play (1920x1080).
Android TV dùng đúng bố cục desktop (≥ 900 rộng, xem lib/services/tv.dart),
nên chụp app macOS ở cửa sổ 960x540 điểm (retina 2x → 1920x1080), bộ màu tối "Đỏ đô".
    ~/.venvs/cadquery/bin/python store/capture_tv.py
"""
import subprocess, sys, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "docs"))
import capture_screenshots as cs
from PIL import Image

TITLE = 32  # thanh tiêu đề macOS (điểm), cắt bỏ sau khi chụp
cs.SHOT_SIZE = f"960x{540 + TITLE}"
OUT = Path(__file__).resolve().parent / "assets/tv"
SHOTS = [
    # Không chụp trang chủ: nội dung đổi theo ngày (tưởng nhớ, bài hôm nay).
    ("02-song.png",   "/song/446",            {}, 7),
    ("03-player.png", "/song/446",            {"BCDCNT_OPEN_FULLPLAYER": "1"}, 9),
    ("04-artist.png", "/nghe-si/thanh-huyen", {}, 7),
    ("05-search.png", "/search?q=Tình ca",    {}, 7),
]

def set_theme(name):
    for k, t, v in (("flutter.app_theme_name", "-string", name),
                    ("flutter.app_theme_follow_system", "-bool", "false")):
        subprocess.run(["defaults", "write", cs.BUNDLE, k, t, v], capture_output=True)

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for name, route, env, settle in SHOTS:
        cs.kill_app(); set_theme("do")
        cs.launch(route, env); time.sleep(settle)
        wid = cs.window_id()
        if wid is None:
            print("!! no window", name); continue
        dest = OUT / name
        subprocess.run(["screencapture", "-x", "-o", f"-l{wid}", str(dest)])
        im = Image.open(dest).convert("RGB")
        im = im.crop((0, TITLE * 2, im.width, im.height))
        if im.size != (1920, 1080):
            im = im.resize((1920, 1080), Image.LANCZOS)
        print("✓", dest, im.size)
        im.save(dest)
    cs.kill_app()

if __name__ == "__main__":
    main()
