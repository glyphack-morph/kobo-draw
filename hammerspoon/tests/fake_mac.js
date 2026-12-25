// A fake Mac for the Spoon's tests: the parts of hs it uses, processes that
// its shell commands start and stop, and timers on a clock that only moves
// in run. reset makes a new Mac, load loads the built Spoon on it.
"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");

const SPOON = path.join(__dirname, "..", "build", "KoboDraw.spoon2");
const HOME = "/Users/me";
const START = Date.UTC(2026, 11, 14) / 1000;

let mac;

const seconds = () => START + mac.now;
Date.now = () => seconds() * 1000;

// The words of a shell command, without their quotes.
function words(command) {
	const out = [];
	for (const [word] of command.matchAll(/(?:'[^']*'|\\.|"[^"]*"|[^\s'"\\])+/g)) {
		out.push(word.replace(/'([^']*)'|\\(.)|"([^"]*)"/g, (_, a, b, c) => a ?? b ?? c));
	}
	return out;
}

const after = (list, word) => list[list.indexOf(word) + 1];
const portIn = (address) => /:(\d+)$/.exec(address ?? "")?.[1];

function running() {
	return mac.procs.filter((p) => p.exitAt === undefined || p.exitAt > mac.now);
}

// Starts a process that listens on ports. Process ids start at 101.
function spawn(command, ports = []) {
	mac.procs.push({ command, ports, pid: String(101 + mac.procs.length), started: seconds() });
}

// A hub stops listening at once when it is told to stop, then saves and
// exports pending notes before it exits.
function terminate(p) {
	p.ports = [];
	p.exitAt = Math.min(p.exitAt ?? Infinity, mac.now + mac.exitSeconds);
}

const matching = (pattern) => running().filter((p) => new RegExp(pattern).test(p.command));
const listener = (port) => running().find((p) => p.ports.includes(port));

function startHub(command) {
	const all = words(command);
	const args = all.slice(1, all.indexOf(">>"));
	if (mac.refuse) {
		const log = after(all, ">>");
		mac.files.set(log, `${mac.files.get(log) ?? ""}2026/12/14 09:00:01 ${mac.refuse}\n`);
		return;
	}
	const ports = [portIn(after(args, "-http")) ?? "8787", portIn(after(args, "-tcp")) ?? "8788"];
	if (ports.some(listener)) mac.clashes += 1;
	else spawn(args.join(" "), ports);
}

function hubInfo(all) {
	const option = (name) => (all.includes(name) ? after(all, name) : undefined);
	const data = option("-data") ?? `${HOME}/Library/Application Support/kobo-draw`;
	const http = option("-http") ?? mac.http ?? "127.0.0.1:8787";
	return JSON.stringify({
		data,
		token_file: `${data}/local-token`,
		http,
		ws: `ws://127.0.0.1:${portIn(http)}/ws`,
		tcp_port: Number(portIn(option("-tcp")) ?? 8788),
		reports: `${data}/reports`,
	});
}

// What a shell command prints, or null when it fails.
function shell(command) {
	mac.commands.push(command);
	const all = words(command);
	if (command.endsWith(" help info 2>&1")) {
		if (mac.hub === "missing") return null;
		return mac.hub === "old" ? "Usage:\n  kobodraw-hub [flags]\n" : "Usage: kobodraw-hub info -json [flags]\n";
	}
	if (all.includes("info")) {
		if (mac.badOption) throw Object.assign(new Error(), { stdout: mac.badOption });
		return hubInfo(all);
	}
	if (all[0] === "nohup") return startHub(command) ?? "";
	if (all[0] === "ps") {
		const [hub] = matching(/-o -f '([^']*)'/.exec(command)[1]);
		if (!hub) return null;
		const age = seconds() - hub.started;
		return `${Math.floor(age / 60)}:${String(age % 60).padStart(2, "0")}\n`;
	}
	let found = [];
	if (all[0] === "pgrep" || all[0] === "pkill") found = matching(all[2]);
	else if (all[0] === "lsof") found = [listener(/-iTCP:(\d+)/.exec(command)[1])].filter(Boolean);
	else if (all[0] === "kill" && all[1] === "-TERM") found = running().filter((p) => p.pid === all[2]);
	else if (all[1] === "reports") return "";
	else throw new Error(`the fake Mac does not know: ${command}`);
	if (all[0] === "pkill" || all[0] === "kill") found.forEach(terminate);
	if (found.length === 0) return null;
	return found.map((p) => (all[1] === "-lf" ? `${p.pid} ${p.command}\n` : `${p.pid}\n`)).join("");
}

// An object whose methods do nothing and return the object, except for those
// in own.
function quiet(own = {}) {
	const object = new Proxy(own, { get: (target, name) => (name in target ? target[name] : name === "then" ? undefined : () => object) });
	return object;
}

function timer(after, fn, every) {
	const t = { at: mac.now + after, fn, every, stop: () => (t.fn = null), running: () => t.fn !== null };
	mac.timers.push(t);
	return t;
}

// The other end of the Spoon's socket. Tests answer as the hub with it.
function socket() {
	const s = quiet({
		isConnected: false,
		written: [],
		waiting: [],
		buffer: Buffer.alloc(0),
		setCallback: (fn) => ((s.callback = fn), s),
		connect: (host, port) => ((s.address = `${host}:${port}`), s),
		write: (text) => (s.written.push(Buffer.from(text)), s),
		writeBytes: (bytes) => (s.written.push(Buffer.from(bytes)), s),
		readUntil: (_end, tag) => s.wait({ tag, size: () => s.buffer.indexOf("\r\n\r\n") + 4 }),
		readBytes: (count, tag) => s.wait({ tag, size: () => count }),
		wait: (read) => (s.waiting.push(read), s),
		destroy: () => (s.isConnected = false),
		disconnect: () => s.drop(),
		open: () => ((s.isConnected = true), s.callback("connected", s)),
		drop: () => ((s.isConnected = false), s.callback("disconnected", s), s),
		feed: (bytes) => {
			s.buffer = Buffer.concat([s.buffer, bytes]);
			while (s.waiting.length > 0) {
				const size = s.waiting[0].size();
				if (size < 4 && s.waiting[0].tag === 0) return;
				if (s.buffer.length < size) return;
				const { tag } = s.waiting.shift();
				const data = new Uint8Array(s.buffer.subarray(0, size));
				s.buffer = s.buffer.subarray(size);
				s.callback("data", s, data, tag);
			}
		},
	});
	mac.sockets.push(s);
	return s;
}

function screen(w, h) {
	return { id: 1, name: "Main", uuid: "u1", fullFrame: { x: 0, y: 0, w, h }, frame: { x: 0, y: 25, w, h: h - 25 } };
}

function panelWindow(rect) {
	const w = quiet({
		rect,
		shown: false,
		show: () => ((w.shown = true), w),
		hide: () => {
			if (w.shown) (w.shown = false), w.hidden?.();
			return w;
		},
		onHide: (fn) => ((w.hidden = fn), w),
		getFrame: () => w.rect,
		setFrame: (frame) => ((w.rect = frame), w),
	});
	mac.window = w;
	return w;
}

function webview() {
	return quiet({
		onMessage: (_port, fn) => (mac.fromPage = (action, value) => fn({ action, value })),
		loadHTML: (html) => (mac.page = html),
		execJS: (script) => mac.states.push(JSON.parse(/\((.*)\)$/s.exec(script)[1])),
	});
}

const HAMMERSPOON = { pid: 1, setFrontmost: () => (mac.front = HAMMERSPOON), activate: () => (mac.front = HAMMERSPOON) };

function request(url, method) {
	return new Promise((resolve) => {
		mac.requests.push({ url, method, answer: (status, body) => resolve({ status, body }) });
	});
}

globalThis.hs = {
	appinfo: { pid: HAMMERSPOON.pid },
	application: { frontmost: () => mac.front, fromPID: () => HAMMERSPOON, on() {} },
	canvas: { windowLevels: { screenSaver: 1000 }, create: () => quiet({ elementCount: () => 0, imageFromCanvas: () => ({}) }) },
	eventtap: { eventTypes: {}, addWatcher: () => quiet(), removeWatcher() {} },
	fs: {
		homeDirectory: () => HOME,
		mkdir: () => true,
		exists: (file) => mac.files.has(file),
		pathToAbsolute: (file) => file,
		read: (file, from = 0) => (file.startsWith(SPOON) ? fs.readFileSync(file, "utf8") : (mac.files.get(file)?.slice(from) ?? null)),
		attributes: (file) => ({ size: mac.files.get(file)?.length ?? 0, modificationDate: mac.binaryModified }),
		open: (file) => (mac.files.has(file) ? { read: () => mac.files.get(file), close() {} } : null),
	},
	hashing: {
		base64Encode: (data) => Buffer.from(data).toString("base64"),
		digest: (_name, text) => new Uint8Array(crypto.createHash("sha1").update(text).digest()),
	},
	hotkey: { bind: (_mods, key, fn) => (mac.hotkeys.push(key), (mac.pressHotkey = fn), { destroy() {} }) },
	http: { get: (url) => request(url, "GET"), doRequest: request },
	menubar: {
		create: () => {
			mac.menuIcons += 1;
			return quiet({ setClickCallback: (fn) => (mac.clickIcon = fn), destroy: () => (mac.menuIcons -= 1) });
		},
	},
	screen: { all: () => [mac.screen], main: () => mac.screen, on() {}, off() {} },
	socket: { create: socket, decodeText: (bytes) => new TextDecoder().decode(bytes) },
	task: {
		shell: async (command) => {
			const stdout = shell(command);
			if (stdout === null) throw Object.assign(new Error(command), { stdout: "" });
			return { stdout };
		},
	},
	timer: { doAfter: (s, fn) => timer(s, fn), doEvery: (s, fn) => timer(s, fn, s) },
	ui: {
		alert: (text) => (mac.alerts.push(text), quiet()),
		window: panelWindow,
		webview,
	},
	userdefaults: {
		get: (key) => mac.defaults[key] ?? null,
		set: (key, value) => (mac.defaults[key] = structuredClone(value)),
		clear: (key) => delete mac.defaults[key],
	},
};

// Lets every promise that can go on do so.
async function settle() {
	for (let i = 0; i < 5; i++) await new Promise(setImmediate);
}

module.exports = {
	SPOON,
	spawn,
	settle,
	screen,

	// Settings of the returned Mac that tests change: exitSeconds, how long a
	// hub saves before it exits; binaryModified, when the hub was installed;
	// hub, "missing" or "old"; http, the hub's saved address; badOption, what
	// the hub says about a wrong option; refuse, why a hub exits at once.
	reset() {
		mac = {
			now: 0, timers: [], procs: [], commands: [], files: new Map(), defaults: {}, exitSeconds: 0,
			binaryModified: START - 1000, clashes: 0, alerts: [], hotkeys: [], menuIcons: 0, states: [],
			requests: [], sockets: [], front: { pid: 2, activate() {} }, screen: screen(1440, 900), log: [],
		};
		mac.running = () => running().map((p) => p.command);
		mac.started = () => mac.commands.filter((command) => command.startsWith("nohup "));
		console.log = (...parts) => mac.log.push(parts.join(" "));
		return mac;
	},

	// Loads a part of the Spoon, as a config that was just reloaded does.
	load(part = "init") {
		mac.timers = [];
		for (const file of Object.keys(require.cache)) if (file.startsWith(SPOON)) delete require.cache[file];
		return require(path.join(SPOON, part));
	},

	// Moves the clock on, running every timer that comes due.
	async run(duration) {
		await settle();
		const end = mac.now + duration;
		for (;;) {
			const next = mac.timers.filter((t) => t.fn && t.at <= end).sort((a, b) => a.at - b.at)[0];
			if (!next) break;
			mac.now = next.at;
			const { fn } = next;
			if (next.every) next.at += next.every;
			else next.fn = null;
			fn();
			await settle();
		}
		mac.now = end;
	},
};
