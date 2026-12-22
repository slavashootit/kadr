/* Kadr on its own page: freeze a region, get a real PNG in the quick card, copy, save or pin it. Nothing leaves the browser. */
(() => {
  const en = document.documentElement.lang === "en";
  const T = en
    ? { bar: "Kadr on this page", area: "Capture area", ruler: "Ruler", tip: "Drag across any part of the page. Enter takes the whole screen, Esc cancels", rtip: "Drag from one point to another. Esc closes", copy: "Copy", copied: "Copied", nocopy: "Not allowed", save: "Save", pin: "Pin", close: "Discard", unpin: "Unpin", alt: "Your capture of this page", px: "px" }
    : { bar: "Kadr на цій сторінці", area: "Знімок області", ruler: "Лінійка", tip: "Обведи будь-яку частину сторінки. Enter знімає весь екран, Esc скасовує", rtip: "Протягни від точки до точки. Esc закриває", copy: "Копіювати", copied: "Скопійовано", nocopy: "Не дозволено", save: "Зберегти", pin: "Закріпити", close: "Прибрати", unpin: "Відкріпити", alt: "Твій знімок цієї сторінки", px: "px" };
  const I = {
    area: '<path d="M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2"/><circle cx="12" cy="12" r="2.500"/>',
    ruler: '<path d="M3 16 16 3l5 5L8 21zM7 12l2 2M10 9l3 3M13 6l2 2"/>', copy: '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/>',
    save: '<path d="M12 4v11M7 11l5 5 5-5M5 20h14"/>', pin: '<path d="M9 4h6l-1 6 3 3H7l3-3zM12 13v7"/>', x: '<path d="M6 6l12 12M18 6 6 18"/>' };
  const svg = n => `<svg viewBox="0 0 24 24" aria-hidden="true">${I[n]}</svg>`;
  const el = (tag, cls, html = "") => { const e = document.createElement(tag); e.className = cls; e.innerHTML = html; return e; };

  const strip = el("div", "kl-strip kl", `<button type="button" class="go" data-a="area">${svg("area")}${T.area}</button><button type="button" data-a="ruler">${svg("ruler")}${T.ruler}</button>`);
  strip.setAttribute("role", "toolbar"); strip.setAttribute("aria-label", T.bar);
  const stack = el("div", "kl-stack kl"); stack.setAttribute("aria-live", "polite");
  document.body.append(strip, stack);
  strip.addEventListener("click", e => { const b = e.target.closest("button"); if (b) open(b.dataset.a, b); });

  // ---- selection and ruler share one overlay ----
  let busy = false;
  function open(mode, from) {
    if (busy) return; busy = true;
    const o = el("div", "kl-over kl" + (mode === "ruler" ? " ruler" : ""), `<span class="kl-x"></span><span class="kl-y"></span><span class="kl-tag" hidden></span><p class="kl-tip" style="margin:0">${mode === "ruler" ? T.rtip : T.tip}</p>`);
    o.tabIndex = 0; o.setAttribute("role", "application"); o.setAttribute("aria-label", mode === "ruler" ? T.rtip : T.tip);
    const [lx, ly, tag] = o.children; let a = null, box = null;
    const label = (x, y, text) => { tag.hidden = false; tag.textContent = text; const w = tag.offsetWidth; tag.style.transform = `translate(${Math.max(6, Math.min(x + 14, innerWidth - w - 8))}px, ${Math.max(6, Math.min(y + 16, innerHeight - 36))}px)`; };
    const close = () => { o.remove(); removeEventListener("keydown", key, true); busy = false; from?.focus({ preventScroll: true }); };
    const key = e => {
      if (e.key === "Escape") { e.preventDefault(); close(); }
      else if (e.key === "Enter" && mode === "area") { e.preventDefault(); close(); shoot({ x: 0, y: 0, w: innerWidth, h: innerHeight }); }
    };
    addEventListener("keydown", key, true);
    o.addEventListener("pointermove", e => {
      const x = Math.max(0, Math.min(innerWidth, e.clientX)), y = Math.max(0, Math.min(innerHeight, e.clientY));
      lx.style.transform = `translateY(${y}px)`; ly.style.transform = `translateX(${x}px)`;
      if (!a) return label(x, y, `${Math.round(x)}, ${Math.round(y + scrollY)}`);
      if (mode === "ruler") {
        let dx = x - a.x, dy = y - a.y; if (e.shiftKey) Math.abs(dx) > Math.abs(dy) ? dy = 0 : dx = 0;
        const n = Math.hypot(dx, dy), ux = n ? -dy / n * 9 : 0, uy = n ? dx / n * 9 : 0, X = a.x + dx, Y = a.y + dy;
        box.innerHTML = `<path d="M${a.x} ${a.y}L${X} ${Y}M${a.x + ux} ${a.y + uy}L${a.x - ux} ${a.y - uy}M${X + ux} ${Y + uy}L${X - ux} ${Y - uy}" stroke="#04233a" stroke-width="5"/><path d="M${a.x} ${a.y}L${X} ${Y}M${a.x + ux} ${a.y + uy}L${a.x - ux} ${a.y - uy}M${X + ux} ${Y + uy}L${X - ux} ${Y - uy}" stroke="#4db8ff" stroke-width="2"/>`;
        return label(X, Y, `${Math.round(n)} ${T.px}`);
      }
      const r = { x: Math.min(a.x, x), y: Math.min(a.y, y), w: Math.abs(x - a.x), h: Math.abs(y - a.y) };
      Object.assign(box.style, { left: r.x + "px", top: r.y + "px", width: r.w + "px", height: r.h + "px" }); box.r = r;
      label(x, y, `${Math.round(r.w)} × ${Math.round(r.h)}`);
    });
    o.addEventListener("pointerdown", e => {
      e.preventDefault(); o.setPointerCapture(e.pointerId); a = { x: e.clientX, y: e.clientY }; o.classList.add("drag"); box?.remove();
      if (mode === "ruler") { box = document.createElementNS("http://www.w3.org/2000/svg", "svg"); box.setAttribute("class", "line"); }
      else box = el("div", "kl-sel", '<i style="left:0;top:0"></i><i style="left:100%;top:0"></i><i style="left:0;top:100%"></i><i style="left:100%;top:100%"></i>');
      o.append(box);
    });
    o.addEventListener("pointerup", () => {
      a = null; if (mode === "ruler") return;
      const r = box?.r; o.classList.remove("drag");
      if (!r || r.w < 12 || r.h < 12) { box?.remove(); box = null; return; }
      close(); shoot(r);
    });
    document.body.append(o); o.focus({ preventScroll: true });
  }

  // ---- a real picture: the page is redrawn inside an SVG and cropped on a canvas ----
  const cache = new Map();
  const dataUrl = src => cache.get(src) || cache.set(src, fetch(src).then(r => r.ok ? r.blob() : Promise.reject()).then(b => new Promise(ok => { const f = new FileReader(); f.onload = () => ok(f.result); f.readAsDataURL(b); })).catch(() => "")).get(src);
  async function render(r) {
    const y0 = scrollY, w = document.documentElement.clientWidth, h = innerHeight, copy = document.body.cloneNode(true);
    copy.querySelectorAll("script, .kl").forEach(e => e.remove());
    const nav = copy.querySelector("nav"); if (nav) nav.style.cssText = `position:absolute;left:0;right:0;top:${y0}px`;
    const live = [...document.body.querySelectorAll("img")].filter(i => !i.closest(".kl")), imgs = [...copy.querySelectorAll("img")];
    await Promise.all(imgs.map(async (i, k) => {
      const b = live[k]?.getBoundingClientRect(); i.removeAttribute("loading"); i.removeAttribute("srcset");
      if (b && b.width && b.bottom > 0 && b.top < h) i.setAttribute("src", await dataUrl(live[k].currentSrc || live[k].src)); else { if (b) i.style.height = b.height + "px"; i.removeAttribute("src"); }
    }));
    copy.style.cssText = `position:absolute;left:0;top:${-y0}px;width:${w}px;margin:0`;
    const css = [...document.styleSheets].map(s => { try { return [...s.cssRules].map(c => c.cssText).join("\n"); } catch { return ""; } }).join("\n");
    const root = getComputedStyle(document.body), page = document.createElement("div");
    page.setAttribute("xmlns", "http://www.w3.org/1999/xhtml");
    page.style.cssText = `position:relative;width:${w}px;height:${h}px;overflow:hidden;background:${root.backgroundColor}`;
    const st = document.createElement("style"); st.textContent = css; page.append(st, copy);
    const text = `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><foreignObject width="100%" height="100%">${new XMLSerializer().serializeToString(page)}</foreignObject></svg>`;
    const img = new Image(); img.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(text); await img.decode();
    const k = Math.min(2, devicePixelRatio || 1), c = document.createElement("canvas"); c.width = Math.round(r.w * k); c.height = Math.round(r.h * k);
    const g = c.getContext("2d"); g.scale(k, k); g.drawImage(img, -r.x, -r.y, w, h);
    return new Promise((ok, no) => c.toBlob(b => b ? ok(b) : no(new Error("empty")), "image/png"));
  }
  async function shoot(r) {
    const f = el("div", "kl-flash kl"); Object.assign(f.style, { left: r.x + "px", top: r.y + "px", width: r.w + "px", height: r.h + "px" }); document.body.append(f); setTimeout(() => f.remove(), 450);
    let blob; try { blob = await render(r); } catch (e) { console.warn("Kadr demo: this browser cannot redraw the page", e); return; }
    const url = URL.createObjectURL(blob);
    const card = el("div", "kl-card", `<figure><img alt="${T.alt}"></figure><div><button type="button" class="go" data-a="copy">${svg("copy")}<span>${T.copy}</span></button><button type="button" data-a="save">${svg("save")}${T.save}</button><button type="button" data-a="pin">${svg("pin")}${T.pin}</button><button type="button" data-a="x">${svg("x")}${T.close}</button></div>`);
    card.querySelector("img").src = url; while (stack.children.length > (innerWidth < 640 ? 0 : 1)) stack.firstChild.remove(); stack.append(card);
    card.addEventListener("click", async e => {
      const b = e.target.closest("button"); if (!b) return; const s = b.querySelector("span");
      if (b.dataset.a === "x") card.remove();
      if (b.dataset.a === "copy") { try { await navigator.clipboard.write([new ClipboardItem({ "image/png": blob })]); s.textContent = T.copied; } catch { s.textContent = T.nocopy; } setTimeout(() => s.textContent = T.copy, 1600); }
      if (b.dataset.a === "save") { const l = document.createElement("a"); l.href = url; l.download = "Kadr.png"; l.click(); }
      if (b.dataset.a === "pin") { card.remove(); pin(url, r); }
    });
  }
  // A pin stays above the page while it scrolls.
  function pin(url, r) {
    const k = Math.min(1, innerWidth * .7 / r.w, innerHeight * .6 / r.h), w = Math.round(r.w * k), h = Math.round(r.h * k);
    let x = Math.max(8, Math.min(r.x, innerWidth - w - 22)), y = Math.max(76, Math.min(r.y, innerHeight - h - 90)), d = null;
    const p = el("div", "kl-pin kl", `<img alt="${T.alt}"><button type="button" aria-label="${T.unpin}">✕</button>`), put = () => p.style.transform = `translate(${x}px, ${y}px)`;
    p.firstChild.src = url; p.style.width = w + "px"; p.style.height = h + "px"; put();
    p.lastChild.addEventListener("click", () => p.remove());
    p.addEventListener("pointerdown", e => { if (e.target.tagName === "BUTTON") return; p.setPointerCapture(e.pointerId); d = { x: e.clientX - x, y: e.clientY - y }; });
    p.addEventListener("pointermove", e => { if (d) { x = Math.max(40 - w, Math.min(innerWidth - 40, e.clientX - d.x)); y = Math.max(0, Math.min(innerHeight - 40, e.clientY - d.y)); put(); } });
    ["pointerup", "pointercancel"].forEach(n => p.addEventListener(n, () => d = null));
    document.body.append(p);
  }
})();
