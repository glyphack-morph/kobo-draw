// Live page: mirrors the note the tablet shows into an Excalidraw canvas,
// applying pen events as they arrive from the hub's WebSocket. While Edit
// is on, changes made here go to the hub, which passes them to the tablet.
import React from "react";
import { createRoot } from "react-dom/client";
import { Excalidraw, CaptureUpdateAction } from "@excalidraw/excalidraw";
import { readToken, replaceToken, askToken, api, download, TokenError } from "./token.js";

const $ = (id) => document.getElementById(id);

// Tablet screen size in scene units at zoom 1, as the tablet is turned now.
const TABLET = { w: 1264, h: 1680 };

// The element types this page's Excalidraw draws; it stops with an error on
// any other, such as a sticky note of a newer one.
const DRAWN_TYPES = new Set(["freedraw", "rectangle", "diamond", "ellipse", "line", "arrow", "text", "image",
  "frame", "magicframe", "embeddable", "iframe"]);

// The longest side, in pixels, of a PNG drawn from a picture the hub does
// not read, SVG for one. Excalidraw scales other pictures to this size.
const DRAWN_SIDE = 1440;

// How often a picture whose bytes Excalidraw does not hold yet is tried
// again, SEND_DELAY apart.
const PICTURE_TRIES = 20;

// How long local changes wait for more before they go to the hub, in ms.
const SEND_DELAY = 300;

// The close code the hub uses when the WebSocket's auth frame is wrong.
const POLICY_VIOLATION = 1008;

// The first wait before reconnecting, in ms. It doubles up to 5 s.
const RETRY_START = 500;

// The links that act on the shown note, hidden while no note is shown.
const NOTE_LINKS = ["edit", "dl-excalidraw", "dl-svg"];

function showNoteLinks(on) {
  for (const id of NOTE_LINKS) $(id).style.visibility = on ? "visible" : "hidden";
}

// Unsent holds the ids changed and deleted on this page that still have to
// go to the hub, the version of the hub's copy each change was made to
// (its base), and the timer that sends them.
class Unsent {
  constructor() {
    this.changed = new Set();
    this.deleted = new Set();
    this.bases = new Map();
    this.timer = 0;
  }

  // add takes ids changed and deleted on this page; baseOf gives the
  // version of the hub's copy the page held, kept from the first change
  // since the last send.
  add(changed, deleted, baseOf) {
    for (const id of [...changed, ...deleted]) {
      if (!this.bases.has(id)) this.bases.set(id, baseOf(id));
    }
    for (const id of changed) this.changed.add(id);
    for (const id of deleted) {
      this.changed.delete(id);
      this.deleted.add(id);
    }
  }

  // take returns the ids with their bases and empties the sets.
  take() {
    const out = { changed: [...this.changed], deleted: [...this.deleted], bases: new Map(this.bases) };
    this.changed.clear();
    this.deleted.clear();
    this.bases.clear();
    return out;
  }

  // later runs fn after SEND_DELAY, replacing a run that was waiting.
  later(fn) {
    clearTimeout(this.timer);
    this.timer = setTimeout(fn, SEND_DELAY);
  }

  // drop forgets everything that was waiting.
  drop() {
    clearTimeout(this.timer);
    this.take();
  }
}

// LiveScene holds the shown note's elements and pushes them into Excalidraw
// at most once per animation frame. Unchanged elements keep their object
// identity so Excalidraw reuses its cached shapes; a changed element is
// handed over as a new object with a higher version. versions holds the
// version each element had when it was last handed to or taken from
// Excalidraw, which tells a change made on this page from one that came
// from the hub. hubVersions holds the version of the hub's copy of each
// element as it last came from the hub: a change made here goes with it,
// and the hub takes the change only when its copy is still that one.
class LiveScene {
  constructor(api) {
    this.api = api;
    this.note = null;
    this.els = new Map();
    this.order = [];
    this.dirty = new Set();
    this.orderChanged = false;
    this.frame = 0;
    this.versions = new Map();
    this.hubVersions = new Map();
  }

  get id() {
    return this.note ? this.note.kobodraw.id : null;
  }

  get name() {
    return this.note ? this.note.appState.name : "";
  }

  load(note) {
    this.note = note;
    this.els.clear();
    this.versions.clear();
    this.hubVersions.clear();
    this.order = [];
    for (const el of note ? note.elements : []) this.put(el);
    this.orderChanged = true;
    this.schedule();
  }

  // put takes an element from the hub. A new one goes directly above the
  // element after, to the bottom when after is "", and on top without after
  // or when the page does not hold it.
  put(el, after) {
    this.hubVersions.set(el.id, el.version);
    if (!this.els.has(el.id)) {
      const below = after ? this.order.indexOf(after) : -1;
      if (after === "") this.order.unshift(el.id);
      else if (below >= 0) this.order.splice(below + 1, 0, el.id);
      else this.order.push(el.id);
      this.orderChanged = true;
    }
    this.els.set(el.id, el);
    this.dirty.add(el.id);
    this.schedule();
  }

  // appendPoints adds points to the stroke in place and grows its size.
  // version is the stroke's version at the hub once it took them.
  appendPoints(id, points, pressures, version) {
    const el = this.els.get(id);
    if (!el || el.type !== "freedraw") return;
    this.hubVersions.set(id, version);
    for (const p of points) el.points.push(p);
    for (const p of pressures || []) el.pressures.push(p);
    fitPoints(el);
    this.dirty.add(id);
    this.schedule();
  }

  remove(ids) {
    const drop = new Set(ids.filter((id) => this.els.has(id)));
    if (drop.size === 0) return;
    for (const id of drop) {
      this.els.delete(id);
      this.dirty.delete(id);
      this.versions.delete(id);
      this.hubVersions.delete(id);
    }
    this.order = this.order.filter((id) => !drop.has(id));
    this.orderChanged = true;
    this.schedule();
  }

  schedule() {
    if (this.frame) return;
    this.frame = requestAnimationFrame(() => this.flush());
  }

  flush() {
    this.frame = 0;
    if (this.dirty.size === 0 && !this.orderChanged) return;
    for (const id of this.dirty) {
      const el = this.els.get(id);
      if (!el) continue;
      this.els.set(id, { ...el, version: el.version + 1, versionNonce: Math.floor(Math.random() * 2 ** 31) });
    }
    this.dirty.clear();
    this.orderChanged = false;
    const elements = this.order.map((id) => this.els.get(id)).filter((el) => DRAWN_TYPES.has(el.type));
    this.api.updateScene({ elements, captureUpdate: CaptureUpdateAction.NEVER });
    for (const el of this.api.getSceneElementsIncludingDeleted()) this.versions.set(el.id, el.version);
  }

  // takeLocal reads the elements Excalidraw holds after a change and returns
  // the ones changed on this page and the ids deleted on this page. Both are
  // taken over here, so the next push to Excalidraw keeps them.
  takeLocal(elements) {
    const changed = [], deleted = [];
    for (const el of elements) {
      if (this.versions.get(el.id) === el.version) continue;
      this.versions.set(el.id, el.version);
      if (el.isDeleted) {
        if (!this.els.has(el.id)) continue;
        this.els.delete(el.id);
        this.dirty.delete(el.id);
        this.order = this.order.filter((id) => id !== el.id);
        deleted.push(el.id);
        continue;
      }
      if (!this.els.has(el.id)) this.order.push(el.id);
      this.els.set(el.id, el);
      this.dirty.delete(el.id);
      changed.push(el.id);
    }
    return { changed, deleted };
  }
}

// pngOf draws a picture into a PNG with the image element's proportions,
// DRAWN_SIDE pixels on its longest side.
async function pngOf(blob, el) {
  const url = URL.createObjectURL(blob);
  try {
    const img = new Image();
    img.src = url;
    await img.decode();
    const scale = DRAWN_SIDE / Math.max(el.width, el.height);
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(el.width * scale));
    canvas.height = Math.max(1, Math.round(el.height * scale));
    canvas.getContext("2d").drawImage(img, 0, 0, canvas.width, canvas.height);
    return await new Promise((resolve, reject) =>
      canvas.toBlob((png) => (png ? resolve(png) : reject(new Error("it cannot be drawn"))), "image/png"),
    );
  } finally {
    URL.revokeObjectURL(url);
  }
}

// fitPoints sets width and height to the bounding box of the points.
function fitPoints(el) {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const [x, y] of el.points) {
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  el.width = maxX - minX;
  el.height = maxY - minY;
}

// whenSized calls fn on the first animation frame where the canvas has a real size.
function whenSized(fn) {
  const box = $("canvas");
  if (box.clientWidth > 0 && box.clientHeight > 0) {
    requestAnimationFrame(fn);
    return;
  }
  requestAnimationFrame(() => whenSized(fn));
}

// viewOf reads the tablet view from a note's appState.
function viewOf(appState) {
  if (!appState) return null;
  return { scrollX: appState.scrollX, scrollY: appState.scrollY, zoom: appState.zoom?.value };
}

// Viewer connects to the hub, keeps the follow and pin state, and updates
// the scene and the bar.
class Viewer {
  constructor(api) {
    this.api = api;
    this.scene = new LiveScene(api);
    this.notes = [];
    this.active = null;
    this.pinned = null;
    this.followView = false;
    this.edit = true;
    this.unsent = new Unsent();
    this.lastView = null;
    // Pictures handed to Excalidraw or being loaded, by file id.
    this.files = new Set();
    // Uploads of pictures placed on this page, by note and file id.
    this.uploads = new Map();
    this.ws = null;
    this.retry = RETRY_START;
    this.token = readToken();
    this.bindBar();
    this.start();
  }

  // start connects once a token is known, asking for one first if needed.
  async start() {
    if (!this.token) this.token = await askToken();
    this.connect();
    this.pollStatus();
  }

  connect() {
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    const ws = new WebSocket(`${proto}//${location.host}/ws`);
    this.ws = ws;
    // The hub sends nothing until the key is accepted, so the first message
    // is what says the connection is up.
    let accepted = false;
    ws.onopen = () => {
      ws.send(JSON.stringify({ t: "auth", token: this.token }));
      if (this.pinned) this.sendMsg({ t: "open", note: this.pinned });
    };
    ws.onmessage = (ev) => {
      if (!accepted) {
        accepted = true;
        this.retry = RETRY_START;
        this.setConn(true);
      }
      this.onMessage(ev.data);
    };
    ws.onclose = (ev) => {
      this.setConn(false);
      if (ev.code === POLICY_VIOLATION) {
        this.askAgain("The hub refused the saved key. It may have been replaced with kobodraw-hub token -new.");
        return;
      }
      setTimeout(() => this.connect(), this.retry);
      this.retry = Math.min(this.retry * 2, 5000);
    };
  }

  // askAgain drops the saved token, asks for a new one and reconnects. A
  // second call while the box is open does nothing.
  async askAgain(reason) {
    if (this.asking) return;
    this.asking = true;
    this.token = await replaceToken(reason);
    this.asking = false;
    this.retry = RETRY_START;
    this.connect();
  }

  sendMsg(msg) {
    if (this.ws && this.ws.readyState === WebSocket.OPEN) this.ws.send(JSON.stringify(msg));
  }

  watching() {
    return this.pinned || this.active;
  }

  onMessage(data) {
    let m;
    try {
      m = JSON.parse(data);
    } catch {
      return;
    }
    const handler = this.handlers[m.t];
    if (handler) handler.call(this, m);
  }

  // onNotes takes the list of notes. When the shown note is no longer in it,
  // its drawing was deleted on the Mac: the page lets go of it, and shows it
  // again when the hub sends it again.
  onNotes(m) {
    this.notes = m.notes || [];
    const id = this.scene.id;
    if (id && !this.notes.some((n) => n.id === id)) {
      this.unsent.drop();
      this.scene.load(null);
      this.showEmpty(true);
      this.renderLinks();
    }
    this.renderPicker();
    this.renderTitle();
  }

  // onTouch takes the time a note was last changed on the tablet, which the
  // list of notes shows when it opens.
  onTouch(m) {
    const n = this.notes.find((n) => n.id === m.note);
    if (n) n.updated = Math.max(n.updated, m.updated);
  }

  onActive(m) {
    this.active = m.note;
    if (!this.pinned && this.scene.id !== this.active) this.showEmpty(!this.active);
    this.renderTitle();
  }

  onNote(m) {
    const note = m.note;
    const id = note && note.kobodraw && note.kobodraw.id;
    if (!id || id !== this.watching()) return;
    const fresh = this.scene.id !== id;
    if (fresh) this.unsent.drop();
    this.scene.load(note);
    this.loadFiles(id, note.elements);
    this.showEmpty(false);
    this.renderTitle();
    this.renderLinks();
    const view = viewOf(note.appState);
    if (view && view.zoom > 0) this.lastView = view;
    if (fresh) {
      this.placeView(note);
    } else if (this.followView) {
      this.applyView(view);
    }
  }

  // placeView shows a newly opened note: the tablet's view when following the
  // view or when the note is still empty, otherwise all content at up to 100%.
  placeView(note) {
    if (this.followView || note.elements.length === 0) {
      this.applyView(viewOf(note.appState));
      return;
    }
    whenSized(() => this.api.scrollToContent(undefined, { fitToContent: true, maxZoom: 1 }));
  }

  // onLocalChange collects what was changed on this page and sends it to the
  // hub after a short quiet time, so a drag or a typed word goes as one
  // change.
  onLocalChange(elements) {
    if (!this.edit || !this.scene.id) return;
    const { changed, deleted } = this.scene.takeLocal(elements);
    if (changed.length === 0 && deleted.length === 0) return;
    this.unsent.add(changed, deleted, (id) => this.scene.hubVersions.get(id));
    this.unsent.later(() => this.sendLocal());
  }

  sendLocal() {
    const note = this.scene.id;
    const { changed, deleted, bases } = this.unsent.take();
    if (!note) return;
    if (deleted.length > 0) {
      const base = {};
      for (const id of deleted) if (bases.get(id) !== undefined) base[id] = bases.get(id);
      this.sendMsg({ t: "delete", note, ids: deleted, base });
    }
    for (const id of changed) {
      const el = this.scene.els.get(id);
      if (!el) continue;
      if (el.type === "text" && el.text === "") continue;
      if (el.type === "image") {
        this.sendImage(note, id, PICTURE_TRIES, bases.get(id));
        continue;
      }
      this.sendMsg({ t: "update", note, el, base: bases.get(id) });
    }
  }

  // sendImage sends a picture placed or changed on this page: its bytes
  // first, then the element as it is by then, so the tablet never waits
  // for bytes the hub does not hold. Excalidraw holds the bytes of a pasted
  // picture a moment after its element, so it tries again while they are
  // missing.
  async sendImage(note, id, tries, base) {
    const el = this.scene.els.get(id);
    if (!el || !el.fileId) return;
    const file = this.api.getFiles()[el.fileId];
    if (!file) {
      if (tries > 1) setTimeout(() => this.sendImage(note, id, tries - 1, base), SEND_DELAY);
      return;
    }
    try {
      await this.upload(note, el, file);
    } catch (err) {
      $("ws-text").textContent = `picture not sent: ${err.message}`;
      return;
    }
    const now = this.scene.els.get(id);
    if (now && note === this.scene.id) this.sendMsg({ t: "update", note, el: now, base });
  }

  // upload puts the bytes of a picture to the hub, once per note and
  // picture. A picture the hub does not read (415), SVG for one, goes as a
  // PNG drawn from it.
  upload(note, el, file) {
    const key = `${note}/${el.fileId}`;
    if (!this.uploads.has(key)) {
      const path = `/api/notes/${encodeURIComponent(note)}/files/${encodeURIComponent(el.fileId)}`;
      const put = (body) => api(path, { method: "PUT", body, headers: { "Content-Type": body.type } });
      const done = (async () => {
        const blob = await (await fetch(file.dataURL)).blob();
        let resp = await put(blob);
        if (resp.status === 415) resp = await put(await pngOf(blob, el));
        if (!resp.ok) throw new Error(`the hub answered ${resp.status}`);
      })();
      done.catch(() => this.uploads.delete(key));
      this.uploads.set(key, done);
    }
    return this.uploads.get(key);
  }

  onEvent(m) {
    if (m.note !== this.scene.id) return;
    switch (m.t) {
      case "begin":
      case "add":
      case "update":
        this.scene.put(m.el, m.after);
        this.loadFiles(m.note, [m.el]);
        return;
      case "pts":
        this.scene.appendPoints(m.id, m.points, m.pressures, m.version);
        return;
      case "end":
        if (this.scene.els.has(m.id)) this.scene.hubVersions.set(m.id, m.version);
        return;
      case "delete":
        this.scene.remove(m.ids || []);
        return;
    }
  }

  // loadFiles hands Excalidraw the pictures that image elements show and
  // it does not have yet. The hub serves them on /api; a picture the hub
  // does not hold yet comes with a file message later.
  loadFiles(note, elements) {
    for (const el of elements || []) {
      if (el.type === "image" && el.fileId) this.loadFile(note, el.fileId);
    }
  }

  async loadFile(note, id) {
    if (this.files.has(id)) return;
    this.files.add(id);
    try {
      const resp = await api(`/api/notes/${encodeURIComponent(note)}/files/${encodeURIComponent(id)}`);
      if (!resp.ok) throw new Error(`${resp.status}`);
      const blob = await resp.blob();
      const dataURL = await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(reader.result);
        reader.onerror = () => reject(reader.error);
        reader.readAsDataURL(blob);
      });
      this.api.addFiles([{ id, dataURL, mimeType: blob.type, created: Date.now() }]);
    } catch {
      this.files.delete(id);
    }
  }

  // onFile loads a picture the hub just received when the shown note has
  // it. Excalidraw already holds the ones this page uploaded.
  onFile(m) {
    if (m.note !== this.scene.id || this.uploads.has(`${m.note}/${m.file}`)) return;
    this.files.delete(m.file);
    if ([...this.scene.els.values()].some((el) => el.type === "image" && el.fileId === m.file)) {
      this.loadFile(m.note, m.file);
    }
  }

  onView(m) {
    if (m.note !== this.scene.id) return;
    this.lastView = m;
    if (this.followView) this.applyView(m);
  }

  // onScreen stores the tablet's screen size, which changes when it is turned.
  onScreen(m) {
    if (!(m.w > 0 && m.h > 0)) return;
    TABLET.w = m.w;
    TABLET.h = m.h;
    if (this.followView) this.applyView(this.lastView);
  }

  onRename(m) {
    if (this.scene.note && m.note === this.scene.id) this.scene.note.appState.name = m.name;
    this.renderTitle();
  }

  // applyView shows what the tablet shows: the scene rectangle visible on the
  // tablet (its screen size in pixels at its zoom, starting at -scroll) is
  // scaled to fit the page and centred, so following the tablet never shows
  // less than the tablet does.
  applyView(v) {
    if (!v || !(v.zoom > 0)) return;
    whenSized(() => {
      const box = $("canvas");
      const pageW = box.clientWidth, pageH = box.clientHeight;
      const sceneW = TABLET.w / v.zoom, sceneH = TABLET.h / v.zoom;
      const left = -v.scrollX, top = -v.scrollY;
      const zoom = Math.min(pageW / sceneW, pageH / sceneH);
      const scrollX = (pageW / zoom - sceneW) / 2 - left;
      const scrollY = (pageH / zoom - sceneH) / 2 - top;
      this.api.updateScene({
        appState: { scrollX, scrollY, zoom: { value: zoom } },
        captureUpdate: CaptureUpdateAction.NEVER,
      });
    });
  }

  follow() {
    this.pinned = null;
    this.sendMsg({ t: "follow" });
    if (!this.active) {
      this.scene.load(null);
      this.showEmpty(true);
    }
    this.renderTitle();
  }

  open(id) {
    this.pinned = id;
    this.sendMsg({ t: "open", note: id });
    this.renderTitle();
  }

  showEmpty(on) {
    $("empty").style.display = on ? "flex" : "none";
  }

  setConn(ok) {
    $("ws-dot").classList.toggle("ok", ok);
    $("ws-text").textContent = ok ? "hub connected" : "hub offline, retrying";
  }

  async pollStatus() {
    try {
      const s = await (await api("/api/status")).json();
      if (this.ws?.readyState === WebSocket.OPEN) {
        $("ws-text").textContent = s.device_connected ? "tablet connected" : "tablet offline";
      }
    } catch {
      // The WebSocket handler reports the hub as offline or the key as wrong.
    }
    setTimeout(() => this.pollStatus(), 3000);
  }

  bindBar() {
    for (const ext of ["excalidraw", "svg"]) {
      $(`dl-${ext}`).onclick = (e) => {
        e.preventDefault();
        this.save(ext);
      };
    }
    $("follow").onclick = () => this.follow();
    $("follow-view").onchange = (e) => {
      this.followView = e.target.checked;
      if (this.followView) this.applyView(this.lastView || viewOf(this.scene.note?.appState));
    };
    $("edit-on").onchange = (e) => {
      this.edit = e.target.checked;
      if (!this.edit) this.sendLocal();
      window.setEditing?.(this.edit);
    };
    $("notes-button").onclick = (e) => {
      e.stopPropagation();
      this.renderPicker();
      $("picker").classList.toggle("open");
    };
    document.addEventListener("click", () => $("picker").classList.remove("open"));
  }

  renderTitle() {
    const id = this.scene.id;
    const listed = this.notes.find((n) => n.id === id);
    $("title").textContent = id ? this.scene.name || listed?.name || id : "No note";
    $("follow").classList.toggle("on", !this.pinned);
    this.renderPicker();
  }

  renderLinks() {
    const id = this.scene.id;
    $("edit").href = `edit.html?note=${encodeURIComponent(id)}`;
    showNoteLinks(Boolean(id));
  }

  // save downloads the shown note in one format through the token.
  async save(ext) {
    const id = this.scene.id;
    if (!id) return;
    try {
      await download(`/api/notes/${encodeURIComponent(id)}.${ext}?download=1`, `${this.scene.name || id}.${ext}`);
    } catch (err) {
      if (err instanceof TokenError) {
        this.askAgain("The hub refused the saved key.");
        return;
      }
      $("ws-text").textContent = `download failed: ${err.message}`;
    }
  }

  renderPicker() {
    const picker = $("picker");
    picker.replaceChildren();
    if (this.notes.length === 0) {
      picker.textContent = "No notes yet";
      return;
    }
    // Page notes of books are many: they come last, folded, so they do
    // not bury the other notes.
    const pages = document.createElement("details");
    const summary = document.createElement("summary");
    pages.append(summary);
    for (const n of this.notes) {
      const b = document.createElement("button");
      b.className = n.id === this.scene.id ? "current" : "";
      const name = document.createElement("span");
      name.textContent = (n.id === this.active ? "● " : "") + (n.name || n.id);
      const date = document.createElement("span");
      date.className = "date";
      date.textContent = n.updated ? new Date(n.updated * 1000).toLocaleString() : "";
      b.append(name, date);
      b.onclick = () => this.open(n.id);
      (n.page ? pages : picker).append(b);
      if (n.page && b.className) pages.open = true;
    }
    if (pages.children.length > 1) {
      summary.textContent = `Book pages (${pages.children.length - 1})`;
      picker.append(pages);
    }
  }
}

Viewer.prototype.handlers = {
  notes: Viewer.prototype.onNotes,
  touch: Viewer.prototype.onTouch,
  active: Viewer.prototype.onActive,
  note: Viewer.prototype.onNote,
  begin: Viewer.prototype.onEvent,
  pts: Viewer.prototype.onEvent,
  end: Viewer.prototype.onEvent,
  add: Viewer.prototype.onEvent,
  update: Viewer.prototype.onEvent,
  delete: Viewer.prototype.onEvent,
  view: Viewer.prototype.onView,
  rename: Viewer.prototype.onRename,
  screen: Viewer.prototype.onScreen,
  file: Viewer.prototype.onFile,
};

function App() {
  const [editing, setEditing] = React.useState(true);
  window.setEditing = setEditing;
  return React.createElement(Excalidraw, {
    viewModeEnabled: !editing,
    excalidrawAPI: (api) => {
      if (window.viewer) return;
      window.viewer = new Viewer(api);
    },
    onChange: (elements) => window.viewer?.onLocalChange(elements),
    UIOptions: { canvasActions: { loadScene: false, saveToActiveFile: false } },
  });
}

showNoteLinks(false);
const mount = document.createElement("div");
mount.id = "excalidraw";
createRoot($("canvas").appendChild(mount)).render(React.createElement(App));
