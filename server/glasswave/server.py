"""Glasswave — local music downloader server.

Runs on the Linux machine, does the downloading with yt-dlp (+ffmpeg),
and serves the glass UI to the desktop window and to iPhone over Wi-Fi.
"""
from __future__ import annotations

import argparse
import html as html_lib
import json
import re
import mimetypes
import os
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import uuid
import zipfile
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from queue import Queue
from urllib.parse import parse_qs, quote, urlparse

__version__ = "1.1.2"

try:
    import yt_dlp
except ImportError:  # pragma: no cover
    yt_dlp = None


def js_runtimes() -> dict:
    """JavaScript runtimes yt-dlp may use. YouTube needs one to unlock its audio formats; yt-dlp only
    looks for deno unless told otherwise, so offer whatever is installed (deno, node, bun, quickjs)."""
    found = {}
    for name, exe in (("deno", "deno"), ("node", "node"), ("bun", "bun"), ("quickjs", "qjs")):
        path = shutil.which(exe)
        if path:
            found[name] = {"path": path}
    return found


def _ydl(opts: dict):
    """yt_dlp.YoutubeDL with the JS runtime and YouTube challenge solver (fetched from yt-dlp's GitHub
    if the yt-dlp-ejs package isn't installed) switched on."""
    base = {"js_runtimes": js_runtimes() or {"deno": {}}, "remote_components": ["ejs:github"]}
    return yt_dlp.YoutubeDL({**base, **opts})

APP = "glasswave"
WEB_DIR = Path(__file__).with_name("web")
CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / APP
DATA_DIR = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / APP
CONFIG_FILE = CONFIG_DIR / "config.json"
JOBS_FILE = DATA_DIR / "jobs.json"

FORMATS = {
    "mp3": {"codec": "mp3", "quality": "0", "label": "MP3 · 320"},
    "m4a": {"codec": "m4a", "quality": "0", "label": "AAC · M4A"},
    "opus": {"codec": "opus", "quality": "0", "label": "Opus"},
    "flac": {"codec": "flac", "quality": "0", "label": "FLAC"},
}
AUDIO_EXT = {".mp3", ".m4a", ".opus", ".flac", ".ogg", ".webm", ".wav", ".aac"}


def default_music_dir() -> Path:
    try:
        out = subprocess.run(["xdg-user-dir", "MUSIC"], capture_output=True, text=True, timeout=2)
        base = Path(out.stdout.strip()) if out.returncode == 0 and out.stdout.strip() else None
    except (OSError, subprocess.SubprocessError):
        base = None
    return (base or Path.home() / "Music") / "Glasswave"


# --------------------------------------------------------------------- config
class Config:
    def __init__(self) -> None:
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        data = {}
        if CONFIG_FILE.exists():
            try:
                data = json.loads(CONFIG_FILE.read_text())
            except json.JSONDecodeError:
                data = {}
        self.token: str = data.get("token") or secrets.token_urlsafe(18)
        self.music_dir: str = data.get("music_dir") or str(default_music_dir())
        self.format: str = data.get("format") if data.get("format") in FORMATS else "mp3"
        self.embed_cover: bool = data.get("embed_cover", True)
        self.parallel: int = int(data.get("parallel", 2))
        self.save()

    def public(self) -> dict:
        return {
            "music_dir": self.music_dir,
            "format": self.format,
            "embed_cover": self.embed_cover,
            "parallel": self.parallel,
            "formats": {k: v["label"] for k, v in FORMATS.items()},
            "spotdl": True,  # Spotify is handled natively now (song list from Spotify, audio from YouTube)
            "ffmpeg": shutil.which("ffmpeg") is not None,
            "ytdlp": yt_dlp.version.__version__ if yt_dlp else None,
            "js": next(iter(js_runtimes()), None),
            "version": __version__,
        }

    def update(self, patch: dict) -> None:
        if "music_dir" in patch and str(patch["music_dir"]).strip():
            self.music_dir = str(Path(str(patch["music_dir"])).expanduser())
        if patch.get("format") in FORMATS:
            self.format = patch["format"]
        if "embed_cover" in patch:
            self.embed_cover = bool(patch["embed_cover"])
        if "parallel" in patch:
            self.parallel = max(1, min(4, int(patch["parallel"])))
        self.save()

    def save(self) -> None:
        CONFIG_FILE.write_text(json.dumps({
            "token": self.token, "music_dir": self.music_dir, "format": self.format,
            "embed_cover": self.embed_cover, "parallel": self.parallel,
        }, indent=2))
        os.chmod(CONFIG_FILE, 0o600)


# ----------------------------------------------------------------------- jobs
class Cancelled(Exception):
    pass


def safe_name(s: str, limit: int = 120) -> str:
    bad = '<>:"/\\|?*\0'
    s = "".join("_" if c in bad or ord(c) < 32 else c for c in (s or "")).strip(" .")
    return (s or "Untitled")[:limit]


def best_thumb(info: dict) -> str | None:
    if info.get("thumbnail"):
        return info["thumbnail"]
    thumbs = info.get("thumbnails") or []
    thumbs = [t for t in thumbs if t.get("url")]
    if not thumbs:
        return None
    thumbs.sort(key=lambda t: (t.get("width") or 0) * (t.get("height") or 0))
    return thumbs[-1]["url"]


class Store:
    """Holds jobs and tracks; persisted so the library survives restarts."""

    def __init__(self, cfg: Config) -> None:
        self.cfg = cfg
        self.lock = threading.RLock()
        self.jobs: dict[str, dict] = {}
        self.cancel: set[str] = set()
        self.queue: Queue[str] = Queue()
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        if JOBS_FILE.exists():
            try:
                for job in json.loads(JOBS_FILE.read_text()):
                    if job["status"] in ("queued", "fetching", "downloading"):
                        job["status"] = "error"
                        job["error"] = "Загрузка прервалась при перезапуске. Нажмите «Повторить»."
                    for t in job["tracks"]:
                        if t["status"] in ("queued", "downloading", "converting"):
                            t["status"] = "error"
                    self.jobs[job["id"]] = job
            except (json.JSONDecodeError, KeyError):
                pass
        self._dirty = False
        threading.Thread(target=self._saver, daemon=True).start()
        self.workers: list[threading.Thread] = []
        for _ in range(max(1, cfg.parallel)):
            th = threading.Thread(target=self._worker, daemon=True)
            th.start()
            self.workers.append(th)

    # persistence -------------------------------------------------------
    def touch(self) -> None:
        self._dirty = True

    def _saver(self) -> None:
        while True:
            time.sleep(1.5)
            if self._dirty:
                self._dirty = False
                with self.lock:
                    data = json.dumps(list(self.jobs.values()), ensure_ascii=False)
                tmp = JOBS_FILE.with_suffix(".tmp")
                tmp.write_text(data)
                tmp.replace(JOBS_FILE)

    # api ---------------------------------------------------------------
    def snapshot(self) -> list[dict]:
        with self.lock:
            return sorted((json.loads(json.dumps(j)) for j in self.jobs.values()),
                          key=lambda j: j["created"], reverse=True)

    def add(self, url: str, fmt: str | None) -> dict:
        url = url.strip()
        if not url.startswith(("http://", "https://")):
            raise ValueError("Это не похоже на ссылку. Вставьте адрес, который начинается с https://")
        job = {
            "id": uuid.uuid4().hex[:12], "url": url, "format": fmt if fmt in FORMATS else self.cfg.format,
            "status": "queued", "kind": "track", "title": url, "artist": "", "thumb": None,
            "error": None, "tracks": [], "created": time.time(), "folder": None,
        }
        with self.lock:
            self.jobs[job["id"]] = job
        self.touch()
        self.queue.put(job["id"])
        return job

    def retry(self, job_id: str) -> None:
        with self.lock:
            job = self.jobs[job_id]
            job["status"], job["error"] = "queued", None
            self.cancel.discard(job_id)
        self.touch()
        self.queue.put(job_id)

    def stop(self, job_id: str) -> None:
        with self.lock:
            self.cancel.add(job_id)
            job = self.jobs.get(job_id)
            if job and job["status"] == "queued":
                job["status"] = "cancelled"
        self.touch()

    def remove(self, job_id: str, delete_files: bool) -> None:
        self.stop(job_id)
        with self.lock:
            job = self.jobs.pop(job_id, None)
        if job and delete_files:
            for t in job["tracks"]:
                if t.get("file"):
                    Path(t["file"]).unlink(missing_ok=True)
        self.touch()

    def track(self, track_id: str) -> dict | None:
        with self.lock:
            for job in self.jobs.values():
                for t in job["tracks"]:
                    if t["id"] == track_id:
                        return t
        return None

    # worker ------------------------------------------------------------
    def _worker(self) -> None:
        while True:
            job_id = self.queue.get()
            with self.lock:
                job = self.jobs.get(job_id)
                if not job or job_id in self.cancel or job["status"] != "queued":
                    continue
                job["status"] = "fetching"
            self.touch()
            try:
                host = urlparse(job["url"]).netloc.lower()
                if host.endswith("spotify.com") or host == "spotify.link":
                    self._run_spotify(job)
                else:
                    self._run_ytdlp(job)
            except Cancelled:
                with self.lock:
                    job["status"] = "cancelled"
            except Exception as e:  # noqa: BLE001 — surface any failure to the UI
                log_error(job.get("url", ""), e)
                with self.lock:
                    job["status"] = "error"
                    job["error"] = humanize_error(e)
            self.touch()

    def _check(self, job: dict) -> None:
        if job["id"] in self.cancel:
            raise Cancelled()

    def _run_ytdlp(self, job: dict) -> None:
        if yt_dlp is None:
            raise RuntimeError("Не установлен yt-dlp: sudo pacman -S yt-dlp")
        with _ydl({"quiet": True, "no_warnings": True, "extract_flat": "in_playlist",
                               "skip_download": True}) as ydl:
            info = ydl.extract_info(job["url"], download=False)
        self._check(job)

        entries = info.get("entries")
        is_list = entries is not None
        entries = [e for e in (entries or [info]) if e]
        if not entries:
            raise RuntimeError("По ссылке не нашлось ни одного трека.")

        music = Path(self.cfg.music_dir).expanduser()
        folder = music / (safe_name(info.get("title") or "Плейлист") if is_list else "Синглы")
        folder.mkdir(parents=True, exist_ok=True)

        with self.lock:
            job["kind"] = "playlist" if is_list else "track"
            job["title"] = info.get("title") or job["url"]
            job["artist"] = info.get("uploader") or info.get("channel") or info.get("artist") or ""
            job["thumb"] = best_thumb(info) or best_thumb(entries[0])
            job["folder"] = str(folder)
            if not job["tracks"]:
                for e in entries:
                    job["tracks"].append({
                        "id": uuid.uuid4().hex[:12], "job": job["id"],
                        "src": e.get("url") or e.get("webpage_url") or job["url"],
                        "title": e.get("title") or "Трек", "artist": e.get("uploader") or e.get("channel") or "",
                        "thumb": best_thumb(e), "duration": e.get("duration"),
                        "status": "queued", "progress": 0.0, "file": None, "size": None,
                    })
            job["status"] = "downloading"
        self.touch()
        self._download_tracks(job, folder, single_info=None if is_list else info)

    def _download_tracks(self, job: dict, folder: Path, single_info: dict | None) -> None:
        failed = 0
        for t in job["tracks"]:
            if t["status"] == "done" and t.get("file") and Path(t["file"]).exists():
                continue
            self._check(job)
            try:
                self._download_one(job, t, folder, single_info=single_info)
            except Cancelled:
                with self.lock:
                    t["status"] = "cancelled"
                raise
            except Exception as e:  # noqa: BLE001
                failed += 1
                log_error(f'{t.get("artist", "")} - {t.get("title", "")}', e)
                with self.lock:
                    t["status"], t["error"] = "error", humanize_error(e)
            self.touch()

        with self.lock:
            if failed and failed == len(job["tracks"]):
                job["status"] = "error"
                job["error"] = job["tracks"][0].get("error") or "Не удалось скачать треки."
            else:
                job["status"] = "done"
                job["error"] = f"Не скачано: {failed} из {len(job['tracks'])}" if failed else None

    def _download_one(self, job: dict, t: dict, folder: Path, single_info: dict | None) -> None:
        fmt = FORMATS[job["format"]]

        def hook(d: dict) -> None:
            self._check(job)
            with self.lock:
                if d["status"] == "downloading":
                    total = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
                    t["status"] = "downloading"
                    t["progress"] = round(min(0.97, d.get("downloaded_bytes", 0) / total), 3) if total else t["progress"]
                    t["speed"] = d.get("speed")
                elif d["status"] == "finished":
                    t["status"], t["progress"] = "converting", 0.98
            self._dirty = True

        def pp_hook(d: dict) -> None:
            if d["status"] == "started":
                with self.lock:
                    t["status"] = "converting"

        pps = [
            {"key": "FFmpegExtractAudio", "preferredcodec": fmt["codec"], "preferredquality": fmt["quality"]},
            {"key": "FFmpegMetadata", "add_metadata": True},
        ]
        opts = {
            "quiet": True, "no_warnings": True, "noprogress": True, "noplaylist": True,
            "format": "bestaudio[ext=m4a]/bestaudio/best",
            "outtmpl": str(folder / (t["name"].replace("%", "%%") + ".%(ext)s" if t.get("name")
                                     else "%(artist,creator,uploader&{} - |)s%(track,title)s.%(ext)s")),
            "restrictfilenames": False, "windowsfilenames": True,
            "progress_hooks": [hook], "postprocessor_hooks": [pp_hook],
            "postprocessors": pps, "writethumbnail": False,
            "overwrites": False, "continuedl": True,
        }
        if self.cfg.embed_cover and fmt["codec"] in ("mp3", "flac", "m4a", "opus"):
            opts["writethumbnail"] = True
            pps.append({"key": "FFmpegThumbnailsConvertor", "format": "jpg", "when": "before_dl"})
            pps.append({"key": "EmbedThumbnail", "already_have_thumbnail": False})

        with self.lock:
            t["status"], t["progress"], t["error"] = "downloading", 0.0, None
        tags = None
        sources = [(t["src"], t.get("source"))]
        if t.get("query"):  # a Spotify song: find the same recording, keep Spotify's tags and cover
            if not t.get("matched"):
                sources = find_sources(t["title"], t["artist"], t.get("duration"), t["query"])
                if not sources:
                    raise RuntimeError("Не нашёл эту песню ни на Bandcamp, ни на SoundCloud, ни на YouTube Music.")
            tags = {"title": t["title"], "track": t["title"], "artist": t["artist"], "creator": t["artist"],
                    "album": t.get("album"), "track_number": t.get("track_number")}
            if t.get("thumb"):
                tags["thumbnails"] = [{"url": t["thumb"], "id": "spotify", "preference": 100}]
                tags["thumbnail"] = t["thumb"]
            tags = {k: v for k, v in tags.items() if v}

        path, info, last_error = None, {}, None
        for src, label in sources:
            self._check(job)
            try:
                real = src
                if label == "Bandcamp" and "/track/" in src:  # the stream link expires: read it fresh
                    real = bandcamp_track(src)["stream"] or src
                info, path = self._download_from(opts, pps, real, tags)
            except Cancelled:
                raise
            except Exception as e:  # noqa: BLE001 — try the next source
                last_error = e
                continue
            # a Spotify song must have Spotify's length: catches 30-second previews and other versions
            got = media_duration(path) if t.get("query") and t.get("duration") else None
            if got and abs(got - t["duration"]) > 6:
                Path(path).unlink(missing_ok=True)
                last_error = RuntimeError(f"Нашлась только другая версия песни ({int(got)} с вместо {int(t['duration'])} с).")
                path = None
                continue
            with self.lock:
                t["src"], t["source"] = src, label
                if t.get("query"):
                    t["matched"] = True
            break
        if not path:
            raise last_error or RuntimeError("Не удалось скачать песню.")
        with self.lock:
            t.update({"status": "done", "progress": 1.0, "file": path, "size": Path(path).stat().st_size, "speed": None})
            if not t.get("name"):  # Spotify tracks keep Spotify's names and cover
                t.update({
                    "title": info.get("track") or info.get("title") or t["title"],
                    "artist": info.get("artist") or info.get("creator") or info.get("uploader") or t["artist"],
                    "album": info.get("album"), "duration": info.get("duration") or t["duration"],
                    "thumb": best_thumb(info) or t["thumb"],
                })
            if single_info is not None:
                job["title"], job["artist"] = t["title"], t["artist"]

    def _download_from(self, opts: dict, pps: list, src: str, tags: dict | None) -> tuple[dict, str]:
        opts = dict(opts)
        try:
            info = self._ydl_download(opts, src, tags)
        except Exception as e:  # noqa: BLE001
            # cover embedding needs mutagen/AtomicParsley for some formats — retry without it
            if opts["writethumbnail"] and "thumbnail" in str(e).lower():
                opts["writethumbnail"] = False
                opts["postprocessors"] = pps[:2]
                info = self._ydl_download(opts, src, tags)
            else:
                raise
        if info.get("entries"):  # search results and some extractors wrap the single track
            info = next((e for e in info["entries"] if e), info)
        path = None
        for rd in info.get("requested_downloads") or []:
            path = rd.get("filepath") or path
        if not path or not Path(path).exists():
            raise RuntimeError("Файл не появился после конвертации — проверьте, что установлен ffmpeg.")
        return info, path

    @staticmethod
    def _ydl_download(opts: dict, url: str, tags: dict | None = None) -> dict:
        with _ydl(opts) as ydl:
            if tags:
                ydl.add_post_processor(_TagsPP(tags), when="pre_process")
            return ydl.extract_info(url, download=True)

    def _run_spotify(self, job: dict) -> None:
        """Spotify audio is DRM-protected: read the song list from Spotify, download each song from YouTube."""
        if yt_dlp is None:
            raise RuntimeError("Не установлен yt-dlp: sudo pacman -S yt-dlp")
        sp = spotify_tracks(job["url"])
        self._check(job)
        if not sp["items"]:
            raise RuntimeError("Spotify не отдал список песен. Проверьте, что плейлист открытый.")
        music = Path(self.cfg.music_dir).expanduser()
        folder = music / (safe_name(sp["title"]) if sp["is_list"] else "Синглы")
        folder.mkdir(parents=True, exist_ok=True)
        with self.lock:
            job.update(kind="playlist" if sp["is_list"] else "track", title=sp["title"],
                       artist=sp["artist"] or "Spotify", thumb=sp["image"], folder=str(folder))
            if not job["tracks"]:
                for n, it in enumerate(sp["items"], 1):
                    query = f'{it["artist"]} - {it["title"]}'
                    job["tracks"].append({
                        "id": uuid.uuid4().hex[:12], "job": job["id"], "src": f"ytsearch1:{query} audio",
                        "query": f'{it["artist"].split(",")[0]} {it["title"]}',  # matched on YouTube Music at download
                        "name": safe_name(query), "title": it["title"], "artist": it["artist"],
                        "album": sp["title"] if sp["kind"] == "album" else it.get("album"),
                        "track_number": n if sp["kind"] == "album" else None,
                        "thumb": it.get("image") or sp["image"], "duration": it["duration"],
                        "status": "queued", "progress": 0.0, "file": None, "size": None,
                    })
            job["status"] = "downloading"
        self.touch()
        self._download_tracks(job, folder, single_info=None)


SPOTIFY_RE = re.compile(r"open\.spotify\.com/(?:intl-[a-z]{2}(?:-[A-Za-z]{2})?/)?(?:embed/)?"
                        r"(track|album|playlist|artist)/([A-Za-z0-9]{10,})")


def _http_get(url: str) -> tuple[str, str]:
    req = urllib.request.Request(url, headers={
        "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131 Safari/537.36",
        "Accept-Language": "ru,en;q=0.8"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read().decode("utf-8", "replace"), r.geturl()


def _walk(node, key):
    if isinstance(node, dict):
        for k, v in node.items():
            if k == key:
                yield v
            yield from _walk(v, key)
    elif isinstance(node, list):
        for v in node:
            yield from _walk(v, key)


if yt_dlp is not None:
    class _TagsPP(yt_dlp.postprocessor.PostProcessor):
        """Replaces the video's title/artist/cover with Spotify's before the file is written and tagged."""

        def __init__(self, tags: dict):
            super().__init__(None)
            self.tags = tags

        def run(self, info):
            info.update(self.tags)
            return [], info


UNWANTED = ("live", "cover", "karaoke", "instrumental", "remix", "sped up", "speed up", "slowed", "nightcore", "8d",
            "reverb", "bass boosted", "acoustic", "piano version", "лайв", "кавер", "минус", "ремикс")


def _norm(s: str) -> str:
    return " ".join(re.findall(r"\w+", (s or "").lower()))


def score_match(c: dict, duration: float | None, title: str, artist: str) -> float:
    """How likely a search result is the same recording Spotify plays (same rules as the iPhone app)."""
    s = 0.0
    if duration:
        d = c.get("duration")
        if d:
            diff = abs(d - duration)
            s += 50 if diff <= 2 else 35 if diff <= 5 else 15 if diff <= 10 else -10 if diff <= 30 else -50
        else:
            s -= 5
    if c.get("music"):
        s += 15
    name = f' {_norm(c.get("title", ""))} '
    wanted = f" {_norm(title)} "
    s -= 40 * sum(1 for w in UNWANTED if f" {w} " in name and f" {w} " not in wanted)
    core = _norm(re.split(r" \(| - ", title or "")[0])
    if core and core in name:
        s += 20
    channel = c.get("channel") or ""
    if channel.endswith(" - Topic"):
        s += 10
    first = _norm((artist or "").split(",")[0])
    if first and (first in _norm(channel) or first in name):
        s += 10
    return s


def match_youtube(query: str, duration: float | None, title: str, artist: str) -> list[str]:
    """YouTube Music "songs" (official audio) first, regular videos as a fallback; checked by duration and title."""
    found: dict[str, dict] = {}
    searches = [(f"https://music.youtube.com/search?q={quote(query)}#songs", True), (f"ytsearch8:{query}", False)]
    with _ydl({"quiet": True, "no_warnings": True, "extract_flat": "in_playlist",
                           "playlistend": 8, "skip_download": True}) as ydl:
        for url, music in searches:
            try:
                res = ydl.extract_info(url, download=False) or {}
            except Exception:  # noqa: BLE001
                continue
            for e in (res.get("entries") or [])[:8]:
                vid = e.get("id")
                if not vid or vid in found:
                    continue
                found[vid] = {"url": f"https://www.youtube.com/watch?v={vid}", "title": e.get("title") or "",
                              "channel": e.get("channel") or e.get("uploader") or "",
                              "duration": e.get("duration"), "music": music}
    ranked = sorted(found.values(), key=lambda c: -score_match(c, duration, title, artist))
    return [c["url"] for c in ranked[:3]]


STRICT_UNWANTED = UNWANTED + ("edit", "extended")


def _core(title: str) -> str:
    return _norm(re.split(r" \(| \[| - | – | feat\.| ft\.", title or "", maxsplit=1, flags=re.I)[0])


def is_same_song(title: str, artist: str, duration: float | None,
                 c_title: str, c_artist: str, c_duration: float | None) -> bool:
    """Strict check for Bandcamp/SoundCloud results: same length (±3 s), same artist, same title, no other version."""
    if not duration or not c_duration or abs(c_duration - duration) > 3:
        return False
    wanted_artists = [_norm(a) for a in re.split(r"[,&]", artist or "") if _norm(a)]
    have = _norm(c_artist)
    if not have or not any(a in have or have in a for a in wanted_artists):
        return False
    name = c_title or ""
    head, sep, tail = name.partition(" - ")  # SoundCloud: "Artist - Song"
    if sep and any(a in _norm(head) for a in wanted_artists):
        name = tail
    want = _core(title)
    if not want or not (_core(name) == want or _norm(name) == want or _norm(name).startswith(want + " ")):
        return False
    padded, wanted = f" {_norm(name)} ", f" {_norm(title)} "
    return not any(f" {w} " in padded and f" {w} " not in wanted for w in STRICT_UNWANTED)


def _bandcamp_search(query: str) -> list[tuple[str, str]]:
    """Track results: the site's own search-box API first, the search page as a fallback."""
    try:
        req = urllib.request.Request(
            "https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic",
            data=json.dumps({"search_text": query, "search_filter": "t", "full_page": False, "fan_id": None}).encode(),
            headers={"Content-Type": "application/json", "Origin": "https://bandcamp.com", "Referer": "https://bandcamp.com/",
                     "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131 Safari/537.36"})
        with urllib.request.urlopen(req, timeout=20) as r:
            results = (json.load(r).get("auto") or {}).get("results") or []
        found = []
        for it in results:
            path = it.get("item_url_path") or ""
            if it.get("type") == "t" and path:
                found.append((path if path.startswith("http") else (it.get("item_url_root") or "") + path, it.get("name") or ""))
        if found:
            return found
    except Exception:  # noqa: BLE001 — fall back to the search page
        pass
    html, _ = _http_get("https://bandcamp.com/search?" + urllib.parse.urlencode({"q": query, "item_type": "t"}))
    out = []
    for block in html.split('class="searchresult')[1:]:
        head = re.search(r'class="heading">\s*<a[^>]*>([\s\S]*?)</a>', block)
        link = re.search(r'class="itemurl">\s*<a[^>]*>([^<]+)</a>', block) or \
            re.search(r'class="heading">\s*<a href="([^"?]+)', block)
        if link and "/track/" in link.group(1):
            out.append((html_lib.unescape(link.group(1)).strip(), html_lib.unescape(head.group(1) if head else "").strip()))
    return out


def bandcamp_track(url: str) -> dict:
    """Title, artist, length and the free 128 kbps MP3 stream from a Bandcamp track page (its data-tralbum)."""
    page, _ = _http_get(url)
    m = re.search(r'data-tralbum="([^"]+)"', page)
    if not m:
        raise RuntimeError("Bandcamp не отдал данные трека.")
    data = json.loads(html_lib.unescape(m.group(1)))
    info = (data.get("trackinfo") or [{}])[0]
    return {"title": info.get("title") or (data.get("current") or {}).get("title") or "",
            "artist": info.get("artist") or data.get("artist") or "",
            "duration": info.get("duration"), "stream": (info.get("file") or {}).get("mp3-128")}


def find_sources(title: str, artist: str, duration: float | None, query: str) -> list[tuple[str, str]]:
    """Where to download a Spotify song from, best first: Bandcamp, SoundCloud, then YouTube Music."""
    sources: list[tuple[str, str]] = []
    first = (artist or "").split(",")[0].strip()
    want = _core(title)
    try:
        for url, heading in _bandcamp_search(f"{first} {title}")[:6]:
            if want and want not in _norm(heading):
                continue
            bc = bandcamp_track(url)
            if bc["stream"] and is_same_song(title, artist, duration, bc["title"], bc["artist"], bc["duration"]):
                sources.append((url, "Bandcamp"))
                break
    except Exception:  # noqa: BLE001 — Bandcamp is optional
        pass
    try:
        with _ydl({"quiet": True, "no_warnings": True, "extract_flat": "in_playlist",
                               "skip_download": True}) as ydl:
            res = ydl.extract_info(f"scsearch10:{first} {title}", download=False) or {}
        for e in res.get("entries") or []:
            if not e:
                continue
            names = [n for n in (e.get("artist"), e.get("uploader")) if n]
            if any(is_same_song(title, artist, duration, e.get("title") or "", n, e.get("duration")) for n in names):
                sources.append((e.get("webpage_url") or e.get("url"), "SoundCloud"))
                if len([s for s in sources if s[1] == "SoundCloud"]) >= 2:
                    break
    except Exception:  # noqa: BLE001 — SoundCloud is optional
        pass
    try:
        sources += [(u, "YouTube Music") for u in match_youtube(query, duration, title, artist)]
    except Exception:  # noqa: BLE001
        pass
    return sources


def media_duration(path: str) -> float | None:
    if not shutil.which("ffprobe"):
        return None
    try:
        out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                             capture_output=True, text=True, timeout=30).stdout.strip()
        return float(out) if out else None
    except (ValueError, subprocess.SubprocessError, OSError):
        return None


def spotify_tracks(url: str) -> dict:
    m = SPOTIFY_RE.search(url)
    if not m:  # spotify.link short link
        body, final = _http_get(url)
        m = SPOTIFY_RE.search(final) or SPOTIFY_RE.search(body)
    if not m:
        raise RuntimeError("Это ссылка Spotify, но не на песню, альбом или плейлист.")
    kind, sid = m.group(1), m.group(2)
    html, _ = _http_get(f"https://open.spotify.com/embed/{kind}/{sid}")
    mm = re.search(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', html, re.S)
    if not mm:
        raise RuntimeError("Spotify не отдал список песен. Проверьте, что плейлист открытый.")
    entity = next(_walk(json.loads(mm.group(1)), "entity"), None) or {}

    images = []
    for key in ("visualIdentity", "coverArt", "images"):
        for group in list(_walk(entity.get(key, {}), "image")) + list(_walk(entity.get(key, {}), "sources")) + \
                [entity.get(key) if isinstance(entity.get(key), list) else []]:
            for img in group if isinstance(group, list) else []:
                if isinstance(img, dict) and img.get("url"):
                    images.append((img.get("maxWidth") or img.get("width") or 0, img["url"]))
    image = max(images)[1] if images else None

    def clean(x):
        return (x or "").replace("\u00a0", " ").strip()

    if entity.get("trackList"):
        items = [{"title": t.get("title", ""), "artist": clean(t.get("subtitle")),
                  "duration": (t.get("duration") or 0) / 1000 or None}
                 for t in entity["trackList"] if t.get("title")]
        return {"kind": kind, "is_list": True, "title": entity.get("name") or entity.get("title") or "Spotify",
                "artist": clean(entity.get("subtitle")), "image": image, "items": items}
    title = entity.get("name") or entity.get("title") or ""
    artists = ", ".join(a.get("name", "") for a in entity.get("artists") or []) or clean(entity.get("subtitle"))
    items = [{"title": title, "artist": artists, "duration": (entity.get("duration") or 0) / 1000 or None}] if title else []
    return {"kind": kind, "is_list": False, "title": title, "artist": artists, "image": image, "items": items}


def log_error(what: str, e: Exception) -> None:
    """Raw error to the journal (journalctl --user -u glasswave), the UI shows the friendly one."""
    print(f"error: {what}: {e.__class__.__name__}: {e}", file=sys.stderr, flush=True)


def humanize_error(e: Exception) -> str:
    msg = str(e).replace("ERROR: ", "").strip()
    low = msg.lower()
    if "unsupported url" in low:
        return "Этот сайт не поддерживается. Подойдут YouTube, YouTube Music, SoundCloud, Bandcamp и др."
    if "drm" in low:
        return "Трек защищён DRM — его нельзя скачать."
    if "private" in low:
        return "Это приватное видео или плейлист — откройте к нему доступ по ссылке."
    if not js_runtimes() and ("javascript" in low or "js runtime" in low or "challenge" in low
                              or "requested format is not available" in low or "only images are available" in low):
        return "YouTube не отдаёт звук без JavaScript-движка. Установите его: sudo pacman -S deno"
    if "ffmpeg" in low and "not found" in low:
        return "Не найден ffmpeg: sudo pacman -S ffmpeg"
    if "unable to connect to proxy" in low or "connection" in low and ("refused" in low or "failed" in low) \
            or "name or service not known" in low or "nodename nor servname" in low \
            or "temporary failure in name resolution" in low or "timed out" in low:
        return "Нет доступа к сайту. Проверьте интернет на компьютере (или VPN) и попробуйте снова."
    if "sign in to confirm" in low or "login required" in low or "sign in" in low:
        return "Сайт просит войти в аккаунт. Попробуйте другую ссылку или обновите yt-dlp."
    return msg[:300] or e.__class__.__name__


# ----------------------------------------------------------------------- http
def lan_addresses() -> list[str]:
    ips = set()
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ips.add(s.getsockname()[0])
        s.close()
    except OSError:
        pass
    try:
        out = subprocess.run(["hostname", "-I"], capture_output=True, text=True, timeout=2)
        ips.update(x for x in out.stdout.split() if "." in x)
    except (OSError, subprocess.SubprocessError):
        pass
    return sorted(i for i in ips if not i.startswith("127."))


def qr_svg(text: str) -> str | None:
    exe = shutil.which("qrencode")
    if not exe:
        return None
    try:
        out = subprocess.run([exe, "-t", "SVG", "-m", "1", "--rle", "-o", "-", text],
                             capture_output=True, text=True, timeout=3)
        return out.stdout if out.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        return None


def make_handler(cfg: Config, store: Store, port: int):
    class Handler(BaseHTTPRequestHandler):
        server_version = "Glasswave/1.0"

        def log_message(self, fmt, *args):  # quieter logs
            if os.environ.get("GLASSWAVE_DEBUG"):
                super().log_message(fmt, *args)

        # helpers -------------------------------------------------------
        @property
        def local(self) -> bool:
            return self.client_address[0] in ("127.0.0.1", "::1", "::ffff:127.0.0.1")

        def authed(self, qs: dict) -> bool:
            tok = self.headers.get("X-Token") or (qs.get("t") or [""])[0]
            return self.local or secrets.compare_digest(tok, cfg.token)

        def send_json(self, data, code=200) -> None:
            body = json.dumps(data, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def fail(self, code: int, msg: str) -> None:
            self.send_json({"error": msg}, code)

        def body(self) -> dict:
            n = int(self.headers.get("Content-Length") or 0)
            if not n:
                return {}
            return json.loads(self.rfile.read(min(n, 1 << 20)) or b"{}")

        def send_file(self, path: Path, name: str | None = None, attach=False) -> None:
            ctype = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
            size = path.stat().st_size
            rng = self.headers.get("Range")
            start, end = 0, size - 1
            if rng and rng.startswith("bytes="):
                a, _, b = rng[6:].partition("-")
                start = int(a) if a else max(0, size - int(b))
                end = int(b) if a and b else size - 1
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            else:
                self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(end - start + 1))
            if attach:
                fname = name or path.name
                ascii_name = fname.encode("ascii", "ignore").decode() or "track"
                self.send_header("Content-Disposition",
                                 f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{quote(fname)}")
            self.end_headers()
            with path.open("rb") as f:
                f.seek(start)
                left = end - start + 1
                while left > 0:
                    chunk = f.read(min(65536, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)

        # routing -------------------------------------------------------
        def do_GET(self):
            u = urlparse(self.path)
            qs = parse_qs(u.query)
            p = u.path
            if not p.startswith("/api/"):
                return self.static(p)
            if not self.authed(qs):
                return self.fail(401, "Нужен код доступа. Откройте ссылку из окна Glasswave на компьютере.")
            if p == "/api/state":
                return self.send_json({"jobs": store.snapshot(), "settings": cfg.public()})
            if p == "/api/pair":
                urls = [f"http://{ip}:{port}/?t={cfg.token}" for ip in lan_addresses()]
                return self.send_json({"urls": urls, "qr": qr_svg(urls[0]) if urls else None})
            if p.startswith("/api/file/"):
                t = store.track(p.rsplit("/", 1)[-1])
                if not t or not t.get("file") or not Path(t["file"]).exists():
                    return self.fail(404, "Файл не найден — возможно, его удалили с диска.")
                return self.send_file(Path(t["file"]), attach="dl" in qs)
            if p.startswith("/api/zip/"):
                return self.send_zip(p.rsplit("/", 1)[-1])
            return self.fail(404, "Нет такого адреса")

        def do_POST(self):
            u = urlparse(self.path)
            if not self.authed(parse_qs(u.query)):
                return self.fail(401, "Нужен код доступа.")
            try:
                data = self.body()
            except json.JSONDecodeError:
                return self.fail(400, "Некорректный запрос")
            p = u.path
            try:
                if p == "/api/jobs":
                    urls = [x for x in str(data.get("url", "")).split() if x]
                    if not urls:
                        return self.fail(400, "Вставьте ссылку на трек или плейлист.")
                    jobs = [store.add(x, data.get("format")) for x in urls]
                    return self.send_json({"jobs": jobs}, 201)
                if p == "/api/settings":
                    cfg.update(data)
                    return self.send_json(cfg.public())
                if p == "/api/open":  # show a folder in the file manager (desktop window only)
                    if not self.local:
                        return self.fail(403, "Открыть папку можно только на компьютере.")
                    target = Path(cfg.music_dir)
                    t = store.track(str(data.get("track", "")))
                    job = store.jobs.get(str(data.get("job", "")))
                    if t and t.get("file"):
                        target = Path(t["file"]).parent
                    elif job and job.get("folder"):
                        target = Path(job["folder"])
                    target.mkdir(parents=True, exist_ok=True)
                    opener = shutil.which("xdg-open") or shutil.which("open")
                    if not opener:
                        return self.fail(500, "Не найден xdg-open.")
                    subprocess.Popen([opener, str(target)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                     start_new_session=True)
                    return self.send_json({"ok": True, "path": str(target)})
                parts = p.strip("/").split("/")  # api/jobs/<id>/<action>
                if len(parts) == 4 and parts[1] == "jobs":
                    jid, action = parts[2], parts[3]
                    if jid not in store.jobs:
                        return self.fail(404, "Загрузка не найдена")
                    if action == "cancel":
                        store.stop(jid)
                    elif action == "retry":
                        store.retry(jid)
                    elif action == "delete":
                        store.remove(jid, bool(data.get("files")))
                    else:
                        return self.fail(404, "Неизвестное действие")
                    return self.send_json({"ok": True})
            except ValueError as e:
                return self.fail(400, str(e))
            return self.fail(404, "Нет такого адреса")

        def send_zip(self, job_id: str) -> None:
            job = store.jobs.get(job_id)
            files = [Path(t["file"]) for t in (job or {}).get("tracks", [])
                     if t.get("file") and Path(t["file"]).exists()]
            if not files:
                return self.fail(404, "В этом плейлисте пока нет скачанных треков.")
            with tempfile.NamedTemporaryFile(suffix=".zip", delete=False) as tmp:
                with zipfile.ZipFile(tmp, "w", zipfile.ZIP_STORED) as z:
                    for f in files:
                        z.write(f, f.name)
            try:
                self.send_file(Path(tmp.name), name=f"{safe_name(job['title'])}.zip", attach=True)
            finally:
                os.unlink(tmp.name)

        def static(self, p: str) -> None:
            if p in ("", "/"):
                p = "/index.html"
            target = (WEB_DIR / p.lstrip("/")).resolve()
            if WEB_DIR.resolve() not in target.parents or not target.is_file():
                target = WEB_DIR / "index.html"
            ctype = mimetypes.guess_type(target.name)[0] or "application/octet-stream"
            if target.suffix == ".webmanifest":
                ctype = "application/manifest+json"
            data = target.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", ctype + ("; charset=utf-8" if ctype.startswith("text") else ""))
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(data)

    return Handler


def main() -> None:
    ap = argparse.ArgumentParser(prog="glasswave-server", description="Glasswave music downloader server")
    ap.add_argument("--host", default=os.environ.get("GLASSWAVE_HOST", "0.0.0.0"),
                    help="адрес; 127.0.0.1 — только этот компьютер, без доступа с iPhone")
    ap.add_argument("--port", type=int, default=int(os.environ.get("GLASSWAVE_PORT", 8765)))
    ap.add_argument("--print-pair", action="store_true", help="показать ссылку для iPhone и выйти")
    args = ap.parse_args()

    cfg = Config()
    if args.print_pair:
        for ip in lan_addresses():
            url = f"http://{ip}:{args.port}/?t={cfg.token}"
            print(url)
            if shutil.which("qrencode"):
                subprocess.run(["qrencode", "-t", "ansiutf8", url])
        return

    store = Store(cfg)
    srv = ThreadingHTTPServer((args.host, args.port), make_handler(cfg, store, args.port))
    srv.daemon_threads = True
    print(f"Glasswave: http://127.0.0.1:{args.port}")
    for ip in lan_addresses():
        print(f"  iPhone:  http://{ip}:{args.port}/?t={cfg.token}")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
