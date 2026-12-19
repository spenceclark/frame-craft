"""Render the FrameCraft demo video: frames piped to ffmpeg, music muxed after.
usage: render.py OUT.mp4 [--preview T1,T2,...]  (preview writes stills at those times instead)"""
import json, math, os, subprocess, sys
from functools import lru_cache
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = "E:/Code/FrameCraft"
SHOTS = f"{REPO}/docs/screenshots/in-game-2026-12-19"
W, H, FPS = 1920, 1080, 30
F = "C:/Windows/Fonts/"
def font(name, size): return ImageFont.truetype(F + name, size)
SERIF_B = lambda s: font("palab.ttf", s)
SERIF = lambda s: font("pala.ttf", s)
SERIF_I = lambda s: font("palai.ttf", s)
SANS = lambda s: font("trebuc.ttf", s)
SANS_B = lambda s: font("trebucbd.ttf", s)
MONO = lambda s: font("consola.ttf", s)
GOLD = (255, 209, 0)
GOLD_SOFT = (232, 196, 110)
WHITE = (240, 240, 236)
GRAY = (170, 176, 190)
NAVY = (8, 12, 26)

# ---- music grid: Medieval: Exploration, 110 BPM, first downbeat 1.1615 s ----
BEAT = 60 / 110
def B(k): return 1.1615 + 4 * BEAT * k
END = B(31) + 0.25  # ~69.1 s

def ease(x): x = min(max(x, 0.0), 1.0); return x * x * (3 - 2 * x)
def lerp(a, b, x): return a + (b - a) * x
def lerpbox(a, b, x): return tuple(lerp(p, q, x) for p, q in zip(a, b))

# ---- Studio take ----
TAKE = f"{HERE}/cap/take2"
meta = json.load(open(f"{TAKE}/frames.json"))
W0 = meta["log"][0]["wall"]
FR = [(x["ts"] - W0, x["file"]) for x in meta["frames"]]
EV = {e["event"].split(":")[0]: e["wall"] - W0 for e in meta["log"]}

SUPP = f"{HERE}/cap/deploy2"
smeta = json.load(open(f"{SUPP}/frames.json"))
SW0 = smeta["log"][0]["wall"]
SFR = [(x["ts"] - SW0, x["file"]) for x in smeta["frames"]]
SEV = {e["event"]: e["wall"] - SW0 for e in smeta["log"]}

@lru_cache(maxsize=6)
def studio_frame(path): return Image.open(path).convert("RGB")

def studio_at(r, src="take"):
    frs, d = (FR, TAKE) if src == "take" else (SFR, SUPP)
    best = frs[0][1]
    for ts, fn in frs:
        if ts <= r: best = fn
        else: break
    return studio_frame(f"{d}/{best}")

def crop_css(img, box):
    x0, y0, x1, y1 = (v * 2 for v in box)  # take is 2x device pixels
    return img.resize((W, H), Image.LANCZOS, box=(x0, y0, x1, y1))

def box169(cx, cy, w):
    h = w * 9 / 16; return (cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2)

FULL = (0, 0, 1920, 1080)
CREATE = (40, 100, 900, 100 + 860 * 9 / 16)
STREAM = (520, 90, 1860, 90 + 1340 * 9 / 16)
PANEL = (500, 200, 1180, 200 + 680 * 9 / 16)
DEPLOY = (1000, 574, 1900, 1080)
RESULT = (60, 596, 920, 1080)

# ---- drawing helpers ----
def overlay(img, fn):
    o = Image.new("RGBA", img.size, (0, 0, 0, 0)); d = ImageDraw.Draw(o); fn(d)
    return Image.alpha_composite(img.convert("RGBA"), o).convert("RGB")

def text_shadow(d, xy, s, f, fill, anchor="la", sh=3, alpha=255):
    x, y = xy
    d.text((x + sh, y + sh), s, font=f, fill=(0, 0, 0, int(200 * alpha / 255)), anchor=anchor)
    d.text((x, y), s, font=f, fill=fill + (alpha,), anchor=anchor)

def wrap(s, f, width):
    words, lines, cur = s.split(), [], ""
    for w_ in words:
        t = (cur + " " + w_).strip()
        if f.getlength(t) <= width: cur = t
        else: lines.append(cur); cur = w_
    if cur: lines.append(cur)
    return lines

def caption(img, title, body=None, step=None, alpha=1.0, kind="Prompt", pos="bl"):
    """Lower-left card. body is shown as a quoted prompt excerpt when kind is set."""
    a = int(255 * alpha)
    tf, bf = SERIF_B(46), SANS(30)
    maxw = 1180
    lines = wrap(body, bf, maxw) if body else []
    lab = SANS_B(22)
    h = 40 + 52 + (14 + 30 if body and kind else 0) + len(lines) * 40 + 24
    if not body: h = 100
    tw = max([tf.getlength(title) + (70 if step else 0)] + [bf.getlength(l) for l in lines] + [300])
    wbox = 48 + tw + 40
    if pos == "tl": x0, y0 = 60, 24; y1 = y0 + h
    elif pos == "br": x0 = W - 70 - wbox; y1 = H - 70; y0 = y1 - h
    else: x0, y1 = 70, H - 70; y0 = y1 - h
    x1 = x0 + wbox
    def draw(d):
        d.rounded_rectangle((x0, y0, x1, y1), 14, fill=NAVY + (int(215 * alpha),), outline=(200, 160, 60, int(170 * alpha)), width=2)
        d.rectangle((x0, y0 + 14, x0 + 6, y1 - 14), fill=GOLD + (a,))
        tx, ty = x0 + 34, y0 + (22 if not body else 30)
        if step:
            d.ellipse((tx, ty + 4, tx + 48, ty + 52), fill=GOLD + (a,))
            d.text((tx + 24, ty + 29), str(step), font=SERIF_B(34), fill=NAVY + (a,), anchor="mm")
            tx += 66
        d.text((tx, ty), title, font=tf, fill=GOLD + (a,))
        y = ty + 62
        if body and kind:
            d.text((x0 + 34, y), kind.upper(), font=lab, fill=GRAY + (a,)); y += 34
        for l in lines:
            d.text((x0 + 34, y), l, font=bf, fill=WHITE + (a,)); y += 40
    return overlay(img, draw)

def tag(img, s, alpha=1.0, bottom=False, left=False):
    f = MONO(26); w_ = f.getlength(s)
    def draw(d):
        x1, y0 = (60 + w_ + 36 if left else W - 60), (H - 56 - 46 if bottom else 56)
        d.rounded_rectangle((x1 - w_ - 36, y0, x1, y0 + 46), 23, fill=(0, 0, 0, int(170 * alpha)), outline=(255, 255, 255, int(90 * alpha)), width=2)
        d.text((x1 - 18, y0 + 23), s, font=f, fill=(255, 255, 255, int(235 * alpha)), anchor="rm")
    return overlay(img, draw)

@lru_cache(maxsize=None)
def bg_art():
    im = Image.open(f"{REPO}/studio/assets/stormwind.webp").convert("RGB")
    im = im.resize((W, int(im.height * W / im.width)), Image.LANCZOS).crop((0, 0, W, H)) if im.width / im.height < W / H else im.resize((int(im.width * H / im.height), H), Image.LANCZOS)
    im = im.crop(((im.width - W) // 2, (im.height - H) // 2, (im.width - W) // 2 + W, (im.height - H) // 2 + H))
    im = im.filter(ImageFilter.GaussianBlur(6))
    return Image.blend(im, Image.new("RGB", (W, H), NAVY), 0.62)

@lru_cache(maxsize=None)
def logo():
    return Image.open(f"{REPO}/studio/assets/framecraft.webp").convert("RGBA")

def paste_logo(img, cx, cy, width, alpha=1.0):
    lg = logo(); lg = lg.resize((int(width), int(lg.height * width / lg.width)), Image.LANCZOS)
    if alpha < 1: lg.putalpha(lg.getchannel("A").point(lambda v: int(v * alpha)))
    out = img.convert("RGBA"); out.alpha_composite(lg, (int(cx - lg.width / 2), int(cy - lg.height / 2))); return out.convert("RGB")

# ---- stills ----
CROPS = json.load(open(f"{HERE}/crops.json"))
@lru_cache(maxsize=None)
def shot(name, crop=None):
    im = Image.open(f"{SHOTS}/{name}").convert("RGB")
    crop = crop or (tuple(CROPS[name]) if CROPS.get(name) else None)
    return im.crop(crop) if crop else im

@lru_cache(maxsize=None)
def backdrop(name, crop=None):
    im = shot(name, crop)
    s = max(W / im.width, H / im.height) * 1.15
    b = im.resize((int(im.width * s), int(im.height * s)), Image.BILINEAR)
    b = b.crop(((b.width - W) // 2, (b.height - H) // 2, (b.width - W) // 2 + W, (b.height - H) // 2 + H))
    b = b.filter(ImageFilter.GaussianBlur(28))
    return Image.blend(b, Image.new("RGB", (W, H), NAVY), 0.55)

def still(name, x, crop=None, scale=None, scroll=False, top_pad=40, bottom_pad=40, cx=None, cy=None):
    """x: 0..1 progress through the shot. Gentle push-in; tall shots scroll.
    Wide shots sit top-centre above the caption; narrow ones sit to the right of it."""
    im = shot(name, crop); base = bg_art().copy()
    avail_h = H - top_pad - bottom_pad
    if scale is None:
        wide = im.width / im.height > 1.0
        if wide:
            scale = min(740 / im.height, 1500 / im.width, 2.0); cy = cy or 40 + im.height * scale / 2
        else:
            scale = min(1000 / im.height, 1100 / im.width, 2.0); cx = cx or 1240; cy = cy or H / 2
    z = scale * (1.0 + 0.035 * ease(x))
    sw, sh = int(im.width * z), int(im.height * z)
    pic = im.resize((sw, sh), Image.LANCZOS)
    px = int((cx if cx is not None else W / 2) - sw / 2)
    if scroll and sh > avail_h:
        py = int(top_pad - (sh - avail_h) * ease(x))
    else:
        py = int((cy if cy is not None else H / 2) - sh / 2)
    shadow = Image.new("RGBA", (sw + 60, sh + 60), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((30, 30, sw + 30, sh + 30), 12, fill=(0, 0, 0, 150))
    shadow = shadow.filter(ImageFilter.GaussianBlur(14))
    out = base.convert("RGBA"); out.alpha_composite(shadow, (px - 30 + 8, py - 30 + 12)); out = out.convert("RGB")
    out.paste(pic, (px, py)); return out

SEAL = f"{HERE}/clips/seal"
SEAL_N = len(os.listdir(SEAL))
@lru_cache(maxsize=4)
def seal_frame(i): return Image.open(f"{SEAL}/{i:04d}.png").convert("RGB")
@lru_cache(maxsize=None)
def seal_bg():
    b = seal_frame(140).resize((W, int(W * 392 / 632)), Image.BILINEAR).crop((0, 0, W, H)).filter(ImageFilter.GaussianBlur(26))
    return Image.blend(b, Image.new("RGB", (W, H), NAVY), 0.5)

FIGHT = f"{HERE}/clips/fight"
FIGHT_N = len(os.listdir(FIGHT))
@lru_cache(maxsize=4)
def fight_frame(i): return Image.open(f"{FIGHT}/{i:04d}.png").convert("RGB")
@lru_cache(maxsize=None)
def fight_bg():
    b = fight_frame(100).resize((W, int(W * 836 / 1342)), Image.BILINEAR)
    b = b.crop((0, (b.height - H) // 2, W, (b.height - H) // 2 + H)).filter(ImageFilter.GaussianBlur(26))
    return Image.blend(b, Image.new("RGB", (W, H), NAVY), 0.5)

def fight_clip(tc, x):
    i = min(FIGHT_N, max(1, int(tc * 30) + 1))
    fr = fight_frame(i); z = 1.22 * (1 + 0.025 * ease(x))
    sw, sh = int(1342 * z), int(836 * z)
    pic = fr.resize((sw, sh), Image.LANCZOS)
    out = fight_bg().copy(); out.paste(pic, ((W - sw) // 2, (H - sh) // 2)); return out

def seal_clip(tc, x):
    i = min(SEAL_N, max(1, int(tc * 30) + 1))
    fr = seal_frame(i); z = 2.45 * (1 + 0.03 * ease(x))
    sw, sh = int(632 * z), int(392 * z)
    pic = fr.resize((sw, sh), Image.LANCZOS)
    out = seal_bg().copy(); out.paste(pic, ((W - sw) // 2, (H - sh) // 2 - 20)); return out

# ---- prompt excerpts (verbatim openings of the saved prompts) ----
P = {}
_lib = json.load(open(f"{REPO}/.framecraft/panels.json", encoding="utf-8"))
for p in (_lib["panels"] if isinstance(_lib, dict) else _lib): P[p["title"]] = p.get("prompt", "")
def opening(title, n_chars=None):
    s = P[title].split("\n")[0]
    first = s.split(". ")[0].rstrip(".")
    return f"\u201c{first}\u2026\u201d"

# ---- segments ----
def seg_title(t):
    img = bg_art().copy()
    a = ease((t - 0.25) / 0.9)
    img = paste_logo(img, W / 2, 430 - 12 * a, 1000, a)
    sub_a = ease((t - B(1) + 0.15) / 0.5)
    if sub_a > 0:
        img = overlay(img, lambda d: (
            text_shadow(d, (W / 2, 690), "An OpenUI Lang renderer, written in Lua,", SERIF(50), WHITE, "mm", alpha=int(255 * sub_a)),
            text_shadow(d, (W / 2, 756), "running natively in World of Warcraft: Forever", SERIF(50), WHITE, "mm", alpha=int(255 * sub_a))))
    return img

def seg_tagline(t):
    img = bg_art().copy()
    img = paste_logo(img, W / 2, 180, 520, 1.0)
    a1 = ease((t - B(2)) / 0.35); a2 = ease((t - B(3)) / 0.35)
    def draw(d):
        text_shadow(d, (W / 2, 470), "Describe the UI you want,", SERIF_B(84), GOLD, "mm", alpha=int(255 * a1))
        text_shadow(d, (W / 2, 580), "not the Lua you need.", SERIF_B(84), GOLD, "mm", alpha=int(255 * a2))
        text_shadow(d, (W / 2, 730), "A model writes OpenUI Lang. FrameCraft\u2019s Lua runtime renders it as it streams.", SANS(36), WHITE, "mm", alpha=int(255 * a2))
    return overlay(img, draw)

# Studio mapping rows: (v0, v1, r0, r1, box0, box1, box_ease_seconds)
STUDIO = [
    (B(4), 14.80, 2.05, EV["type_end"] + 0.1, CREATE, CREATE, 0),
    (14.80, B(7), EV["type_end"] + 0.1, EV["generate_click"] + 0.2, CREATE, CREATE, 0),
    (B(7), B(8), EV["generate_click"] + 0.2, EV["generate_click"] + 2.96, CREATE, STREAM, 1.0),
    (B(8), B(10), EV["generate_click"] + 2.96, EV["generate_done"] + 0.03, STREAM, STREAM, 0),
    (B(10), B(11), EV["generate_done"] + 0.03, EV["generate_done"] + 1.35, STREAM, PANEL, 0.9),
    (B(11), B(12), EV["generate_done"] + 1.35, EV["deploy_click"] + 0.3, DEPLOY, DEPLOY, 0),
    (B(12), B(13), SEV["deploy_done"] - 0.25, SEV["deploy_done"] + 1.9, RESULT, RESULT, 0, "supp"),
]

def seg_studio(t):
    for i, row in enumerate(STUDIO):
        v0, v1, r0, r1, b0, b1, be = row[:7]; src = row[7] if len(row) > 7 else "take"
        if v0 <= t < v1 or i == len(STUDIO) - 1:
            x = (t - v0) / (v1 - v0); r = lerp(r0, r1, x)
            bx = lerpbox(b0, b1, ease((t - v0) / be)) if be else b0
            img = crop_css(studio_at(r, src), bx)
            speed = (r1 - r0) / (v1 - v0)
            break
    if t < B(7):
        img = caption(img, "Describe the panel in plain words", step=1, pos="tl")
    elif t < B(8):
        img = caption(img, "A real model call: DeepSeek through LangChain", step=2, pos="tl")
    elif t < B(10):
        img = caption(img, "OpenUI Lang streams in; the Lua runtime draws each statement as it lands", step=3, pos="tl")
    elif t < B(11):
        img = caption(img, "First component drawn 0.09 s after the first token", step=3, pos="tl")
    else:
        img = caption(img, "Save and deploy: Studio writes the addon\u2019s data file", step=4, pos="tl")
    if speed > 1.15: img = tag(img, f"{speed:.1f}\u00d7 speed", bottom=True)
    elif speed < 0.5: img = tag(img, f"slow motion, 1/{round(1 / speed)} speed", bottom=True)
    return img

def box(d, xy, label, sub, a, hi=False):
    x0, y0, x1, y1 = xy
    d.rounded_rectangle(xy, 16, fill=(16, 24, 48, int(230 * a)), outline=(GOLD if hi else (200, 160, 60)) + (int(255 * a),), width=3 if hi else 2)
    d.text(((x0 + x1) / 2, y0 + 48), label, font=SERIF_B(38), fill=(GOLD if hi else WHITE) + (int(255 * a),), anchor="mm")
    for i, s in enumerate(sub):
        d.text(((x0 + x1) / 2, y0 + 98 + i * 36), s, font=SANS(27), fill=GRAY + (int(255 * a),), anchor="mm")

def arrow(d, p0, p1, a):
    d.line((p0, p1), fill=GOLD_SOFT + (int(255 * a),), width=5)
    ang = math.atan2(p1[1] - p0[1], p1[0] - p0[0]); L = 20
    pts = [p1, (p1[0] - L * math.cos(ang - 0.45), p1[1] - L * math.sin(ang - 0.45)), (p1[0] - L * math.cos(ang + 0.45), p1[1] - L * math.sin(ang + 0.45))]
    d.polygon(pts, fill=GOLD_SOFT + (int(255 * a),))

def seg_diagram(t):
    img = bg_art().copy()
    k = [ease((t - (B(13) + BEAT * i)) / 0.3) for i in range(5)]
    def draw(d):
        text_shadow(d, (W / 2, 120), "One Lua renderer, two hosts", SERIF_B(64), GOLD, "mm")
        box(d, (90, 330, 540, 530), "Model", ["DeepSeek via LangChain", "writes OpenUI Lang"], k[0])
        if k[1] > 0: arrow(d, (550, 430), (700, 430), k[1])
        box(d, (710, 300, 1210, 560), "FrameCraft runtime", ["Lua parser, validation", "and layout, streaming", "statement by statement"], k[1], hi=True)
        if k[2] > 0:
            arrow(d, (1220, 380), (1380, 300), k[2])
            box(d, (1390, 190, 1840, 390), "Studio preview", ["Lua 5.4 in the browser", "(wasmoon)"], k[2])
        if k[3] > 0:
            arrow(d, (1220, 480), (1380, 560), k[3])
            box(d, (1390, 470, 1840, 670), "WoW: Forever", ["the same Lua in an addon", "native WoW frames"], k[3])
        if k[4] > 0:
            text_shadow(d, (W / 2, 830), "Deploy writes the finished definition into the addon.", SANS(38), WHITE, "mm", alpha=int(255 * k[4]))
            text_shadow(d, (W / 2, 885), "The game picks it up on the player\u2019s next /reload.", SANS(38), WHITE, "mm", alpha=int(255 * k[4]))
    return overlay(img, draw)

def seg_reload(t):
    img = bg_art().copy()
    s = "/reload"; n = max(0, min(len(s), int((t - B(15) - 0.1) / (BEAT / 2)) + 1))
    cur = "_" if int(t * 3) % 2 == 0 else " "
    def draw(d):
        text_shadow(d, (W / 2, 330), "Then, in game:", SERIF_B(70), GOLD, "mm")
        d.rounded_rectangle((560, 470, 1360, 590), 10, fill=(0, 0, 0, 190), outline=(120, 120, 120, 200), width=2)
        d.text((600, 530), "Say: " + s[:n] + cur, font=SANS(56), fill=(255, 255, 255, 255), anchor="lm")
        d.text((W / 2, 700), "No restart. Saved panels and ticks survive across sessions.", font=SANS(34), fill=GRAY + (255,), anchor="mm")
    return overlay(img, draw)

MONTAGE = [
    # (v0, v1, kind, args, title, body, label)
    (B(16), B(18), "still", ("12-mining-night.png", None), "Mining night, in game after /reload",
     "\u201cA compact \"Mining night\" panel with my gold, bag space, Mithril Ore progress and a checklist for tonight.\u201d", "The prompt from Studio"),
    (B(18), B(21), "fight", None, "Target and party + Buffs and cooldowns, in combat", None, None),
    (B(21), B(24), "seal", None, "Seal watch, in combat", opening("Seal watch"), "Prompt"),
    (B(24), B(25), "still", ("10-raid-cockpit.png", None), "Raid cockpit", opening("Raid cockpit"), "Prompt"),
]
QM = 25  # quick cuts start at this bar
QUICK = [  # one beat each from B(QM)
    ("01-hero-sheet-repair-tab.png", "Hero sheet"),
    ("11-daily-planner-quests-after-trim.png", "Daily planner"),
    ("03-bags-and-supplies.png", "Bags and supplies"),
    ("02-gathering-run-ore-tab.png", "Gathering run"),
    ("04-professions-trade-tab.png", "Professions and reputation"),
    ("06-pocket-hud-buff-tab.png", "Pocket HUD"),
]

def quick_title(img, title):
    def draw(d):
        f = SERIF_B(52); w_ = f.getlength(title)
        d.rounded_rectangle((70, H - 160, 70 + w_ + 70, H - 70), 14, fill=NAVY + (215,), outline=(200, 160, 60, 170), width=2)
        d.rectangle((70, H - 146, 76, H - 84), fill=GOLD + (255,))
        d.text((105, H - 115), title, font=f, fill=GOLD + (255,), anchor="lm")
    return overlay(img, draw)

@lru_cache(maxsize=None)
def collage():
    names = ["01-hero-sheet-repair-tab.png", "02-gathering-run-ore-tab.png", "08-buffs-and-cooldowns-bars-tab.png", "09-target-and-party.png",
             "03-bags-and-supplies.png", "04-professions-trade-tab.png", "11-daily-planner-quests-after-trim.png", "06-pocket-hud-buff-tab.png",
             "07-seal-watch.png", "10-raid-cockpit.png"]
    img = bg_art().copy(); hh = 400
    ims = []
    for n in names:
        im = shot(n)
        s = hh / im.height; ims.append(im.resize((max(1, int(im.width * s)), hh), Image.LANCZOS))
    rows = [ims[:5], ims[5:]]
    for ri, row in enumerate(rows):
        tw = sum(i.width for i in row) + 24 * (len(row) - 1); s = min(1.0, (W - 120) / tw)
        row = [i.resize((int(i.width * s), int(i.height * s)), Image.LANCZOS) for i in row]
        tw = sum(i.width for i in row) + 24 * (len(row) - 1); x = (W - tw) // 2; y = 160 + ri * (hh + 40) + int((hh - row[0].height) / 2)
        for i in row: img.paste(i, (x, y)); x += i.width + 24
    return img

def seg_montage(t):
    if t >= B(16) and t < B(QM):
        for v0, v1, kind, args, title, body, label in MONTAGE:
            if v0 <= t < v1:
                x = (t - v0) / (v1 - v0)
                if kind == "seal":
                    img = seal_clip(t - v0 + 2.0, x)
                    img = caption(img, title, body, kind=label, pos="br")
                    img = tag(img, "real game footage, real time")
                elif kind == "fight":
                    img = fight_clip(t - v0, x)
                    img = caption(img, title, body, kind=label)
                    img = tag(img, "real game footage, real time", left=True)
                elif kind == "scroll":
                    img = still(args[0], x, args[1], scale=1.45, scroll=True, top_pad=60, bottom_pad=60, cx=1480)
                    img = caption(img, title, body, kind=label)
                else:
                    img = still(args[0], x, args[1])
                    img = caption(img, title, body, kind=label)
                if v0 == B(16) and t < v0 + 0.25:  # punch-in on the music's lift
                    z = 1 + 0.06 * (1 - (t - v0) / 0.25)
                    img = img.resize((int(W * z), int(H * z)), Image.BILINEAR).crop((int((W * z - W) / 2), int((H * z - H) / 2), int((W * z - W) / 2) + W, int((H * z - H) / 2) + H))
                return img
    k = int((t - B(QM)) / BEAT)
    if k < len(QUICK):
        name, title = QUICK[k]
        return quick_title(still(name, (t - B(QM) - k * BEAT) / BEAT, None), title)
    img = collage().copy()
    a = ease((t - (B(QM) + len(QUICK) * BEAT)) / 0.3)
    return overlay(img, lambda d: text_shadow(d, (W / 2, 80), "Ten panels from plain-English prompts. No hand edits.", SERIF_B(54), GOLD, "mm", alpha=int(255 * a)))

def seg_end(t):
    img = bg_art().copy()
    a = [ease((t - (B(28) + BEAT * i)) / 0.35) for i in range(4)]
    img = paste_logo(img, W / 2, 190, 640, a[0])
    def draw(d):
        text_shadow(d, (W / 2, 390), "An OpenUI Lang renderer in Lua", SERIF_B(62), GOLD, "mm", alpha=int(255 * a[0]))
        text_shadow(d, (W / 2, 480), "OpenUI Lang 1.0: level 1, 59 of 59 fixtures. Level 2, 12 of 12.", SANS(38), WHITE, "mm", alpha=int(255 * a[1]))
        text_shadow(d, (W / 2, 560), "Live generation in the Lua preview; native deployment via /reload.", SANS(38), WHITE, "mm", alpha=int(255 * a[2]))
        text_shadow(d, (W / 2, 680), "github.com/spenceclark/frame-craft", MONO(46), GOLD, "mm", alpha=int(255 * a[3]))
        text_shadow(d, (W / 2, 740), "MIT licence", SANS(32), GRAY, "mm", alpha=int(255 * a[3]))
        d.text((W / 2, 960), "Music: \u201cMedieval: Exploration\u201d by RandomMind, CC0 (opengameart.org)", font=SANS(26), fill=GRAY + (int(230 * a[3]),), anchor="mm")
        d.text((W / 2, 1000), "World of Warcraft is a trademark of Blizzard Entertainment. FrameCraft is not affiliated with Blizzard.", font=SANS(24), fill=GRAY + (int(200 * a[3]),), anchor="mm")
    img = overlay(img, draw)
    fade = ease((t - (END - 1.0)) / 1.0)
    if fade > 0: img = Image.blend(img, Image.new("RGB", (W, H), (0, 0, 0)), fade)
    return img

def frame(t):
    if t < B(2): img = seg_title(t)
    elif t < B(4): img = seg_tagline(t)
    elif t < B(13): img = seg_studio(t)
    elif t < B(15): img = seg_diagram(t)
    elif t < B(16): img = seg_reload(t)
    elif t < B(28): img = seg_montage(t)
    else: img = seg_end(t)
    if t < 0.4: img = Image.blend(Image.new("RGB", (W, H)), img, ease(t / 0.4))
    return img

if __name__ == "__main__":
    out = sys.argv[1]
    if "--preview" in sys.argv:
        ts = [float(v) for v in sys.argv[sys.argv.index("--preview") + 1].split(",")]
        os.makedirs(out, exist_ok=True)
        for t in ts: frame(t).save(f"{out}/t{t:06.2f}.jpg", quality=88)
        sys.exit(0)
    n = int(END * FPS)
    silent = out + ".video.mp4"
    p = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
                          "-c:v", "libx264", "-preset", "slow", "-crf", "17", "-pix_fmt", "yuv420p", silent], stdin=subprocess.PIPE)
    for i in range(n):
        p.stdin.write(frame(i / FPS).tobytes())
        if i % 150 == 0: print(f"{i}/{n}", flush=True)
    p.stdin.close(); p.wait()
    fade_start = END - 2.2
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", silent, "-i", f"{HERE}/music/Exploration_0.mp3",
                    "-filter_complex", f"[1:a]atrim=0:{END:.3f},loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000,afade=t=in:st=0:d=0.3,afade=t=out:st={fade_start:.3f}:d=2.2[a]",
                    "-map", "0:v", "-map", "[a]", "-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-shortest", out], check=True)
    os.remove(silent); print("done", out)
