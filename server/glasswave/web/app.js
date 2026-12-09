/* Glasswave client — talks to the local server, renders the glass UI. */
(() => {
  "use strict";
  const $ = (s, r = document) => r.querySelector(s);
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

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

  // Real refraction only where backdrop-filter:url() works (desktop Chromium)
  const ua = navigator.userAgent;
  if (/Chrome\//.test(ua) && !/Mobile|Android|Edg\//.test(ua) && !matchMedia("(prefers-reduced-transparency: reduce)").matches) {
    document.documentElement.classList.add("refract");
  }

  // ---- state ---------------------------------------------------------------
  let state = { jobs: [], settings: null };
  let format = localStorage.getItem("gw-format") || null;
  let sheetJob = null;
  let playing = null;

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

  // ---- tabs with sliding lens ---------------------------------------------
  const tabs = [...document.querySelectorAll(".tab")];
  function moveLens(el, lens) {
    lens.style.left = el.offsetLeft + "px";
    lens.style.width = el.offsetWidth + "px";
  }
  function showView(name) {
    tabs.forEach((b) => {
      const on = b.dataset.view === name;
      b.classList.toggle("is-active", on);
      on ? b.setAttribute("aria-current", "page") : b.removeAttribute("aria-current");
      if (on) moveLens(b, $("#tabLens"));
    });
    document.querySelectorAll(".view").forEach((v) => v.classList.toggle("is-active", v.id === "view-" + name));
    if (name === "lib") renderLibrary();
    window.scrollTo({ top: 0 });
  }
  tabs.forEach((b) => b.addEventListener("click", () => showView(b.dataset.view)));
  addEventListener("resize", () => {
    moveLens($(".tab.is-active"), $("#tabLens"));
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

  // ---- add link --------------------------------------------------------------
  const form = $("#addForm"), input = $("#urlInput");
  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = input.value.trim();
    if (!url) { form.classList.remove("shake"); void form.offsetWidth; form.classList.add("shake"); input.focus(); return; }
    $("#goBtn").disabled = true;
    try {
      const { jobs } = await api("/api/jobs", { url, format });
      input.value = "";
      toast(jobs.length > 1 ? `Добавлено ссылок: ${jobs.length}` : "Добавлено в загрузки");
      await refresh();
    } catch (err) {
      toast(err.message);
    } finally {
      $("#goBtn").disabled = false;
    }
  });
  $("#pasteBtn").addEventListener("click", async () => {
    try {
      const text = await navigator.clipboard.readText();
      if (!text) throw 0;
      input.value = text.trim();
      form.requestSubmit();
    } catch {
      input.focus();
      toast("Удерживайте поле и выберите «Вставить»");
    }
  });

  // ---- formatting helpers ----------------------------------------------------
  const fmtDur = (s) => (s ? `${Math.floor(s / 60)}:${String(Math.round(s % 60)).padStart(2, "0")}` : "");
  const fmtSize = (b) => (b ? (b > 1e6 ? (b / 1e6).toFixed(1) + " МБ" : Math.round(b / 1e3) + " КБ") : "");
  const plural = (n, a, b, c) => { const m = n % 10, h = n % 100; return m === 1 && h !== 11 ? a : m >= 2 && m <= 4 && (h < 10 || h >= 20) ? b : c; };
  const tracksWord = (n) => `${n} ${plural(n, "трек", "трека", "треков")}`;
  const noteSvg = '<svg viewBox="0 0 24 24"><path d="M9 18V5.5l11-2V16"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="17.5" cy="16" r="2.5"/></svg>';
  const art = (src, cls = "") => src
    ? `<img class="art ${cls}" src="${esc(src)}" alt="" loading="lazy" referrerpolicy="no-referrer">`
    : `<div class="art art-ph ${cls}">${noteSvg}</div>`;
  const dlSvg = '<svg viewBox="0 0 24 24"><path d="M12 4v11"/><path d="m7.5 10.5 4.5 4.5 4.5-4.5"/><path d="M5 20h14"/></svg>';

  function jobProgress(j) {
    const n = j.tracks.length;
    if (!n) return { p: 0, done: 0, n };
    const done = j.tracks.filter((t) => t.status === "done").length;
    const p = j.tracks.reduce((a, t) => a + (t.status === "done" ? 1 : t.progress || 0), 0) / n;
    return { p, done, n };
  }

  function jobHTML(j) {
    const { p, done, n } = jobProgress(j);
    const active = ["queued", "fetching", "downloading"].includes(j.status);
    let sub = "", subCls = "", end = "";
    const ring = (val, spin) => `
      <button class="ring ${spin ? "spin" : ""}" data-act="cancel" aria-label="Остановить загрузку">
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
      end = j.kind === "playlist"
        ? `<span class="act">Открыть</span>`
        : t ? `<a class="act tint" href="${withT(`/api/file/${t.id}?dl=1`)}" download data-stop>Сохранить</a>` : "";
    } else if (j.status === "cancelled") { sub = "Остановлено"; end = `<button class="act" data-act="retry">Повторить</button>`; }
    else { sub = j.error || "Ошибка"; subCls = "err"; end = `<button class="act" data-act="retry">Повторить</button>`; }

    const artist = j.artist && j.status !== "downloading" && j.status !== "error" ? `${esc(j.artist)}` : "";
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

    const active = state.jobs.filter((j) => ["queued", "fetching", "downloading"].includes(j.status)).length;
    $("#badge").hidden = !active;
    $("#badge").textContent = active;

    const lead = state.jobs.find((j) => j.thumb);
    setAmbient(playing?.thumb || lead?.thumb);
    if (sheetJob) renderSheetJob();
  }

  $("#jobList").addEventListener("click", async (e) => {
    const row = e.target.closest(".job"); if (!row) return;
    if (e.target.closest("[data-stop]")) return;
    const act = e.target.closest("[data-act]")?.dataset.act;
    const id = row.dataset.id;
    if (act) {
      e.stopPropagation();
      try { await api(`/api/jobs/${id}/${act}`, {}); refresh(); } catch (err) { toast(err.message); }
      return;
    }
    const j = state.jobs.find((x) => x.id === id);
    if (j && j.tracks.length) openJobSheet(j.id);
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
  const allTracks = () => state.jobs.flatMap((j) => j.tracks.filter((t) => t.status === "done"));
  function trackRow(t) {
    return `<div class="trk ${playing?.id === t.id ? "playing" : ""}" data-track="${t.id}" role="button" tabindex="0">
      ${art(t.thumb)}
      <div class="job-meta"><div class="job-title">${esc(t.title)}</div><div class="job-sub">${esc(t.artist || "")}</div></div>
      <div class="trk-end"><span class="dur">${fmtDur(t.duration)}</span>
        <a class="icon-btn" href="${withT(`/api/file/${t.id}?dl=1`)}" download aria-label="Сохранить «${esc(t.title)}»" data-stop>${dlSvg}</a></div>
    </div>`;
  }
  function renderLibrary() {
    const q = $("#libSearch").value.trim().toLowerCase();
    const list = allTracks().filter((t) => !q || `${t.title} ${t.artist}`.toLowerCase().includes(q));
    $("#libList").innerHTML = list.map(trackRow).join("");
    $("#libEmpty").hidden = list.length > 0;
    $("#libEmpty h2").textContent = q && allTracks().length ? "Ничего не найдено" : "Медиатека пуста";
  }
  $("#libSearch").addEventListener("input", renderLibrary);

  function onTrackClick(e) {
    if (e.target.closest("[data-stop]")) return;
    const row = e.target.closest("[data-track]"); if (!row) return;
    const t = allTracks().find((x) => x.id === row.dataset.track);
    if (t) play(t);
  }
  $("#libList").addEventListener("click", onTrackClick);
  $("#sheetBody").addEventListener("click", onTrackClick);
  document.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && e.target.matches?.("[data-track]")) onTrackClick(e);
    if (e.key === "Escape") closeSheet();
  });

  // ---- player --------------------------------------------------------------
  const audio = $("#audio"), player = $("#player");
  function play(t) {
    if (playing?.id === t.id) { audio.paused ? audio.play() : audio.pause(); return; }
    playing = t;
    audio.src = withT(`/api/file/${t.id}`);
    audio.play().catch(() => {});
    player.hidden = false;
    $("#playerArt").src = t.thumb || "data:,";
    $("#playerTitle").textContent = t.title;
    $("#playerArtist").textContent = t.artist || "";
    setAmbient(t.thumb);
    if ("mediaSession" in navigator) {
      navigator.mediaSession.metadata = new MediaMetadata({ title: t.title, artist: t.artist || "", artwork: t.thumb ? [{ src: t.thumb }] : [] });
    }
    document.querySelectorAll("[data-track]").forEach((r) => r.classList.toggle("playing", r.dataset.track === t.id));
  }
  $("#playerToggle").addEventListener("click", () => (audio.paused ? audio.play() : audio.pause()));
  audio.addEventListener("play", () => { player.classList.remove("paused"); $("#playerToggle").ariaLabel = "Пауза"; });
  audio.addEventListener("pause", () => { player.classList.add("paused"); $("#playerToggle").ariaLabel = "Играть"; });
  audio.addEventListener("timeupdate", () => { $("#playerBar").style.width = (audio.currentTime / (audio.duration || 1)) * 100 + "%"; });
  audio.addEventListener("ended", () => {
    const list = allTracks(); const i = list.findIndex((x) => x.id === playing?.id);
    if (i >= 0 && list[i + 1]) play(list[i + 1]);
  });

  // ---- sheet ---------------------------------------------------------------
  let lastFocus = null;
  function openSheet(html) {
    lastFocus = document.activeElement;
    $("#sheetBody").innerHTML = html;
    $("#scrim").hidden = false; $("#sheet").hidden = false;
    $("#sheet").focus?.();
  }
  function closeSheet() {
    if ($("#sheet").hidden) return;
    $("#scrim").hidden = true; $("#sheet").hidden = true; sheetJob = null;
    lastFocus?.focus?.();
  }
  $("#scrim").addEventListener("click", closeSheet);

  function openJobSheet(id) { sheetJob = id; $("#sheetBody").innerHTML = ""; renderSheetJob(); openSheet($("#sheetBody").innerHTML); }
  function renderSheetJob() {
    const j = state.jobs.find((x) => x.id === sheetJob);
    if (!j) return closeSheet();
    const { done, n } = jobProgress(j);
    const html = `
      <div class="sheet-head">${art(j.thumb)}<div>
        <h2 id="sheetTitle">${esc(j.title)}</h2>
        <p>${esc(j.artist)}${j.artist ? " · " : ""}${tracksWord(n)}${done < n ? `, готово ${done}` : ""}</p></div></div>
      <div class="sheet-actions">
        ${done > 1 ? `<a class="act tint" href="${withT(`/api/zip/${j.id}`)}" download>Сохранить всё (ZIP)</a>` : ""}
        ${["queued", "fetching", "downloading"].includes(j.status) ? `<button class="act" data-job-act="cancel">Остановить</button>` : ""}
        ${["error", "cancelled"].includes(j.status) || (j.status === "done" && done < n) ? `<button class="act" data-job-act="retry">Докачать</button>` : ""}
        <button class="act" data-job-act="delete">Убрать из списка</button>
        ${done ? `<button class="act" data-job-act="delete-files">Удалить файлы</button>` : ""}
      </div>
      <div class="glass group">${j.tracks.map((t) => t.status === "done" ? trackRow(t) : `
        <div class="trk">${art(t.thumb)}<div class="job-meta"><div class="job-title">${esc(t.title)}</div>
        <div class="job-sub ${t.status === "error" ? "err" : ""}">${
          { queued: "В очереди", downloading: `Загрузка ${Math.round((t.progress || 0) * 100)}%`, converting: "Конвертация…",
            error: t.error || "Ошибка", cancelled: "Остановлено" }[t.status] || ""}</div></div>
        <div class="trk-end"><span class="dur">${fmtDur(t.duration)}</span></div></div>`).join("")}</div>`;
    const body = $("#sheetBody");
    if (body._html !== html) { body.innerHTML = html; body._html = html; }
  }
  $("#sheetBody").addEventListener("click", async (e) => {
    const b = e.target.closest("[data-job-act]"); if (!b || !sheetJob) return;
    let act = b.dataset.jobAct, body = {};
    if (act === "delete-files") {
      if (!confirm("Удалить скачанные файлы этого плейлиста с компьютера?")) return;
      act = "delete"; body = { files: true };
    }
    try {
      await api(`/api/jobs/${sheetJob}/${act}`, body);
      if (act === "delete") { closeSheet(); toast(body.files ? "Файлы удалены" : "Убрано из списка"); }
      refresh();
    } catch (err) { toast(err.message); }
  });

  async function openPair() {
    const local = ["localhost", "127.0.0.1"].includes(location.hostname);
    try {
      const { urls, qr } = await api("/api/pair");
      openSheet(`
        <h2 id="sheetTitle">Подключить iPhone</h2>
        ${!urls.length ? `<p class="steps">Не удалось определить адрес в сети. Проверьте, что компьютер подключён к Wi-Fi.</p>` : `
          ${qr ? `<div class="qr">${qr}</div>` : ""}
          <p class="pair-url">${esc(urls[0])}</p>
          <ol class="steps">
            <li>${qr ? "Наведите камеру iPhone на код" : "Откройте эту ссылку в Safari на iPhone"} — телефон должен быть в той же Wi-Fi сети.</li>
            <li>В Safari нажмите «Поделиться» → «На экран Домой».</li>
            <li>Скачанные песни сохраняются в «Файлы» кнопкой «Сохранить».</li>
          </ol>`}
        ${!local ? `<p class="group-note">Это устройство уже подключено.</p>` : ""}
        <div class="sheet-actions" style="margin-top:16px">${urls.length ? `<button class="act" id="copyPair">Скопировать ссылку</button>` : ""}<button class="act" id="closeSheet">Готово</button></div>`);
      $("#closeSheet").onclick = closeSheet;
      const cp = $("#copyPair");
      if (cp) cp.onclick = () => navigator.clipboard?.writeText(urls[0]).then(() => toast("Ссылка скопирована"), () => toast("Скопируйте ссылку вручную"));
    } catch (err) { toast(err.message); }
  }
  $("#pairBtn").addEventListener("click", openPair);
  $("#pairBtn2").addEventListener("click", openPair);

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
    $("#sysInfo").innerHTML = `
      <div class="row"><span>yt-dlp</span>${ok(s.ytdlp, esc(s.ytdlp), "не установлен")}</div>
      <div class="row"><span>ffmpeg</span>${ok(s.ffmpeg, "есть", "не установлен")}</div>
      <div class="row"><span>spotdl (Spotify)</span>${ok(s.spotdl, "есть", "не установлен")}</div>`;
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
      renderFormats(); renderJobs(); renderSettings();
      if ($("#view-lib").classList.contains("is-active") && document.activeElement !== $("#libSearch")) renderLibrary();
    } catch (err) {
      if (!failed) toast(/401|доступ/i.test(err.message) ? err.message : "Нет связи с компьютером. Проверьте, что Glasswave запущен.");
      failed = true;
    }
    const busy = state.jobs.some((j) => ["queued", "fetching", "downloading"].includes(j.status));
    pollTimer = setTimeout(refresh, document.hidden ? 8000 : busy ? 900 : 4000);
  }
  document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });

  showView("get");
  refresh();
})();
