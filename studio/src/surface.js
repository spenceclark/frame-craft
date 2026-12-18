// @ts-check
// The drawing surface: executes the toolkit's commands as absolutely positioned DOM elements
// inside a window frame. It draws what it is told; it does not lay anything out. Coordinates
// are the renderer's content coordinates (WoW UI units, shown 1:1 as CSS pixels).

/** @typedef {import("./preview.js").Color} Color */
/** @typedef {import("./preview.js").Surface} Surface */

const css = (/** @type {Color} */ c) =>
    c ? `rgba(${Math.round(c[0] * 255)}, ${Math.round(c[1] * 255)}, ${Math.round(c[2] * 255)}, ${c[3]})` : "";

const px = (/** @type {number} */ n) => `${n}px`;

/**
 * @typedef {object} WidgetRecord
 * @property {HTMLElement} el
 * @property {string} kind
 * @property {boolean} checked
 * @property {Set<string>} events
 * @property {boolean} [dragging]
 */

/**
 * @typedef {object} RootRecord
 * @property {HTMLElement} el
 * @property {HTMLElement} title
 * @property {HTMLElement} content
 * @property {string} panelId
 */

/** @implements {Surface} */
export class DomSurface {
    /** @param {HTMLElement} stage  the element the preview windows live in (position: relative) */
    constructor(stage) {
        this.stage = stage;
        this.doc = stage.ownerDocument;
        /** @type {Map<number, RootRecord>} */
        this.roots = new Map();
        /** @type {Map<number, WidgetRecord>} */
        this.widgets = new Map();
        /**
         * Window positions by panel id, so a new run keeps the window where the user put it.
         * @type {Map<string, { left: number, top: number }>}
         */
        this.positions = new Map();
        /** @type {(id: number, event: string, value?: boolean | number) => void} */
        this.onEvent = () => undefined;
        /** @type {Map<string, [number, number]>} */
        this.measureCache = new Map();
        this.ruler = this.doc.createElement("div");
        this.ruler.className = "fc-text fc-ruler";
        this.ruler.setAttribute("aria-hidden", "true");
        stage.appendChild(this.ruler);
    }

    /** @param {(id: number, event: string, value?: boolean | number) => void} handler */
    setEventHandler(handler) {
        this.onEvent = handler;
    }

    // -- roots -------------------------------------------------------------------------

    /** @param {number} id @param {string} panelId */
    createRoot(id, panelId) {
        const el = this.doc.createElement("section");
        el.className = "fc-window";
        el.dataset.panelId = panelId;
        el.style.display = "none"; // shown once it has a size
        const bar = this.doc.createElement("header");
        bar.className = "fc-titlebar";
        const title = this.doc.createElement("span");
        title.className = "fc-title";
        bar.appendChild(title);
        const content = this.doc.createElement("div");
        content.className = "fc-content";
        el.append(bar, content);
        const position = this.positions.get(panelId) ?? { left: 24, top: 24 };
        el.style.left = px(position.left);
        el.style.top = px(position.top);
        this.makeDraggable(el, bar, panelId);
        this.stage.appendChild(el);
        this.roots.set(id, { el, title, content, panelId });
    }

    /** @param {number} id @param {string} title */
    setRootTitle(id, title) {
        const root = this.roots.get(id);
        if (root) root.title.textContent = title;
    }

    /** @param {number} id @param {number} width @param {number} height */
    setRootSize(id, width, height) {
        const root = this.roots.get(id);
        if (!root) return;
        root.content.style.width = px(width);
        root.content.style.height = px(height);
        root.el.style.display = "";
    }

    /** @param {number} id */
    destroyRoot(id) {
        const root = this.roots.get(id);
        if (!root) return;
        root.el.remove();
        this.roots.delete(id);
    }

    /**
     * The toolkit owns the window position: drag by the title bar, kept inside the stage.
     * @param {HTMLElement} el @param {HTMLElement} handle @param {string} panelId
     */
    makeDraggable(el, handle, panelId) {
        handle.addEventListener("pointerdown", (down) => {
            if (down.button !== 0) return;
            const startX = down.clientX - el.offsetLeft;
            const startY = down.clientY - el.offsetTop;
            handle.setPointerCapture(down.pointerId);
            const move = (/** @type {PointerEvent} */ e) => {
                const maxLeft = Math.max(0, this.stage.clientWidth - el.offsetWidth);
                const maxTop = Math.max(0, this.stage.clientHeight - el.offsetHeight);
                const left = Math.min(Math.max(0, e.clientX - startX), maxLeft);
                const top = Math.min(Math.max(0, e.clientY - startY), maxTop);
                el.style.left = px(left);
                el.style.top = px(top);
                this.positions.set(panelId, { left, top });
            };
            const up = () => {
                handle.removeEventListener("pointermove", move);
                handle.removeEventListener("pointerup", up);
                handle.removeEventListener("pointercancel", up);
            };
            handle.addEventListener("pointermove", move);
            handle.addEventListener("pointerup", up);
            handle.addEventListener("pointercancel", up);
        });
    }

    // -- widgets -----------------------------------------------------------------------

    /** @param {number} id @param {number} rootId @param {string} kind @param {string} key */
    createWidget(id, rootId, kind, key) {
        const root = this.roots.get(rootId);
        if (!root) return;
        const el = this.doc.createElement("div");
        el.className = `fc-w fc-${kind}`;
        el.dataset.key = key;
        el.style.display = "none"; // shown once it has a rectangle
        if (kind === "bar") {
            const fill = this.doc.createElement("div");
            fill.className = "fc-bar-fill";
            const label = this.doc.createElement("span");
            label.className = "fc-bar-label";
            el.append(fill, label);
        } else if (kind === "check") {
            const box = this.doc.createElement("span");
            box.className = "fc-check-box";
            const label = this.doc.createElement("span");
            label.className = "fc-check-label";
            el.append(box, label);
            el.setAttribute("role", "checkbox");
            el.setAttribute("aria-checked", "false");
            el.tabIndex = 0;
        } else if (kind === "icon") {
            el.textContent = "?";
        } else if (kind === "slider") {
            const input = this.doc.createElement("input");
            input.type = "range";
            input.className = "fc-slider-input";
            el.append(input);
        }
        root.content.appendChild(el);
        this.widgets.set(id, { el, kind, checked: false, events: new Set() });
    }

    /** @param {number} id @param {string} text @param {number} size @param {string} align @param {boolean} wrap @param {Color} color */
    setText(id, text, size, align, wrap, color) {
        const w = this.widgets.get(id);
        if (!w) return;
        w.el.textContent = text;
        w.el.style.fontSize = px(size);
        w.el.style.textAlign = align;
        w.el.style.color = css(color);
        w.el.classList.toggle("fc-wrap", wrap);
    }

    /** @param {number} id @param {number} value @param {number} max @param {string | null} label @param {Color} color */
    setBar(id, value, max, label, color) {
        const w = this.widgets.get(id);
        if (!w) return;
        const fill = /** @type {HTMLElement} */ (w.el.firstElementChild);
        const ratio = max > 0 ? Math.min(Math.max(value / max, 0), 1) : 0;
        fill.style.width = `${ratio * 100}%`;
        fill.style.backgroundColor = css(color);
        /** @type {HTMLElement} */ (w.el.lastElementChild).textContent = label ?? "";
        w.el.setAttribute("role", "progressbar");
        w.el.setAttribute("aria-valuenow", String(value));
        w.el.setAttribute("aria-valuemax", String(max));
    }

    /** @param {number} id @param {string} label @param {boolean} checked */
    setCheck(id, label, checked) {
        const w = this.widgets.get(id);
        if (!w) return;
        w.checked = checked;
        w.el.classList.toggle("fc-checked", checked);
        w.el.setAttribute("aria-checked", String(checked));
        w.el.setAttribute("aria-label", label);
        /** @type {HTMLElement} */ (w.el.lastElementChild).textContent = label;
    }

    /**
     * @param {number} id @param {string | null} texture @param {number | null} itemId
     * @param {number | null} size @param {string | null} [countdown] time left, drawn on the icon
     */
    setIcon(id, texture, itemId, size, countdown = null) {
        const w = this.widgets.get(id);
        if (!w) return;
        // The preview has no game art: an icon is a labelled placeholder.
        w.el.title = texture ?? (itemId !== null ? `item ${itemId}` : "icon");
        w.el.textContent = texture ? texture.slice(0, 1).toUpperCase() : "?";
        if (size !== null) w.el.style.fontSize = px(Math.max(8, size * 0.6));
        w.el.classList.toggle("fc-icon-running", countdown !== null);
        if (countdown !== null) {
            const time = this.doc.createElement("span");
            time.className = "fc-icon-time";
            time.textContent = countdown;
            if (size !== null) time.style.fontSize = px(Math.max(8, Math.min(16, Math.floor(size * 0.4))));
            w.el.append(time);
        }
    }

    /** @param {number} id @param {number} value @param {number} min @param {number} max @param {number} step */
    setSlider(id, value, min, max, step) {
        const w = this.widgets.get(id);
        if (!w) return;
        const input = /** @type {HTMLInputElement} */ (w.el.firstElementChild);
        input.min = String(min);
        input.max = String(max);
        input.step = step > 0 ? String(step) : "any";
        // While the pointer holds the thumb, a repaint must not move it back.
        if (this.doc.activeElement !== input || !w.dragging) input.value = String(value);
    }

    /** @param {number} id @param {Color} color */
    setRectColor(id, color) {
        const w = this.widgets.get(id);
        if (w) w.el.style.backgroundColor = css(color);
    }

    /** @param {number} id @param {number} x @param {number} y @param {number} width @param {number} height */
    place(id, x, y, width, height) {
        const w = this.widgets.get(id);
        if (!w) return;
        const style = w.el.style;
        style.left = px(x);
        style.top = px(y);
        style.width = px(Math.max(0, width));
        style.height = px(Math.max(0, height));
        style.display = "";
    }

    /** @param {number} id @param {string} event */
    listen(id, event) {
        const w = this.widgets.get(id);
        if (!w || w.events.has(event)) return;
        w.events.add(event);
        w.el.classList.add("fc-interactive");
        if (event === "toggle") {
            // The page only reports the wish; Lua owns the state and sends the new props back.
            const toggle = () => this.onEvent(id, "toggle", !w.checked);
            w.el.addEventListener("click", toggle);
            w.el.addEventListener("keydown", (e) => {
                if (e.key === " " || e.key === "Enter") {
                    e.preventDefault();
                    toggle();
                }
            });
        } else if (event === "click") {
            w.el.addEventListener("click", () => this.onEvent(id, "click"));
        } else if (event === "change") {
            // "change" fires once the player lets go (or after a key press), not during a drag.
            const input = /** @type {HTMLInputElement} */ (w.el.firstElementChild);
            input.addEventListener("pointerdown", () => { w.dragging = true; });
            input.addEventListener("change", () => {
                w.dragging = false;
                this.onEvent(id, "change", Number(input.value));
            });
        }
    }

    /** @param {number} id */
    release(id) {
        const w = this.widgets.get(id);
        if (!w) return;
        w.el.remove();
        this.widgets.delete(id);
    }

    // -- text measurement --------------------------------------------------------------

    /**
     * Measured with a hidden element that has the same font rules as a text widget, so the
     * numbers match what the page will draw. Whole pixels, rounded up, so text never clips.
     * @param {string} text @param {number} size @param {number | null} maxWidth
     * @returns {[number, number]}
     */
    measureText(text, size, maxWidth) {
        const key = `${size}|${maxWidth ?? ""}|${text}`;
        const cached = this.measureCache.get(key);
        if (cached) return cached;
        const ruler = this.ruler;
        ruler.style.fontSize = px(size);
        ruler.style.width = "";
        ruler.classList.remove("fc-wrap");
        ruler.textContent = text === "" ? "\u200b" : text;
        let rect = ruler.getBoundingClientRect();
        let width = text === "" ? 0 : Math.ceil(rect.width);
        if (maxWidth !== null && maxWidth > 0 && width > maxWidth) {
            ruler.classList.add("fc-wrap");
            ruler.style.width = px(maxWidth);
            rect = ruler.getBoundingClientRect();
            width = maxWidth;
        }
        /** @type {[number, number]} */
        const result = [width, Math.ceil(rect.height)];
        if (this.measureCache.size > 4000) this.measureCache.clear();
        this.measureCache.set(key, result);
        return result;
    }
}
