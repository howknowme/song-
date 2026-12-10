/* Glasswave client: talks to the local server and renders the glass UI.
   One page for both the desktop window (sidebar + player bar) and the iPhone (tab bar + mini player). */
(() => {
  "use strict";
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const root = document.documentElement;

  // ---- access token (from the pairing link) -------------------------------
  const params = new URLSearchParams(location.search);
  if (params.get("t")) {
    localStorage.setItem("gw-token", params.get("t"));
    history.replaceState(null, "", location.pathname);
  }
  const token = () => localStorage.getItem("gw-token") || "";
  const withT = (url) => url + (url.includes("?") ? "&" : "?") + "t=" + encodeURIComponent(token());

  async function api(path, body) {
    const res = await fetch(path, {
      method: body === undefined ? "GET" : "POST",
      headers: { "X-Token": token(), ...(body !== undefined ? { "Content-Type": "application/json" } : {}) },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || `Сервер ответил ${res.status}`);
    return data;
  }

  // The window on the computer itself can open folders; a phone can't.
  const isLocal = ["localhost", "127.0.0.1", "[::1]"].includes(location.hostname);
  root.classList.toggle("is-local", isLocal);
  // Real refraction only where backdrop-filter:url() works (desktop Chromium)
  const ua = navigator.userAgent;
  if (/Chrome\//.test(ua) && !/Mobile|Android|Edg\//.test(ua) && !matchMedia("(prefers-reduced-transparency: reduce)").matches) {
    root.classList.add("refract");
  }
  const wide = () => matchMedia("(min-width: 900px)").matches;

  // ---- state ---------------------------------------------------------------
  let state = { jobs: [], settings: null };
  let format = localStorage.getItem("gw-format") || null;
  let sheetJob = null;
  let view = "get";
  let libPlaylist = null; // job id when a playlist is open in the library

  // ---- toast ---------------------------------------------------------------
  let toastTimer;
  function toast(msg) {
    const t = $("#toast");
    t.textContent = msg;
    t.hidden = false;
    t.style.animation = "none"; void t.offsetWidth; t.style.animation = "";
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => (t.hidden = true), 3200);
  }

  // ---- formatting helpers ----------------------------------------------------
  const fmtDur = (s) => (s && isFinite(s) ? `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}` : "");
  const fmtSize = (b) => (b ? (b > 1e6 ? (b / 1e6).toFixed(1) + " МБ" : Math.round(b / 1e3) + " КБ") : "");
  const plural = (n, a, b, c) => { const m = n % 10, h = n % 100; return m === 1 && h !== 11 ? a : m >= 2 && m <= 4 && (h < 10 || h >= 20) ? b : c; };
  const tracksWord = (n) => `${n} ${plural(n, "трек", "трека", "треков")}`;
  const totalTime = (list) => {
    const s = list.reduce((a, t) => a + (t.duration || 0), 0);
    if (!s) return "";
    const h = Math.floor(s / 3600), m = Math.round((s % 3600) / 60);
    return h ? `${h} ч ${m} мин` : `${m} мин`;
  };
  const noteSvg = '<svg viewBox="0 0 24 24"><path d="M9 18V5.5l11-2V16"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="17.5" cy="16" r="2.5"/></svg>';
  const art = (src, cls = "") => src
    ? `<img class="art ${cls}" src="${esc(src)}" alt="" loading="lazy" referrerpolicy="no-referrer">`
    : `<div class="art art-ph ${cls}">${noteSvg}</div>`;
  const dlSvg = '<svg viewBox="0 0 24 24"><path d="M12 4v11"/><path d="m7.5 10.5 4.5 4.5 4.5-4.5"/><path d="M5 20h14"/></svg>';
  const folderSvg = '<svg viewBox="0 0 24 24"><path d="M3.5 7.5a2 2 0 0 1 2-2h4l2 2h7a2 2 0 0 1 2 2v7.5a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z"/></svg>';
  const playSvg = '<svg viewBox="0 0 24 24"><path d="M7.5 4.5v15l12-7.5z" class="fill"/></svg>';
  const eq = '<span class="eq" aria-hidden="true"><i></i><i></i><i></i></span>';

  // ---- views: phone tab bar + desktop sidebar ------------------------------
  function moveLens(el, lens) {
    if (!el || !lens) return;
    lens.style.left = el.offsetLeft + "px";
    lens.style.width = el.offsetWidth + "px";
  }
  function moveSideLens() {
    const el = $(".side-item.is-active"), lens = $("#sideLens");
    if (!el || !lens) return;
    lens.style.top = el.offsetTop + "px";
    lens.style.height = el.offsetHeight + "px";
  }
  function showView(name, opts = {}) {
    view = name;
    if (name !== "lib" || !opts.keepPlaylist) libPlaylist = opts.playlist ?? null;
    $$(".tab, .side-item").forEach((b) => {
      const on = b.dataset.view === name;
      b.classList.toggle("is-active", on);
      on ? b.setAttribute("aria-current", "page") : b.removeAttribute("aria-current");
    });
    moveLens($(".tab.is-active"), $("#tabLens"));
    moveSideLens();
    $$(".view").forEach((v) => v.classList.toggle("is-active", v.id === "view-" + name));
    if (name === "lib") renderLibrary();
    renderSidebar();
    ($("#main").scrollTo ? $("#main") : window).scrollTo({ top: 0 });
    window.scrollTo({ top: 0 });
  }
  $$(".tab, .side-item").forEach((b) => b.addEventListener("click", () => showView(b.dataset.view)));
  addEventListener("resize", () => {
    moveLens($(".tab.is-active"), $("#tabLens"));
    moveSideLens();
    const s = $("#formatSeg [aria-checked=true]");
    if (s) moveLens(s, $("#formatSeg .seg-lens"));
  });

  // ---- format segmented control -------------------------------------------
  function renderFormats() {
    const seg = $("#formatSeg");
    const f = state.settings.formats;
    if (!format || !f[format]) format = state.settings.format;
    if (!seg.children.length) {
      seg.innerHTML = '<span class="seg-lens"></span>' + Object.keys(f)
        .map((k) => `<button type="button" role="radio" data-f="${k}">${esc(f[k])}</button>`).join("");
      seg.addEventListener("click", (e) => {
        const b = e.target.closest("button"); if (!b) return;
        format = b.dataset.f; localStorage.setItem("gw-format", format); renderFormats();
      });
    }
    seg.querySelectorAll("button").forEach((b) => b.setAttribute("aria-checked", String(b.dataset.f === format)));
    requestAnimationFrame(() => moveLens(seg.querySelector("[aria-checked=true]"), seg.querySelector(".seg-lens")));
  }

  // ---- add links -------------------------------------------------------------
  const form = $("#addForm"), input = $("#urlInput");
  const links = (text) => (String(text || "").match(/https?:\/\/[^\s<>"']+/g) || []);
  function shake() { form.classList.remove("shake"); void form.offsetWidth; form.classList.add("shake"); }

  async function submitLinks(text, { fromInput = false } = {}) {
    const found = links(text);
    if (!found.length) {
      if (fromInput) { shake(); input.focus(); }
      toast(text && text.trim() ? "Это не похоже на ссылку" : "Вставьте ссылку на трек или плейлист");
      return;
    }
    $("#goBtn").disabled = true;
    try {
      const { jobs } = await api("/api/jobs", { url: found.join(" "), format });
      if (fromInput) input.value = "";
      askNotifications();
      toast(jobs.length > 1 ? `Добавлено ссылок: ${jobs.length}` : "Добавлено в загрузки");
      if (view !== "get") showView("get");
      await refresh();
    } catch (err) {
      toast(err.message);
    } finally {
      $("#goBtn").disabled = false;
    }
  }
  form.addEventListener("submit", (e) => {
    e.preventDefault();
    const v = input.value.trim();
    if (!v) { shake(); input.focus(); return; }
    submitLinks(v, { fromInput: true });
  });
  $("#pasteBtn").addEventListener("click", async () => {
    try {
      const text = await navigator.clipboard.readText();
      if (!text) throw 0;
      input.value = text.trim();
      submitLinks(input.value, { fromInput: true });
    } catch {
      input.focus();
      toast(wide() ? "Нажмите Ctrl V" : "Удерживайте поле и выберите «Вставить»");
    }
  });

  // Ctrl+V anywhere in the window (outside text fields) downloads the link
  document.addEventListener("paste", (e) => {
    if (e.target.closest?.("input, textarea, select, [contenteditable]")) return;
    const text = e.clipboardData?.getData("text") || "";
    if (!text.trim()) return;
    e.preventDefault();
    submitLinks(text);
  });

  // Drag a link from the browser into the window
  let dragDepth = 0;
  const dragHasLink = (e) => [...(e.dataTransfer?.types || [])].some((t) => t === "text/uri-list" || t === "text/plain");
  addEventListener("dragenter", (e) => { if (!dragHasLink(e)) return; dragDepth++; $("#drop").hidden = false; });
  addEventListener("dragleave", () => { if (--dragDepth <= 0) { dragDepth = 0; $("#drop").hidden = true; } });
  addEventListener("dragover", (e) => { if (dragHasLink(e)) e.preventDefault(); });
  addEventListener("drop", (e) => {
    if (!dragHasLink(e)) return;
    e.preventDefault(); dragDepth = 0; $("#drop").hidden = true;
    submitLinks(e.dataTransfer.getData("text/uri-list") || e.dataTransfer.getData("text/plain"));
  });

  // ---- downloads list --------------------------------------------------------
  const isActive = (j) => ["queued", "fetching", "downloading"].includes(j.status);
  function jobProgress(j) {
    const n = j.tracks.length;
    if (!n) return { p: 0, done: 0, n };
    const done = j.tracks.filter((t) => t.status === "done").length;
    const p = j.tracks.reduce((a, t) => a + (t.status === "done" ? 1 : t.progress || 0), 0) / n;
    return { p, done, n };
  }

  function jobHTML(j) {
    const { p, done, n } = jobProgress(j);
    const active = isActive(j);
    let sub = "", subCls = "", end = "";
    const ring = (val, spin) => `
      <button class="ring ${spin ? "spin" : ""}" data-act="cancel" aria-label="Остановить загрузку" title="Остановить">
        <svg class="r" viewBox="0 0 40 40"><circle class="track" cx="20" cy="20" r="17"/>
        <circle class="val" cx="20" cy="20" r="17" style="${spin ? "" : `stroke-dashoffset:${107 - 107 * val}`}"/></svg>
        <span class="stop"></span></button>`;

    if (j.status === "queued") { sub = "В очереди"; end = ring(0, true); }
    else if (j.status === "fetching") { sub = "Читаю ссылку…"; end = ring(0, true); }
    else if (j.status === "downloading") {
      const cur = j.tracks.find((t) => ["downloading", "converting"].includes(t.status));
      sub = j.kind === "playlist" ? `${done} из ${tracksWord(n)}` : (cur?.status === "converting" ? "Конвертация…" : `${Math.round(p * 100)}%`);
      if (j.kind === "playlist" && cur) sub += ` · ${cur.title}`;
      if (!n) sub = j.artist || "Загрузка…";
      end = ring(p, !n);
    } else if (j.status === "done") {
      sub = j.error ? j.error : j.kind === "playlist" ? `Готово · ${tracksWord(done)}` : `Готово · ${fmtSize(j.tracks[0]?.size)}`;
      subCls = j.error ? "err" : "ok";
      const t = j.tracks.find((x) => x.status === "done");
      if (j.kind === "playlist") end = `<span class="act">Открыть</span>`;
      else if (t) end = `<button class="act tint" data-play="${t.id}">${playSvg}Слушать</button>`;
    } else if (j.status === "cancelled") { sub = "Остановлено"; end = `<button class="act" data-act="retry">Повторить</button>`; }
    else { sub = j.error || "Ошибка"; subCls = "err"; end = `<button class="act" data-act="retry">Повторить</button>`; }

    const artist = j.artist && j.status !== "downloading" && j.status !== "error" ? esc(j.artist) : "";
    return `
      ${art(j.thumb, j.kind === "playlist" ? "stack" : "")}
      <div class="job-meta">
        <div class="job-title">${esc(j.title)}</div>
        ${artist && subCls !== "err" ? `<div class="job-sub">${artist}</div>` : ""}
        <div class="job-sub ${subCls}">${esc(sub)}</div>
        ${active ? `<div class="bar ${n ? "" : "indet"}"><i style="width:${(p * 100).toFixed(1)}%"></i></div>` : ""}
      </div>
      <div>${end}</div>`;
  }

  // a notification when a download finishes while the window is in the background
  const lastStatus = new Map();
  function notifyFinished() {
    for (const j of state.jobs) {
      const before = lastStatus.get(j.id);
      lastStatus.set(j.id, j.status);
      if (!before || before === j.status || !isActive({ status: before })) continue;
      if (!document.hidden && document.hasFocus()) continue;
      if (!("Notification" in window) || Notification.permission !== "granted") continue;
      const ok = j.status === "done";
      const { done } = jobProgress(j);
      try {
        new Notification(ok ? "Скачано" : "Не удалось скачать", {
          body: ok ? `${j.title}${j.kind === "playlist" ? ` · ${tracksWord(done)}` : ""}` : `${j.title}\n${j.error || ""}`,
          icon: j.thumb || "/icon-512.png", tag: j.id, silent: true,
        }).onclick = () => { focus(); showView("get"); };
      } catch {}
    }
  }
  function askNotifications() {
    if (isLocal && "Notification" in window && Notification.permission === "default") Notification.requestPermission().catch(() => {});
  }

  // keyed render so entrance animations only play for new rows
  const rows = new Map();
  function renderJobs() {
    const list = $("#jobList");
    const seen = new Set();
    state.jobs.forEach((j, i) => {
      seen.add(j.id);
      let el = rows.get(j.id);
      if (!el) {
        el = document.createElement("div");
        el.className = "glass job";
        el.dataset.id = j.id;
        rows.set(j.id, el);
      }
      const html = jobHTML(j);
      if (el._html !== html) { el.innerHTML = html; el._html = html; }
      el.classList.toggle("is-click", j.tracks.length > 0);
      if (list.children[i] !== el) list.insertBefore(el, list.children[i] || null);
    });
    for (const [id, el] of rows) if (!seen.has(id)) { el.remove(); rows.delete(id); }
    $("#jobEmpty").hidden = state.jobs.length > 0;
    $("#clearDone").hidden = !state.jobs.some((j) => !isActive(j));

    const active = state.jobs.filter(isActive).length;
    $$("[data-badge]").forEach((b) => { b.hidden = !active; b.textContent = active; });
    document.title = active ? `Glasswave · ↓${active}` : "Glasswave";

    if (!current()) setAmbient(state.jobs.find((j) => j.thumb)?.thumb);
    if (sheetJob) renderSheetJob();
  }

  $("#jobList").addEventListener("click", async (e) => {
    const row = e.target.closest(".job"); if (!row) return;
    const id = row.dataset.id;
    const playId = e.target.closest("[data-play]")?.dataset.play;
    if (playId) { e.stopPropagation(); playTrackById(playId); return; }
    const act = e.target.closest("[data-act]")?.dataset.act;
    if (act) {
      e.stopPropagation();
      try { await api(`/api/jobs/${id}/${act}`, {}); refresh(); } catch (err) { toast(err.message); }
      return;
    }
    const j = state.jobs.find((x) => x.id === id);
    if (j && j.tracks.length) openJobSheet(j.id);
  });
  $("#clearDone").addEventListener("click", async () => {
    const done = state.jobs.filter((j) => !isActive(j));
    await Promise.all(done.map((j) => api(`/api/jobs/${j.id}/delete`, {}).catch(() => {})));
    toast("Список очищен. Файлы остались в медиатеке");
    refresh();
  });

  // ---- ambient backdrop ----------------------------------------------------
  let ambientSrc = null;
  function setAmbient(src) {
    if (!src || src === ambientSrc) return;
    ambientSrc = src;
    const img = new Image();
    img.referrerPolicy = "no-referrer";
    img.onload = () => {
      const el = $("#ambientArt");
      el.classList.remove("on");
      setTimeout(() => { el.style.backgroundImage = `url("${src.replace(/"/g, "%22")}")`; el.classList.add("on"); }, 200);
    };
    img.src = src;
  }

  // ---- library -------------------------------------------------------------
  // Tracks carry their playlist's name as the album when the source had none.
  function allTracks() {
    const out = [];
    for (const j of state.jobs) for (const t of j.tracks) {
      if (t.status !== "done") continue;
      out.push({ ...t, album: t.album || (j.kind === "playlist" ? j.title : ""), job: j.id });
    }
    return out;
  }
  const trackById = (id) => allTracks().find((t) => t.id === id);
  const playlists = () => state.jobs.filter((j) => j.kind === "playlist" && j.tracks.some((t) => t.status === "done"));
  const plTracks = (jid) => allTracks().filter((t) => t.job === jid);

  function trackRow(t, i) {
    const on = current()?.id === t.id;
    const action = isLocal
      ? `<button class="icon-btn" data-folder="${t.id}" aria-label="Показать в папке" title="Показать в папке">${folderSvg}</button>`
      : `<a class="icon-btn" href="${withT(`/api/file/${t.id}?dl=1`)}" download aria-label="Сохранить «${esc(t.title)}»" data-stop>${dlSvg}</a>`;
    return `<div class="trk ${on ? "playing" : ""}" data-track="${t.id}" role="button" tabindex="0">
      <span class="num">${i + 1}</span>
      <span class="cover">${art(t.thumb)}${eq}</span>
      <div class="job-meta"><div class="job-title">${esc(t.title)}</div><div class="job-sub">${esc(t.artist || "")}${
        t.source ? `<span class="origin"> · с ${esc(t.source)}</span>` : ""}</div></div>
      <span class="album only-wide">${esc(t.album || "")}</span>
      <div class="trk-end"><span class="dur">${fmtDur(t.duration)}</span>${action}</div>
    </div>`;
  }

  let libList = []; // what the library shows right now (also the play queue for its rows)
  function renderLibrary() {
    const q = $("#libSearch").value.trim().toLowerCase();
    const pl = libPlaylist && state.jobs.find((j) => j.id === libPlaylist);
    if (libPlaylist && !pl) libPlaylist = null;
    const base = pl ? plTracks(pl.id) : allTracks();
    libList = base.filter((t) => !q || `${t.title} ${t.artist} ${t.album}`.toLowerCase().includes(q));

    $("#libBack").hidden = !pl;
    $("#t-lib").textContent = pl ? pl.title : "Медиатека";
    $("#libSub").textContent = base.length
      ? [pl?.artist, tracksWord(base.length), totalTime(base)].filter(Boolean).join(" · ")
      : "";
    $("#libActions").hidden = !base.length;
    $("#openFolder").hidden = !isLocal;

    const pls = pl ? [] : playlists().filter((j) => !q || `${j.title} ${j.artist}`.toLowerCase().includes(q));
    $("#libPlaylistsWrap").hidden = !pls.length;
    $("#libPlaylists").innerHTML = pls.map((j) => `
      <button class="card" data-pl="${j.id}">
        <span class="card-art">${art(j.thumb)}<span class="card-play" data-plplay="${j.id}">${playSvg}</span></span>
        <b>${esc(j.title)}</b><span>${esc(j.artist || tracksWord(plTracks(j.id).length))}</span>
      </button>`).join("");
    $("#libSongsTitle").hidden = !libList.length || (!pls.length && !!pl);
    $("#libSongsTitle").textContent = pl ? "" : "Песни";

    $("#libList").classList.toggle("in-playlist", !!pl);
    const html = libList.map(trackRow).join("");
    if ($("#libList")._html !== html) { $("#libList").innerHTML = html; $("#libList")._html = html; }
    $("#libEmpty").hidden = libList.length > 0 || pls.length > 0;
    $("#libEmpty h2").textContent = q && base.length ? "Ничего не найдено" : "Медиатека пуста";
    renderSidebar();
  }
  $("#libSearch").addEventListener("input", renderLibrary);
  $("#libBack").addEventListener("click", () => { libPlaylist = null; renderLibrary(); });
  $("#playAll").addEventListener("click", () => playList(libList, 0, false));
  $("#shuffleAll").addEventListener("click", () => playList(libList, 0, true));
  $("#openFolder").addEventListener("click", () => openFolder(libPlaylist ? { job: libPlaylist } : {}));
  $("#libPlaylists").addEventListener("click", (e) => {
    const quick = e.target.closest("[data-plplay]");
    if (quick) { e.stopPropagation(); playList(plTracks(quick.dataset.plplay), 0, false); return; }
    const c = e.target.closest("[data-pl]");
    if (c) { libPlaylist = c.dataset.pl; renderLibrary(); $("#main").scrollTo?.({ top: 0 }); }
  });

  async function openFolder(what) {
    try { await api("/api/open", what); } catch (err) { toast(err.message); }
  }

  function renderSidebar() {
    const pls = playlists();
    $("#sidePlTitle").hidden = !pls.length;
    const html = pls.map((j) => `<button class="side-pl ${view === "lib" && libPlaylist === j.id ? "is-active" : ""}" data-pl="${j.id}">
      ${art(j.thumb)}<span>${esc(j.title)}</span></button>`).join("");
    const box = $("#sidePls");
    if (box._html !== html) { box.innerHTML = html; box._html = html; }
  }
  $("#sidePls").addEventListener("click", (e) => {
    const b = e.target.closest("[data-pl]"); if (!b) return;
    $("#libSearch").value = "";
    showView("lib", { playlist: b.dataset.pl });
  });

  // track rows anywhere (library, playlist sheet, up next) play within their list
  function onTrackClick(e, list) {
    if (e.target.closest("[data-stop]")) return;
    const f = e.target.closest("[data-folder]");
    if (f) { e.stopPropagation(); openFolder({ track: f.dataset.folder }); return; }
    const row = e.target.closest("[data-track]"); if (!row) return;
    const items = list();
    const i = items.findIndex((x) => x.id === row.dataset.track);
    if (i < 0) return;
    if (current()?.id === items[i].id) { toggle(); return; }
    playList(items, i, false);
  }
  $("#libList").addEventListener("click", (e) => onTrackClick(e, () => libList));
  $("#sheetBody").addEventListener("click", (e) => onTrackClick(e, () => (sheetJob ? plTracks(sheetJob) : [])));
  $("#npUpNext").addEventListener("click", (e) => {
    const row = e.target.closest("[data-qi]"); if (!row) return;
    playIndex(+row.dataset.qi);
  });

  // ---- player --------------------------------------------------------------
  const audio = $("#audio"), player = $("#player");
  let queue = [], order = [], pos = -1; // order: indexes into queue (shuffled or not)
  let shuffle = localStorage.getItem("gw-shuffle") === "1";
  let repeat = localStorage.getItem("gw-repeat") || "off"; // off | all | one
  audio.volume = Math.min(1, Math.max(0, +(localStorage.getItem("gw-vol") ?? 0.9)));
  const current = () => (pos >= 0 ? queue[order[pos]] : null);

  function makeOrder(start) {
    order = queue.map((_, i) => i);
    if (shuffle) {
      for (let i = order.length - 1; i > 0; i--) { const k = Math.floor(Math.random() * (i + 1)); [order[i], order[k]] = [order[k], order[i]]; }
      const at = order.indexOf(start);
      if (at > 0) [order[0], order[at]] = [order[at], order[0]];
      pos = 0;
    } else pos = start;
  }
  function playList(list, start = 0, shuffled = false) {
    if (!list.length) return;
    queue = list.map((t) => ({ ...t }));
    if (shuffled) { shuffle = true; start = Math.floor(Math.random() * list.length); }
    makeOrder(start);
    renderModes();
    load(true);
  }
  function playTrackById(id) {
    const all = allTracks();
    const t = all.find((x) => x.id === id);
    if (!t) return;
    const ctx = t.job ? plTracks(t.job) : [t];
    playList(ctx, Math.max(0, ctx.findIndex((x) => x.id === id)));
  }
  function playIndex(qi) {
    const p = order.indexOf(qi);
    if (p >= 0) { pos = p; load(true); }
  }

  function load(autoplay, at = 0) {
    const t = current();
    if (!t) return;
    audio.src = withT(`/api/file/${t.id}`);
    if (at) audio.currentTime = at;
    if (autoplay) audio.play().catch(() => {});
    player.hidden = false;
    $("#playerArt").src = t.thumb || "/icon.svg";
    $("#playerTitle").textContent = t.title;
    $("#playerArtist").textContent = t.artist || t.album || "";
    setAmbient(t.thumb);
    if ("mediaSession" in navigator) {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: t.title, artist: t.artist || "", album: t.album || "",
        artwork: t.thumb ? [{ src: t.thumb, sizes: "512x512" }] : [{ src: "/icon-512.png", sizes: "512x512", type: "image/png" }],
      });
    }
    $$("[data-track]").forEach((r) => r.classList.toggle("playing", r.dataset.track === t.id));
    renderNP();
    saveSession();
  }
  function toggle() {
    if (!current()) { if (libList.length) playList(libList); return; }
    audio.paused ? audio.play().catch(() => {}) : audio.pause();
  }
  function next(auto = false) {
    if (!queue.length) return;
    if (auto && repeat === "one") { audio.currentTime = 0; audio.play(); return; }
    if (pos + 1 < order.length) pos++;
    else if (repeat === "all" || !auto) { if (shuffle) makeOrder(Math.floor(Math.random() * queue.length)); pos = 0; }
    else { audio.pause(); audio.currentTime = 0; return; }
    load(true);
  }
  function prev() {
    if (audio.currentTime > 3 || pos <= 0) { audio.currentTime = 0; return; }
    pos--; load(true);
  }
  function seekBy(s) { if (current()) audio.currentTime = Math.max(0, Math.min((audio.duration || 0) - 0.5, audio.currentTime + s)); }

  function renderModes() {
    for (const id of ["#pShuffle", "#npShuffle"]) $(id).classList.toggle("on", shuffle);
    for (const id of ["#pRepeat", "#npRepeat"]) {
      $(id).classList.toggle("on", repeat !== "off");
      $(id).classList.toggle("rep-one", repeat === "one");
      $(id).title = { off: "Повтор выключен", all: "Повторять очередь", one: "Повторять песню" }[repeat];
    }
  }
  function toggleShuffle() {
    shuffle = !shuffle; localStorage.setItem("gw-shuffle", shuffle ? "1" : "0");
    if (current()) { const qi = order[pos]; makeOrder(qi); if (!shuffle) pos = qi; }
    renderModes(); renderNP();
    toast(shuffle ? "Перемешивание включено" : "Перемешивание выключено");
  }
  function cycleRepeat() {
    repeat = { off: "all", all: "one", one: "off" }[repeat]; localStorage.setItem("gw-repeat", repeat);
    renderModes();
  }

  $("#playerToggle").addEventListener("click", toggle);
  $("#npToggle").addEventListener("click", toggle);
  $("#pNext").addEventListener("click", () => next());
  $("#npNext").addEventListener("click", () => next());
  $("#pPrev").addEventListener("click", prev);
  $("#npPrev").addEventListener("click", prev);
  $("#pShuffle").addEventListener("click", toggleShuffle);
  $("#npShuffle").addEventListener("click", toggleShuffle);
  $("#pRepeat").addEventListener("click", cycleRepeat);
  $("#npRepeat").addEventListener("click", cycleRepeat);

  const setRange = (el, frac) => { el.value = Math.round(frac * 1000); el.style.setProperty("--p", (frac * 100).toFixed(2) + "%"); };
  let seeking = false;
  for (const id of ["#pSeek", "#npSeek"]) {
    const el = $(id);
    el.addEventListener("input", () => {
      seeking = true;
      el.style.setProperty("--p", el.value / 10 + "%");
      const t = (el.value / 1000) * (audio.duration || 0);
      paintTimes(t);
    });
    el.addEventListener("change", () => { seeking = false; if (audio.duration) audio.currentTime = (el.value / 1000) * audio.duration; });
  }
  const vol = $("#pVol");
  const paintVol = () => { vol.value = Math.round(audio.volume * 100); vol.style.setProperty("--p", audio.volume * 100 + "%"); };
  vol.addEventListener("input", () => { audio.volume = vol.value / 100; });
  audio.addEventListener("volumechange", () => { paintVol(); localStorage.setItem("gw-vol", String(audio.volume)); });
  paintVol();

  function paintTimes(t) {
    const d = audio.duration || current()?.duration || 0;
    $("#pCur").textContent = $("#npCur").textContent = fmtDur(t) || "0:00";
    const left = Math.max(0, d - t);
    $("#pLeft").textContent = fmtDur(d) || "0:00";
    $("#npLeft").textContent = "-" + (fmtDur(left) || "0:00");
  }
  audio.addEventListener("timeupdate", () => {
    const d = audio.duration || 0, frac = d ? audio.currentTime / d : 0;
    $("#playerBar").style.width = frac * 100 + "%";
    if (!seeking) { setRange($("#pSeek"), frac); setRange($("#npSeek"), frac); paintTimes(audio.currentTime); }
    if ("mediaSession" in navigator && d && navigator.mediaSession.setPositionState) {
      try { navigator.mediaSession.setPositionState({ duration: d, position: Math.min(d, audio.currentTime), playbackRate: 1 }); } catch {}
    }
    if (Math.floor(audio.currentTime) % 5 === 0) saveSession();
  });
  const paintPlaying = () => root.classList.toggle("paused-all", audio.paused);
  audio.addEventListener("play", () => { paintPlaying(); $("#playerToggle").ariaLabel = $("#npToggle").ariaLabel = "Пауза"; });
  audio.addEventListener("pause", () => { paintPlaying(); $("#playerToggle").ariaLabel = $("#npToggle").ariaLabel = "Играть"; saveSession(); });
  audio.addEventListener("ended", () => next(true));
  audio.addEventListener("error", () => {
    if (!current()) return;
    toast("Не удалось открыть файл. Возможно, его удалили с диска");
  });
  paintPlaying();

  if ("mediaSession" in navigator) {
    const ms = navigator.mediaSession;
    const h = (a, f) => { try { ms.setActionHandler(a, f); } catch {} };
    h("play", () => audio.play()); h("pause", () => audio.pause());
    h("previoustrack", prev); h("nexttrack", () => next());
    h("seekbackward", () => seekBy(-10)); h("seekforward", () => seekBy(10));
    h("seekto", (d) => { audio.currentTime = d.seekTime; });
  }

  // remember the queue between launches
  function saveSession() {
    if (!current()) return;
    localStorage.setItem("gw-session", JSON.stringify({ ids: queue.map((t) => t.id), order, pos, time: audio.currentTime || 0 }));
  }
  let restored = false;
  function restoreSession() {
    if (restored) return;
    restored = true;
    try {
      const s = JSON.parse(localStorage.getItem("gw-session") || "null");
      if (!s) return;
      const all = new Map(allTracks().map((t) => [t.id, t]));
      if (!s.ids.every((id) => all.has(id))) return;
      queue = s.ids.map((id) => all.get(id));
      order = s.order; pos = s.pos;
      if (!current()) return;
      load(false, s.time);
    } catch {}
  }

  // ---- now playing ---------------------------------------------------------
  function openNP() { if (!current()) return; renderNP(); $("#np").hidden = false; }
  function closeNP() { $("#np").hidden = true; }
  $("#playerNow").addEventListener("click", openNP);
  $("#pExpand").addEventListener("click", openNP);
  $("#npClose").addEventListener("click", closeNP);
  function renderNP() {
    const t = current();
    if (!t) return;
    $("#npArt").src = t.thumb || "/icon-512.png";
    $("#npBg").style.backgroundImage = t.thumb ? `url("${t.thumb.replace(/"/g, "%22")}")` : "none";
    $("#npTitle").textContent = t.title;
    $("#npArtist").textContent = [t.artist, t.album].filter(Boolean).join(" — ");
    $("#npQueue").textContent = queue.length > 1 ? `Трек ${pos + 1} из ${queue.length}${shuffle ? " · вперемешку" : ""}` : "";
    const upcoming = order.slice(pos + 1, pos + 7);
    $("#npUpNext").hidden = $("#npUpNextTitle").hidden = !upcoming.length;
    $("#npUpNext").innerHTML = upcoming.map((qi) => {
      const u = queue[qi];
      return `<div class="trk" data-qi="${qi}" role="button" tabindex="0"><span class="cover">${art(u.thumb)}</span>
        <div class="job-meta"><div class="job-title">${esc(u.title)}</div><div class="job-sub">${esc(u.artist || "")}</div></div>
        <div class="trk-end"><span class="dur">${fmtDur(u.duration)}</span></div></div>`;
    }).join("");
  }

  // ---- keyboard ------------------------------------------------------------
  document.addEventListener("keydown", (e) => {
    const typing = e.target.closest?.("input:not([type=range]), textarea, select, [contenteditable]");
    if (e.key === "Escape") {
      if (!$("#sheet").hidden) closeSheet(); else if (!$("#np").hidden) closeNP(); else if (typing) e.target.blur();
      return;
    }
    if (e.key === "Enter" && e.target.matches?.("[data-track]")) { onTrackClick(e, () => libList); return; }
    if ((e.ctrlKey || e.metaKey) && ["1", "2", "3"].includes(e.key)) {
      e.preventDefault(); closeNP(); closeSheet(); showView(["get", "lib", "set"][+e.key - 1]); return;
    }
    if (typing || e.ctrlKey || e.metaKey || e.altKey) return;
    switch (e.key) {
      case " ": case "k": e.preventDefault(); toggle(); break;
      case "ArrowRight": e.preventDefault(); e.shiftKey ? next() : seekBy(5); break;
      case "ArrowLeft": e.preventDefault(); e.shiftKey ? prev() : seekBy(-5); break;
      case "ArrowUp": e.preventDefault(); audio.volume = Math.min(1, audio.volume + 0.05); break;
      case "ArrowDown": e.preventDefault(); audio.volume = Math.max(0, audio.volume - 0.05); break;
      case "/": e.preventDefault(); closeNP(); if (view !== "lib") showView("lib"); $("#libSearch").focus(); break;
      case "f": case "F": $("#np").hidden ? openNP() : closeNP(); break;
      case "s": toggleShuffle(); break;
      case "r": cycleRepeat(); toast($("#pRepeat").title); break;
    }
  });

  // ---- sheet ---------------------------------------------------------------
  let lastFocus = null;
  function openSheet(html) {
    lastFocus = document.activeElement;
    if (html !== undefined) $("#sheetBody").innerHTML = html;
    $("#scrim").hidden = false; $("#sheet").hidden = false;
    $("#sheet").focus?.();
  }
  function closeSheet() {
    if ($("#sheet").hidden) return;
    $("#scrim").hidden = true; $("#sheet").hidden = true; sheetJob = null; $("#sheetBody")._html = "";
    lastFocus?.focus?.();
  }
  $("#scrim").addEventListener("click", closeSheet);

  function openJobSheet(id) { sheetJob = id; $("#sheetBody")._html = ""; renderSheetJob(); openSheet(); }
  function renderSheetJob() {
    const j = state.jobs.find((x) => x.id === sheetJob);
    if (!j) return closeSheet();
    const { done, n } = jobProgress(j);
    const ready = plTracks(j.id);
    const html = `
      <div class="sheet-head">${art(j.thumb)}<div>
        <h2 id="sheetTitle">${esc(j.title)}</h2>
        <p>${esc(j.artist)}${j.artist ? " · " : ""}${tracksWord(n)}${done < n ? `, готово ${done}` : ""}</p></div></div>
      <div class="sheet-actions">
        ${ready.length ? `<button class="act tint" data-job-act="play">${playSvg}Слушать</button>` : ""}
        ${ready.length && isLocal ? `<button class="act" data-job-act="folder">${folderSvg}Папка</button>` : ""}
        ${done > 1 && !isLocal ? `<a class="act" href="${withT(`/api/zip/${j.id}`)}" download>Сохранить всё (ZIP)</a>` : ""}
        ${isActive(j) ? `<button class="act" data-job-act="cancel">Остановить</button>` : ""}
        ${["error", "cancelled"].includes(j.status) || (j.status === "done" && done < n) ? `<button class="act" data-job-act="retry">Докачать</button>` : ""}
        <button class="act" data-job-act="delete">Убрать из списка</button>
        ${done ? `<button class="act" data-job-act="delete-files">Удалить файлы</button>` : ""}
      </div>
      <div class="glass group tracks">${j.tracks.map((t, i) => t.status === "done" ? trackRow(ready.find((r) => r.id === t.id) || t, i) : `
        <div class="trk"><span class="num">${i + 1}</span><span class="cover">${art(t.thumb)}</span><div class="job-meta"><div class="job-title">${esc(t.title)}</div>
        <div class="job-sub ${t.status === "error" ? "err" : ""}">${
          { queued: "В очереди", downloading: `Загрузка ${Math.round((t.progress || 0) * 100)}%`, converting: "Конвертация…",
            error: t.error || "Ошибка", cancelled: "Остановлено" }[t.status] || ""}</div></div>
        <span class="album only-wide"></span><div class="trk-end"><span class="dur">${fmtDur(t.duration)}</span></div></div>`).join("")}</div>`;
    const body = $("#sheetBody");
    if (body._html !== html) { body.innerHTML = html; body._html = html; }
  }
  $("#sheetBody").addEventListener("click", async (e) => {
    const b = e.target.closest("[data-job-act]"); if (!b || !sheetJob) return;
    let act = b.dataset.jobAct, body = {};
    if (act === "play") { playList(plTracks(sheetJob)); return; }
    if (act === "folder") { openFolder({ job: sheetJob }); return; }
    if (act === "delete-files") {
      if (!confirm("Удалить скачанные файлы с компьютера?")) return;
      act = "delete"; body = { files: true };
    }
    try {
      await api(`/api/jobs/${sheetJob}/${act}`, body);
      if (act === "delete") { closeSheet(); toast(body.files ? "Файлы удалены" : "Убрано из списка"); }
      refresh();
    } catch (err) { toast(err.message); }
  });

  async function openPair() {
    try {
      const { urls, qr } = await api("/api/pair");
      openSheet(`
        <h2 id="sheetTitle">Подключить iPhone</h2>
        ${!urls.length ? `<p class="steps">Не удалось определить адрес в сети. Проверьте, что компьютер подключён к Wi-Fi.</p>` : `
          ${qr ? `<div class="qr">${qr}</div>` : ""}
          <p class="pair-url">${esc(urls[0])}</p>
          <ol class="steps">
            <li>В приложении Glasswave на iPhone: «Настройки» → «Сканировать QR-код».</li>
            <li>Телефон должен быть в той же Wi-Fi сети, что и компьютер.</li>
            <li>Нет приложения? Откройте ссылку в Safari: можно скачивать и слушать прямо там.</li>
          </ol>`}
        ${!isLocal ? `<p class="group-note">Это устройство уже подключено.</p>` : ""}
        <div class="sheet-actions" style="margin-top:16px">${urls.length ? `<button class="act" id="copyPair">Скопировать ссылку</button>` : ""}<button class="act tint" id="closeSheet">Готово</button></div>`);
      $("#closeSheet").onclick = closeSheet;
      const cp = $("#copyPair");
      if (cp) cp.onclick = () => navigator.clipboard?.writeText(urls[0]).then(() => toast("Ссылка скопирована"), () => toast("Скопируйте ссылку вручную"));
    } catch (err) { toast(err.message); }
  }
  for (const id of ["#pairBtn", "#pairBtn2", "#pairBtn3"]) $(id).addEventListener("click", openPair);

  // ---- settings ------------------------------------------------------------
  function renderSettings() {
    const s = state.settings;
    const sel = $("#setFormat");
    if (!sel.options.length) sel.innerHTML = Object.entries(s.formats).map(([k, v]) => `<option value="${k}">${esc(v)}</option>`).join("");
    if (document.activeElement !== sel) sel.value = s.format;
    $("#setCover").checked = s.embed_cover;
    if (document.activeElement !== $("#setParallel")) $("#setParallel").value = String(s.parallel);
    if (document.activeElement !== $("#setDir")) $("#setDir").value = s.music_dir;
    const ok = (b, yes, no) => `<span class="val" style="color:${b ? "var(--mint)" : "var(--amber)"}">${b ? yes : no}</span>`;
    const html = `
      <div class="row"><span>yt-dlp</span>${ok(s.ytdlp, esc(s.ytdlp), "не установлен")}</div>
      <div class="row"><span>ffmpeg</span>${ok(s.ffmpeg, "есть", "не установлен")}</div>
      <div class="row"><span>JavaScript для YouTube</span>${ok(s.js, esc(s.js), "нет — sudo pacman -S deno")}</div>
      ${s.version ? `<div class="row"><span>Glasswave</span><span class="val">${esc(s.version)}</span></div>` : ""}`;
    if ($("#sysInfo")._html !== html) { $("#sysInfo").innerHTML = html; $("#sysInfo")._html = html; }
  }
  async function saveSetting(patch, msg = "Сохранено") {
    try { state.settings = await api("/api/settings", patch); renderSettings(); toast(msg); } catch (err) { toast(err.message); }
  }
  $("#setFormat").addEventListener("change", (e) => { format = e.target.value; localStorage.setItem("gw-format", format); saveSetting({ format }); renderFormats(); });
  $("#setCover").addEventListener("change", (e) => saveSetting({ embed_cover: e.target.checked }));
  $("#setParallel").addEventListener("change", (e) => saveSetting({ parallel: +e.target.value }, "Применится после перезапуска"));
  $("#setDir").addEventListener("change", (e) => saveSetting({ music_dir: e.target.value }, "Папка изменена"));

  // ---- polling -------------------------------------------------------------
  let pollTimer, failed = false;
  async function refresh() {
    clearTimeout(pollTimer);
    try {
      state = await api("/api/state");
      if (failed) { failed = false; toast("Снова на связи"); }
      $("#sideStatus").classList.remove("off");
      $("#sideStatus span").textContent = "Сервер работает";
      renderFormats(); renderJobs(); renderSettings(); renderSidebar(); notifyFinished();
      if (view === "lib" && document.activeElement !== $("#libSearch")) renderLibrary();
      restoreSession();
    } catch (err) {
      if (!failed) toast(/401|доступ/i.test(err.message) ? err.message : "Нет связи с Glasswave на компьютере");
      failed = true;
      $("#sideStatus").classList.add("off");
      $("#sideStatus span").textContent = "Нет связи с сервером";
    }
    const busy = state.jobs.some(isActive);
    pollTimer = setTimeout(refresh, document.hidden ? 8000 : busy ? 900 : 4000);
  }
  document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });

  renderModes();
  showView(localStorage.getItem("gw-view") || "get");
  addEventListener("beforeunload", () => { localStorage.setItem("gw-view", view); saveSession(); });
  refresh();
})();
