"""Record a real Studio generation as a timestamped JPEG frame sequence via CDP screencast.
usage: capture.py OUTDIR PROMPT TITLE [--deploy]"""
import sys, os, json, base64, time
from playwright.sync_api import sync_playwright
out, prompt, title = sys.argv[1], sys.argv[2], sys.argv[3]
deploy = "--deploy" in sys.argv
os.makedirs(out, exist_ok=True)
CURSOR = """
(() => { const c=document.createElement('div'); c.id='fake-cursor';
c.innerHTML='<svg width="28" height="28" viewBox="0 0 24 24"><path d="M3 2 L3 19 L7.5 15 L10.5 22 L13.5 20.7 L10.6 14 L17 14 Z" fill="white" stroke="black" stroke-width="1.4" stroke-linejoin="round"/></svg>';
Object.assign(c.style,{position:'fixed',left:'-50px',top:'-50px',zIndex:2147483647,pointerEvents:'none',transition:'transform 80ms'});
document.documentElement.appendChild(c);
addEventListener('mousemove',e=>{c.style.left=(e.clientX-3)+'px';c.style.top=(e.clientY-2)+'px'},true);
addEventListener('mousedown',()=>c.style.transform='scale(0.85)',true);
addEventListener('mouseup',()=>c.style.transform='',true);})();
"""
log = []
with sync_playwright() as p:
    b = p.chromium.launch(channel="msedge", args=["--force-device-scale-factor=2"])
    pg = b.new_page(viewport={"width": 1920, "height": 1080}, device_scale_factor=2)
    pg.goto("http://127.0.0.1:8765/?dev"); pg.wait_for_timeout(3000)
    pg.evaluate(CURSOR)
    cdp = pg.context.new_cdp_session(pg)
    frames = []
    t0 = time.time()
    def on_frame(ev):
        n = len(frames)
        fn = os.path.join(out, f"f{n:05d}.jpg")
        with open(fn, "wb") as f: f.write(base64.b64decode(ev["data"]))
        frames.append({"file": os.path.basename(fn), "ts": ev["metadata"]["timestamp"]})
        try: cdp.send("Page.screencastFrameAck", {"sessionId": ev["sessionId"]})
        except Exception: pass
    cdp.on("Page.screencastFrame", on_frame)
    def mark(name): log.append({"event": name, "wall": time.time()}); print(name, round(time.time()-t0,2), flush=True)
    def glide(sel):
        box = pg.locator(sel).bounding_box()
        pg.mouse.move(box["x"]+box["width"]/2, box["y"]+box["height"]/2, steps=25)
    pg.mouse.move(960, 600)
    cdp.send("Page.startScreencast", {"format": "jpeg", "quality": 92, "maxWidth": 3840, "maxHeight": 2160, "everyNthFrame": 1})
    # keep frames flowing while idle: a 1px invisible ticker forces repaints
    pg.evaluate("""(()=>{const d=document.createElement('div');Object.assign(d.style,{position:'fixed',right:'0',bottom:'0',width:'1px',height:'1px',opacity:'0.01',zIndex:1});document.body.appendChild(d);let i=0;setInterval(()=>{d.style.background=(i++%2)?'#000':'#001'},33)})()""")
    mark("start"); pg.wait_for_timeout(1200)
    glide("#prompt"); pg.mouse.down(); pg.mouse.up(); pg.wait_for_timeout(300)
    pg.fill("#prompt", "")
    mark("type_start")
    pg.keyboard.type(prompt, delay=45)
    mark("type_end"); pg.wait_for_timeout(600)
    glide("#generate"); pg.wait_for_timeout(200)
    mark("generate_click"); pg.mouse.down(); pg.mouse.up()
    pg.wait_for_function("document.querySelector('#run-status') && !document.querySelector('#run-status').hidden && document.querySelector('#run-status').textContent !== 'in progress'", timeout=180000, polling=100)
    mark("generate_done:" + pg.locator("#run-status").text_content())
    pg.wait_for_timeout(1500)
    cur = pg.input_value("#save-title"); mark("title_now:" + cur)
    if title != "-" and cur != title:
        glide("#save-title"); pg.mouse.down(); pg.mouse.up()
        pg.fill("#save-title", ""); pg.keyboard.type(title, delay=60); mark("title_typed"); pg.wait_for_timeout(600)
    glide("#deploy"); pg.wait_for_timeout(400)
    mark("deploy_hover:" + pg.locator("#deploy").text_content())
    if deploy:
        pg.mouse.down(); pg.mouse.up(); mark("deploy_click")
        pg.wait_for_selector("#deploy-result:not([hidden]), #deploy-error:not([hidden])", timeout=60000)
        mark("deploy_done"); pg.wait_for_timeout(3000)
    else:
        pg.wait_for_timeout(1500)
    cdp.send("Page.stopScreencast"); pg.wait_for_timeout(300)
    src = pg.locator("#source").text_content()
    open(os.path.join(out, "source.txt"), "w", encoding="utf-8").write(src)
    try: open(os.path.join(out, "deploy_result.txt"), "w", encoding="utf-8").write(pg.locator("#deploy-result").inner_text() + "\n" + pg.locator("#deploy-error").inner_text())
    except Exception: pass
    b.close()
json.dump({"frames": frames, "log": log}, open(os.path.join(out, "frames.json"), "w"), indent=0)
print("frames", len(frames))
