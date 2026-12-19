"""Player-facing FrameCraft video (~41 s): prompt text typed, then the panel in game.
Reuses the helpers and footage of render.py. usage: render_players.py OUT.mp4 [--preview T1,...]"""
import os, subprocess, sys
from PIL import Image
import render as R
from render import W, H, FPS, ease, lerp, lerpbox, overlay, text_shadow, wrap, caption, tag, bg_art, paste_logo
from render import SERIF_B, SERIF, SANS, SANS_B, MONO, GOLD, WHITE, GRAY, NAVY

BEAT = 60 / 110
BAR = 4 * BEAT
MUSIC_START = 1.1615 + 16 * BAR   # the track's lift (bar 16)
def V(bars): return bars * BAR      # video time of a bar line (downbeats sit on whole bars)
END = V(19) + 0.2

PROMPT = {
    "mining": 'A compact "Mining night" panel with my gold, bag space, Mithril Ore progress and a checklist for tonight.',
    "seal": 'A small paladin panel called "Seal watch"\u2026 An Icon of my active seal\u2026 A Timer for my Judgement cooldown\u2026 green when ready and orange otherwise\u2026 The portrait of my target\u2026',
    "buffs": 'A paladin combat panel called "Buffs and cooldowns"\u2026 a Timer bar per known cooldown (green when ready, orange otherwise, with icon); then a gold heading "Buffs running out first"\u2026',
    "raid": 'A wide raid-night panel for my paladin called "Raid cockpit"\u2026 "Before the pull" with Repair, Blessings up, Righteous Fury on, Eat and drink; and "After a wipe" with Release and run, Rebuff, Check durability.',
}

def chip(img, s):
    def draw(d):
        f = MONO(30); w_ = f.getlength(s)
        d.rounded_rectangle((60, 50, 60 + w_ + 44, 104), 27, fill=(0, 0, 0, 185), outline=(255, 209, 0, 200), width=2)
        d.text((82, 77), s, font=f, fill=(255, 255, 255, 255), anchor="lm")
    return overlay(img, draw)

def title_bar(img, s):
    def draw(d):
        f = SERIF_B(60); w_ = f.getlength(s)
        d.rounded_rectangle((60, H - 170, 60 + w_ + 80, H - 60), 14, fill=NAVY + (220,), outline=(200, 160, 60, 180), width=2)
        d.rectangle((60, H - 154, 67, H - 76), fill=GOLD + (255,))
        d.text((100, H - 115), s, font=f, fill=GOLD + (255,), anchor="lm")
    return overlay(img, draw)

def typing_card(t, t0, t1, text, step_label):
    """Studio-style prompt box; text types in over the first 70% of the card."""
    img = bg_art().copy()
    x = (t - t0) / (t1 - t0)
    n = int(len(text) * min(1.0, x / 0.7))
    f = SANS(54); lines = wrap(text, f, 1440)
    def draw(d):
        text_shadow(d, (W / 2, 150), step_label, SERIF_B(64), GOLD, "mm")
        bx0, by0, bx1 = 200, 250, W - 200; by1 = by0 + 90 + len(lines) * 76
        d.rounded_rectangle((bx0 - 6, by0 - 6, bx1 + 6, by1 + 6), 18, outline=(200, 160, 60, 220), width=3)
        d.rounded_rectangle((bx0, by0, bx1, by1), 14, fill=(6, 10, 22, 235))
        d.text((bx0 + 40, by0 - 50), "Describe your panel", font=SANS(34), fill=GRAY + (255,))
        # draw typed text using the same wrap as the full text so lines don't jump
        y = by0 + 45; left = n; cur = None
        for ln in lines:
            seg = ln[:max(0, left)]; left -= len(ln) + 1
            d.text((bx0 + 50, y), seg, font=f, fill=WHITE + (255,))
            if cur is None and len(seg) < len(ln): cur = (bx0 + 50 + f.getlength(seg), y)
            y += 76
        if cur and int(t * 3) % 2 == 0:
            d.rectangle((cur[0] + 3, cur[1] + 6, cur[0] + 7, cur[1] + 62), fill=GOLD + (255,))
        d.text((bx1, by1 + 22), "Excerpt from the saved prompt", font=SANS(28), fill=GRAY + (200,), anchor="ra")
        if n >= len(text):
            gx = W / 2; gy = by1 + 120; a = ease((x - 0.72) / 0.1)
            d.rounded_rectangle((gx - 190, gy - 42, gx + 190, gy + 42), 8, fill=(170, 30, 20, int(255 * a)), outline=(255, 200, 90, int(255 * a)), width=3)
            d.text((gx, gy), "Generate", font=SERIF_B(44), fill=(255, 236, 190, int(255 * a)), anchor="mm")
    return overlay(img, draw)

def reload_flash(t, t0, t1):
    img = bg_art().copy()
    s = "/reload"; n = max(0, min(len(s), int((t - t0) / ((t1 - t0) * 0.6 / len(s))) + 1))
    def draw(d):
        d.rounded_rectangle((560, 470, 1360, 590), 10, fill=(0, 0, 0, 200), outline=(140, 140, 140, 220), width=2)
        d.text((600, 530), "Say: " + s[:n], font=SANS(60), fill=(255, 255, 255, 255), anchor="lm")
    return overlay(img, draw)

# ---- the Mining night opening, from the real Studio take ----
S = R.STUDIO
EV = R.EV
def studio_segment(t):
    v0, v1 = V(1.5), V(3)
    if t < v1:   # typing, sped up
        r = lerp(2.05, EV["type_end"] + 0.1, (t - v0) / (v1 - v0))
        img = R.crop_css(R.studio_at(r), R.CREATE)
        img = caption(img, "Describe the panel you want", step=1, pos="tl")
        return tag(img, f"{(EV['type_end'] + 0.1 - 2.05) / (v1 - v0):.1f}\u00d7 speed", bottom=True)
    vm, v2 = V(3.5), V(4.5)   # click Generate and wait (fast), then the panel builds (real time)
    r0, rm, r1 = EV["type_end"] + 0.1, EV["generate_click"] + 2.85, EV["generate_done"] + 0.6
    if t < vm:
        r = lerp(r0, rm, (t - v1) / (vm - v1)); sp = (rm - r0) / (vm - v1)
        bx = lerpbox(R.CREATE, R.STREAM, ease((t - v1 - 0.55) / 0.5))
    else:
        r = lerp(rm, r1, (t - vm) / (v2 - vm)); sp = (r1 - rm) / (v2 - vm)
        bx = lerpbox(R.STREAM, R.PANEL, ease((t - vm - 0.9) / 0.6))
    img = R.crop_css(R.studio_at(r), bx)
    img = caption(img, "Click Generate: the panel builds as the answer arrives", step=2, pos="tl")
    return tag(img, f"{sp:.1f}\u00d7 speed" if sp > 1.05 else "real time", bottom=True)

PAIRS = [  # (bar start, key, step label, in-game kind, args, title)
    (6.5, "seal", "Seal watch", "seal", 2.0, "Seal watch, in combat"),
    (10.0, "buffs", "Buffs and cooldowns", "fight", 3.4, "Buffs and cooldowns (right), in combat"),
    (13.5, "raid", "Raid cockpit", "still", "10-raid-cockpit.png", "Raid cockpit"),
]

def frame(t):
    if t < V(1.5):
        img = bg_art().copy()
        a0 = ease((t - 0.1) / 0.6); a1 = ease((t - 2 * BEAT) / 0.35); a2 = ease((t - 4 * BEAT) / 0.35)
        img = paste_logo(img, W / 2, 330, 860, a0)
        img = overlay(img, lambda d: (
            text_shadow(d, (W / 2, 640), "Custom addon panels from a sentence.", SERIF_B(70), GOLD, "mm", alpha=int(255 * a1)),
            text_shadow(d, (W / 2, 750), "Describe it. /reload. Play.", SANS(50), WHITE, "mm", alpha=int(255 * a2))))
        if t < 0.3: img = Image.blend(Image.new("RGB", (W, H)), img, ease(t / 0.3))
        return img
    if t < V(4.5): return studio_segment(t)
    if t < V(5): return reload_flash(t, V(4.5), V(5))
    if t < V(6.5):
        x = (t - V(5)) / (V(6.5) - V(5))
        img = R.still("12-mining-night.png", x)
        img = chip(img, "after /reload")
        return title_bar(img, "Mining night, in game")
    for b0, key, label, kind, arg, title in PAIRS:
        if V(b0) <= t < V(b0 + 3.5):
            if t < V(b0 + 2):
                return typing_card(t, V(b0), V(b0 + 2), PROMPT[key], label)
            tc = t - V(b0 + 2); x = tc / V(1.5)
            if kind == "seal": img = R.seal_clip(arg + tc, x)
            elif kind == "fight": img = R.fight_clip(arg + tc, x)
            else: img = R.still(arg, x)
            img = chip(img, "after /reload")
            return title_bar(img, title)
    # outro
    img = bg_art().copy()
    a = [ease((t - (V(17) + BEAT * i)) / 0.35) for i in range(3)]
    img = paste_logo(img, W / 2, 280, 760, a[0])
    def draw(d):
        text_shadow(d, (W / 2, 560), "Your UI, from a sentence.", SERIF_B(76), GOLD, "mm", alpha=int(255 * a[0]))
        text_shadow(d, (W / 2, 670), "Free and open source for World of Warcraft: Forever", SANS(44), WHITE, "mm", alpha=int(255 * a[1]))
        text_shadow(d, (W / 2, 770), "github.com/spenceclark/frame-craft", MONO(50), GOLD, "mm", alpha=int(255 * a[2]))
        d.text((W / 2, 990), "Music: \u201cMedieval: Exploration\u201d by RandomMind, CC0 (opengameart.org)", font=SANS(26), fill=GRAY + (int(220 * a[2]),), anchor="mm")
        d.text((W / 2, 1030), "World of Warcraft is a trademark of Blizzard Entertainment. FrameCraft is not affiliated with Blizzard.", font=SANS(24), fill=GRAY + (int(200 * a[2]),), anchor="mm")
    img = overlay(img, draw)
    fade = ease((t - (END - 0.8)) / 0.8)
    return Image.blend(img, Image.new("RGB", (W, H)), fade) if fade > 0 else img

if __name__ == "__main__":
    out = sys.argv[1]
    if "--preview" in sys.argv:
        ts = [float(v) for v in sys.argv[sys.argv.index("--preview") + 1].split(",")]
        os.makedirs(out, exist_ok=True)
        for t in ts: frame(t).save(f"{out}/t{t:06.2f}.jpg", quality=88)
        sys.exit(0)
    n = int(END * FPS); silent = out + ".video.mp4"
    p = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
                          "-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p", silent], stdin=subprocess.PIPE)
    for i in range(n):
        p.stdin.write(frame(i / FPS).tobytes())
        if i % 150 == 0: print(f"{i}/{n}", flush=True)
    p.stdin.close(); p.wait()
    fs = END - 1.6
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", silent, "-i", f"{R.HERE}/music/Exploration_0.mp3",
                    "-filter_complex", f"[1:a]atrim={MUSIC_START:.4f}:{MUSIC_START + END:.4f},asetpts=PTS-STARTPTS,loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000,afade=t=in:st=0:d=0.15,afade=t=out:st={fs:.3f}:d=1.6[a]",
                    "-map", "0:v", "-map", "[a]", "-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-shortest", out], check=True)
    os.remove(silent); print("done", out)
