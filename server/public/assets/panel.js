"use strict";
/* OBDeep admin deck: AJAX navigation, command palette, toasts, confirm modals, theme, loading bar. CSP-safe. */
(function () {
  const $ = (s, r) => (r || document).querySelector(s);
  const $$ = (s, r) => Array.from((r || document).querySelectorAll(s));
  const AJAX = { "X-Requested-With": "obdeep" };
  const icon = (d) => '<svg class="i" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">' + d + '</svg>';
  const ICONS = {
    success: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
    error: '<path d="M12 4l9 16H3zM12 10v4M12 17h.01"/>',
    info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/>',
    search: '<circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/>'
  };

  /* theme */
  try {
    const saved = localStorage.getItem("obdeep-theme");
    if (saved) document.documentElement.setAttribute("data-theme", saved);
  } catch (e) {}
  document.addEventListener("click", (e) => {
    if (e.target.closest("#theme-toggle")) {
      const now = document.documentElement.getAttribute("data-theme") === "light" ? "dark" : "light";
      document.documentElement.setAttribute("data-theme", now);
      try { localStorage.setItem("obdeep-theme", now); } catch (e) {}
    }
  });

  /* loading bar */
  const bar = () => $("#loadbar");
  let busy = 0;
  function load(on) {
    busy = Math.max(0, busy + (on ? 1 : -1));
    const b = bar();
    if (!b) return;
    if (busy > 0) { b.classList.remove("done"); b.classList.add("on"); }
    else { b.classList.remove("on"); b.classList.add("done"); }
  }

  /* toasts */
  function toast(text, type) {
    const host = $("#toasts");
    if (!host || !text) return;
    type = type || "info";
    const t = document.createElement("div");
    t.className = "toast " + type;
    t.setAttribute("role", type === "error" ? "alert" : "status");
    t.innerHTML = icon(ICONS[type] || ICONS.info);
    const p = document.createElement("p"); p.textContent = text;
    const x = document.createElement("button"); x.type = "button"; x.textContent = "×"; x.setAttribute("aria-label", "Kapat");
    t.append(p, x);
    host.appendChild(t);
    while (host.children.length > 4) host.firstChild.remove();
    const close = () => { t.classList.add("out"); setTimeout(() => t.remove(), 300); };
    x.addEventListener("click", close);
    setTimeout(close, type === "error" ? 6500 : 3800);
    requestAnimationFrame(() => t.classList.add("in"));
  }
  window.obdeepToast = toast;
  function flashes() {
    $$("[data-flash]").forEach((el) => { toast(el.textContent.trim(), el.dataset.flash === "bad" ? "error" : "success"); el.remove(); });
  }

  /* confirm modal */
  function confirmDialog(message, danger) {
    return new Promise((resolve) => {
      const d = document.createElement("dialog");
      d.className = "modal";
      d.innerHTML = '<div class="modal-body"><h2>Onayla</h2><p></p></div><div class="modal-foot">'
        + '<button type="button" class="ghost" data-no>Vazgeç</button>'
        + '<button type="button" class="' + (danger ? "danger" : "primary") + '" data-yes>Devam et</button></div>';
      $(".modal-body p", d).textContent = message;
      document.body.appendChild(d);
      let ok = false;
      $("[data-no]", d).onclick = () => d.close();
      $("[data-yes]", d).onclick = () => { ok = true; d.close(); };
      d.addEventListener("click", (e) => { if (e.target === d) d.close(); });
      d.addEventListener("close", () => { d.remove(); resolve(ok); });
      d.showModal();
      $("[data-yes]", d).focus();
    });
  }

  /* AJAX navigation: swap .page for internal admin GET links */
  const base = () => { const t = $("#search-trigger"); return t ? "" : ""; };
  function samePageLink(a) {
    if (!a || a.target || a.hasAttribute("download") || !$(".page")) return false;
    const url = new URL(a.href, location.href);
    return url.origin === location.origin && url.pathname === location.pathname.replace(/\/[^/]*$/, "/admin").replace(/\/admin$/, "/admin")
      ? false : url.origin === location.origin && (url.pathname.endsWith("/admin") || url.pathname.endsWith("/admin/"));
  }
  async function go(href, push) {
    load(true);
    try {
      const res = await fetch(href, { headers: AJAX, credentials: "same-origin" });
      if (res.status === 401) { location.href = href; return; }
      const html = await res.text();
      const doc = new DOMParser().parseFromString(html, "text/html");
      const page = $(".page", doc), current = $(".page");
      if (!page || !current) { location.href = href; return; }
      current.replaceWith(page);
      const nav = $(".rail-nav", doc), curNav = $(".rail-nav");
      if (nav && curNav) curNav.replaceWith(nav);
      const h1 = $(".topbar h1", doc); if (h1 && $(".topbar h1")) $(".topbar h1").textContent = h1.textContent;
      document.title = doc.title || document.title;
      if (push) history.pushState({ nb: 1 }, "", href);
      window.scrollTo(0, 0);
      const main = $("#main"); if (main) main.focus({ preventScroll: true });
      flashes();
      document.body.classList.remove("menu-open");
    } catch (e) {
      location.href = href;
    } finally {
      load(false);
    }
  }

  document.addEventListener("click", (e) => {
    if (e.defaultPrevented || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    const a = e.target.closest("a[href]");
    if (!a) return;
    const url = new URL(a.href, location.href);
    if (url.origin !== location.origin || !$(".page")) return;
    // Only intercept admin pages (…/admin or …/admin?…), keep real file links normal.
    if (!/\/admin(\/|\?|$)/.test(url.pathname + url.search)) return;
    if (a.closest(".rail") || a.closest(".page") || a.closest(".palette")) {
      e.preventDefault();
      const target = url.pathname + url.search;
      go(target, target !== location.pathname + location.search);
      const dlg = a.closest("dialog"); if (dlg) dlg.close();
    }
  });
  window.addEventListener("popstate", () => { if ($(".page")) go(location.pathname + location.search, false); });

  /* menu (mobile) */
  document.addEventListener("click", (e) => {
    if (e.target.closest(".menu-btn")) document.body.classList.toggle("menu-open");
    else if (e.target.closest(".scrim")) document.body.classList.remove("menu-open");
  });

  /* confirm on submit */
  document.addEventListener("submit", async (e) => {
    const form = e.target;
    if (!(form instanceof HTMLFormElement)) return;
    const msg = (e.submitter && e.submitter.getAttribute("data-confirm")) || form.getAttribute("data-confirm");
    if (!msg || form.dataset.confirmed) return;
    e.preventDefault();
    const danger = (e.submitter && e.submitter.classList.contains("danger")) || false;
    if (await confirmDialog(msg, danger)) { form.dataset.confirmed = "1"; (e.submitter || form).click ? form.requestSubmit(e.submitter || undefined) : form.submit(); }
  });

  /* copy */
  document.addEventListener("click", (e) => {
    const el = e.target.closest("[data-copy]");
    if (el) { navigator.clipboard && navigator.clipboard.writeText(el.getAttribute("data-copy")); toast("Panoya kopyalandı.", "success"); }
  });

  /* command palette */
  let palette = null;
  function openPalette() {
    if (palette || !$(".page")) return;
    let index = [];
    try { index = JSON.parse(($("#search-trigger") || {}).dataset.index || "[]"); } catch (e) {}
    const d = document.createElement("dialog");
    d.className = "palette";
    palette = d;
    d.innerHTML = '<div class="palette-input">' + icon(ICONS.search) + '<input type="search" placeholder="Sayfa ara: kullanıcı, güncelleme, bakım…" autocomplete="off" aria-label="Ara"></div>'
      + '<div class="palette-list" role="listbox"></div><div class="palette-foot">↑↓ gez · Enter aç · Esc kapat</div>';
    document.body.appendChild(d);
    const input = $("input", d), list = $(".palette-list", d);
    let items = [], sel = 0;
    const norm = (s) => String(s || "").toLocaleLowerCase("tr").replace(/ı/g, "i").replace(/ş/g, "s").replace(/ğ/g, "g").replace(/ü/g, "u").replace(/ö/g, "o").replace(/ç/g, "c");
    function render() {
      list.innerHTML = "";
      if (!items.length) { const p = document.createElement("p"); p.className = "palette-empty"; p.textContent = "Sonuç yok."; list.appendChild(p); return; }
      let group = "";
      items.forEach((it, n) => {
        if (it.g !== group) { group = it.g; const g = document.createElement("div"); g.className = "palette-group"; g.textContent = group; list.appendChild(g); }
        const b = document.createElement("button");
        b.type = "button"; b.className = "palette-item" + (n === sel ? " on" : ""); b.setAttribute("role", "option");
        b.innerHTML = "<b></b><span></span>"; $("b", b).textContent = it.t; $("span", b).textContent = it.g;
        b.onclick = () => choose(it);
        b.onmousemove = () => { if (sel !== n) { sel = n; $$(".palette-item", list).forEach((x, i) => x.classList.toggle("on", i === n)); } };
        list.appendChild(b);
      });
      const on = $(".palette-item.on", list); if (on) on.scrollIntoView({ block: "nearest" });
    }
    function filter() {
      const q = norm(input.value).split(/\s+/).filter(Boolean);
      items = !q.length ? index.slice() : index.filter((it) => { const h = norm(it.t + " " + it.g); return q.every((w) => h.includes(w)); });
      sel = 0; render();
    }
    function choose(it) { d.close(); go(it.u, it.u !== location.pathname + location.search); }
    input.addEventListener("input", filter);
    input.addEventListener("keydown", (e) => {
      if (e.key === "ArrowDown") { e.preventDefault(); sel = Math.min(items.length - 1, sel + 1); render(); }
      else if (e.key === "ArrowUp") { e.preventDefault(); sel = Math.max(0, sel - 1); render(); }
      else if (e.key === "Enter") { e.preventDefault(); if (items[sel]) choose(items[sel]); }
    });
    d.addEventListener("click", (e) => { if (e.target === d) d.close(); });
    d.addEventListener("close", () => { d.remove(); palette = null; });
    filter(); d.showModal(); input.focus();
  }
  document.addEventListener("click", (e) => { if (e.target.closest("#search-trigger")) openPalette(); });
  document.addEventListener("keydown", (e) => {
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k" && $(".page")) { e.preventDefault(); openPalette(); }
    if (e.key === "Escape") document.body.classList.remove("menu-open");
  });

  flashes();
})();
