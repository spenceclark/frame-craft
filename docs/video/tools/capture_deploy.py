import sys, os, json, base64, time
from playwright.sync_api import sync_playwright
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
CURSOR = open("capture.py").read().split('CURSOR = """')[1].split('"""')[0]
log = []
with sync_playwright() as p:
    b = p.chromium.launch(channel="msedge", args=["--force-device-scale-factor=2"])
    pg = b.new_page(viewport={"width": 1920, "height": 1080}, device_scale_factor=2)
    pg.goto("http://127.0.0.1:8765/?dev"); pg.wait_for_timeout(3000)
    pg.evaluate(CURSOR)
    pg.evaluate("window.scrollTo(0, 400)"); pg.wait_for_timeout(500)
    print("scrollY", pg.evaluate("scrollY"), "deploy box", pg.locator("#deploy").bounding_box())
    cdp = pg.context.new_cdp_session(pg); frames = []
    def on_frame(ev):
        fn = os.path.join(out, f"f{len(frames):05d}.jpg"); open(fn, "wb").write(base64.b64decode(ev["data"]))
        frames.append({"file": os.path.basename(fn), "ts": ev["metadata"]["timestamp"]})
        try: cdp.send("Page.screencastFrameAck", {"sessionId": ev["sessionId"]})
        except Exception: pass
    cdp.on("Page.screencastFrame", on_frame)
    pg.evaluate("""(()=>{const d=document.createElement('div');Object.assign(d.style,{position:'fixed',right:'0',bottom:'0',width:'1px',height:'1px',opacity:'0.01',zIndex:1});document.body.appendChild(d);let i=0;setInterval(()=>{d.style.background=(i++%2)?'#000':'#001'},33)})()""")
    bb = pg.locator("#deploy").bounding_box()
    pg.mouse.move(bb["x"] - 200, bb["y"] - 150)
    cdp.send("Page.startScreencast", {"format": "jpeg", "quality": 92, "maxWidth": 3840, "maxHeight": 2160})
    def mark(n): log.append({"event": n, "wall": time.time()}); print(n, flush=True)
    mark("start"); pg.wait_for_timeout(500)
    pg.mouse.move(bb["x"] + bb["width"] / 2, bb["y"] + bb["height"] / 2, steps=20); pg.wait_for_timeout(300)
    mark("deploy_click"); pg.mouse.down(); pg.mouse.up()
    pg.wait_for_selector("#deploy-result:not([hidden]), #deploy-error:not([hidden])", timeout=60000)
    mark("deploy_done"); pg.wait_for_timeout(3500)
    print("result box", pg.locator("#deploy-result").bounding_box())
    cdp.send("Page.stopScreencast"); pg.wait_for_timeout(300)
    open(os.path.join(out, "deploy_result.txt"), "w", encoding="utf-8").write(pg.locator("#deploy-result").inner_text())
    b.close()
json.dump({"frames": frames, "log": log}, open(os.path.join(out, "frames.json"), "w"))
print(len(frames))
