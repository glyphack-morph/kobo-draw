// Tests of the built Spoon on a fake Mac: starting, stopping and restarting
// the hub, the connection to it, the panel and the frame.
//   hammerspoon/build.sh && node --test hammerspoon/tests/spoon.test.js
"use strict";

const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const { test, beforeEach } = require("node:test");
const { load, reset, run, screen, settle, spawn } = require("./fake_mac");

const BIN = "/bin/kobodraw-hub";
const OLD = "/old/place/kobodraw-hub";
const TOKEN = "/Users/me/Library/Application Support/kobo-draw/local-token";

let mac;
beforeEach(() => {
	mac = reset();
});

const loadHub = () => load("hub").Hub;

// How many hubs were started, and the command lines of those that run.
function hubsAre(starts, ...running) {
	assert.deepEqual([mac.started().length, mac.clashes, mac.running()], [starts, 0, running]);
}

test("hub options become flags of info and of the hub", async () => {
	const Hub = loadHub();
	const [started] = await Hub.start({
		bin: BIN, log: "/tmp/hub log", data: "/notes folder",
		custom_name: "spaces and 'quote", enabled: true, disabled: false,
	});
	assert.ok(started);
	for (const command of [mac.commands[1], mac.started()[0]]) {
		for (const flag of ["-custom-name 'spaces and '\\''quote'", "-data '/notes folder'", "-enabled", "-disabled=false"]) {
			assert.ok(command.includes(flag), command);
		}
		assert.ok(!command.includes("-bin") && !command.includes("-log"), command);
	}
	assert.match(mac.commands[1], /^\/usr\/bin\/perl -e 'alarm shift; exec @ARGV' \d+ /);
	assert.ok(mac.started()[0].includes(">> '/tmp/hub log' 2>&1"));
	assert.equal(Hub.token.path(), "/notes folder/local-token");
	assert.deepEqual(await Hub.openReports(), [true]);
	assert.ok(mac.commands.at(-1).endsWith("reports -open -data '/notes folder' -reports '/notes folder/reports'"));
});

test("a second start leaves a running hub alone, whatever its path", async () => {
	const bin = "/Users/me/Dropbox (Personal)/c++/.local/kobodraw-hub";
	const Hub = loadHub();
	assert.deepEqual(await Hub.start({ bin }), [true]);
	assert.deepEqual(await Hub.start({ bin }), [false]);
	hubsAre(1, bin);
});

test("Restart hub waits as long as the old hub saves, and starts one hub", async () => {
	for (const exitSeconds of [0, 3, 40]) {
		mac = reset();
		const Hub = loadHub();
		await Hub.start({ bin: BIN, export: "/notes" });
		mac.exitSeconds = exitSeconds;
		await Hub.restart();
		await run(1);
		assert.ok(mac.running().length <= 1, "a hub was started beside the one that still saves");
		await Hub.restart();
		await run(60);
		assert.deepEqual([mac.clashes, mac.running()], [0, [`${BIN} -export /notes`]]);
	}
});

test("a config reload while the old hub saves still starts the new one", async () => {
	const Hub = loadHub();
	await Hub.start({ bin: BIN });
	mac.exitSeconds = 5;
	await Hub.restart();
	await run(1);
	assert.deepEqual(await loadHub().start({ bin: BIN }), [false]);
	await run(30);
	hubsAre(2, BIN);
});

test("a hub older than its binary is restarted, once", async () => {
	await loadHub().start({ bin: BIN });
	await run(100);
	mac.binaryModified = Date.now() / 1000 - 10;
	for (let i = 0; i < 2; i++) {
		await loadHub().start({ bin: BIN });
		await run(15);
		hubsAre(2, BIN);
	}
});

test("a hub from another path that has the ports is stopped, also across a reload", async () => {
	spawn(`${OLD} -export /notes`, ["8787", "8788"]);
	mac.exitSeconds = 30;
	assert.deepEqual(await loadHub().start({ bin: BIN }), [false]);
	await run(1);
	await loadHub().start({ bin: BIN });
	await run(20);
	hubsAre(0, `${OLD} -export /notes`);
	await run(30);
	hubsAre(1, BIN);
});

test("other programs, other hubs and subcommands are never stopped", async () => {
	const others = ["/usr/bin/python3 -m http.server 8787", `${OLD} -http localhost:7000 -tcp :7001`, `${BIN} pair`];
	spawn(others[0], ["8787"]);
	spawn(others[1], ["7000", "7001"]);
	spawn(others[2]);
	const Hub = loadHub();
	assert.equal(await Hub.running(BIN), false);
	await Hub.start({ bin: BIN });
	await Hub.restart();
	await run(30);
	assert.deepEqual(mac.running(), others);
});

test("with hub false the user's own hub is left alone", async () => {
	spawn(BIN, ["8787", "8788"]);
	const Hub = loadHub();
	await Hub.start(false);
	assert.ok(Hub.info());
	await Hub.restart();
	await run(15);
	hubsAre(0, BIN);
});

test("a hub that exits at once says why", async () => {
	mac.files.set("/hub.log", "2026/12/14 08:00:00 shutting down\n");
	mac.refuse = "another kobodraw-hub (process 42) runs with the data folder /d";
	const Hub = loadHub();
	await Hub.start({ bin: BIN, log: "/hub.log" });
	Hub.announce();
	await run(3);
	assert.deepEqual(mac.alerts, [`kobodraw: the hub did not start: ${mac.refuse}`]);
});

test("run starts the hub, the overlay and the hotkey, and says when the hub is ready", async () => {
	mac.files.set(TOKEN, "secret\n");
	const spoon = await load().run({ hub: { bin: BIN } });
	hubsAre(1, BIN);
	assert.equal(spoon._debug.session.settings.url, "ws://127.0.0.1:8787/ws");
	assert.deepEqual(mac.hotkeys, ["p"]);
	await settle();
	const { url, answer } = mac.requests.at(-1);
	assert.equal(url, "http://127.0.0.1:8787/api/status");
	answer(200, "{}");
	await settle();
	assert.match(mac.log.at(-1), /the hub answers at 127\.0\.0\.1:8787/);
	assert.deepEqual(mac.alerts, []);
});

test("run without a usable hub says what to do, and the panel still opens", async () => {
	for (const [setup, words] of [
		[{ hub: "missing" }, /run the kobo-draw installer again/],
		[{ hub: "old" }, /run the kobo-draw installer again/],
		[{ badOption: "flag provided but not defined: -nope\nUsage" }, /not defined: -nope/],
	]) {
		mac = Object.assign(reset(), setup);
		const spoon = await load().run({ hub: { bin: BIN } });
		hubsAre(0);
		assert.equal(spoon._debug.session, null);
		assert.match(mac.alerts.join(), words);
		mac.pressHotkey();
		assert.match(mac.states.at(-1).problem, words);
		if (setup.hub) assert.ok(!mac.commands.some((command) => command.includes("info -json")));
	}
});

test("run with hub false and no hub binary uses the overlay's url", async () => {
	mac.hub = "missing";
	const spoon = await load().run({ hub: false, overlay: { url: "ws://127.0.0.1:9000/ws" } });
	assert.equal(spoon._debug.session.settings.url, "ws://127.0.0.1:9000/ws");
	assert.deepEqual(mac.alerts, []);
});

test("after Restart hub the overlay follows a new address", async () => {
	const spoon = await load().run({ hub: { bin: BIN } });
	mac.http = "127.0.0.1:9797";
	await spoon._debug.api.restartHub();
	await run(15);
	assert.equal(spoon._debug.session.settings.url, "ws://127.0.0.1:9797/ws");
	assert.deepEqual(mac.running(), [BIN]);
});

// Runs the Spoon and answers its websocket handshake. Returns the Spoon, the
// hub's end of the socket and the frames it got, unmasked.
async function connect() {
	mac.files.set(TOKEN, "secret\n");
	const spoon = await load().run({ hub: { bin: BIN } });
	const socket = mac.sockets.at(-1);
	socket.open();
	const key = /Sec-WebSocket-Key: (\S+)/.exec(socket.written.shift())[1];
	const accept = crypto.createHash("sha1").update(`${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest("base64");
	socket.feed(Buffer.from(`HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`));
	const got = () => socket.written.map((frame) => {
		const start = (frame[1] & 0x7f) === 126 ? 8 : 6;
		return [frame[0] & 0x0f, frame.subarray(start).map((byte, i) => byte ^ frame[start - 4 + (i % 4)]).toString()];
	});
	return { spoon, socket, got };
}

// A frame from the hub: its first byte, then its text.
function frame(first, text) {
	const data = Buffer.from(text);
	const head = Buffer.alloc(data.length < 126 ? 2 : data.length < 65536 ? 4 : 10);
	head[0] = first;
	if (head.length === 2) head[1] = data.length;
	else if (head.length === 4) (head[1] = 126), head.writeUInt16BE(data.length, 2);
	else (head[1] = 127), head.writeBigUInt64BE(BigInt(data.length), 2);
	return Buffer.concat([head, data]);
}

test("the connection sends the token first and takes a large note in pieces", async () => {
	const { spoon, socket, got } = await connect();
	assert.deepEqual(got(), [[1, '{"t":"auth","token":"secret"}'], [1, '{"t":"hover_on","on":true}']]);
	const points = Array.from({ length: 200_000 }, (_, i) => [i, i]);
	const note = JSON.stringify({
		t: "note",
		note: { kobodraw: { id: "n1" }, appState: { name: "Ünï" }, elements: [{ id: "e1", type: "freedraw", points }] },
	});
	assert.ok(note.length > 2 ** 20);
	const half = note.length / 2 | 0;
	const bytes = Buffer.concat([frame(0x01, note.slice(0, half)), frame(0x89, "hi"), frame(0x80, note.slice(half))]);
	for (let i = 0; i < bytes.length; i += 65_000) socket.feed(bytes.subarray(i, i + 65_000));
	const status = spoon._debug.api.status();
	assert.deepEqual([status.note, status.name, status.elements], ["n1", "Ünï", 1]);
	assert.deepEqual(got().at(-1), [10, "hi"]);
});

test("the connection comes back after the hub went away, and stops with the Spoon", async () => {
	const { spoon, socket } = await connect();
	socket.drop();
	assert.equal(spoon._debug.api.status().connection, "disconnected");
	await run(3);
	assert.equal(mac.sockets.length, 2);
	spoon.shutdown("reload");
	await run(10);
	assert.equal(mac.sockets.length, 2);
});

// The Spoon with its panel open and its page loaded.
async function openPanel() {
	const { spoon } = await connect();
	mac.pressHotkey();
	mac.fromPage("ready");
	return spoon;
}

test("the panel follows the state while it is open", async () => {
	await openPanel();
	assert.ok(mac.window.shown);
	assert.deepEqual([mac.window.rect.x, mac.window.rect.y], [1440 - 300 - 16, 41]);
	const listings = () => mac.requests.filter((r) => r.url.endsWith("/api/tablets"));
	listings().at(-1).answer(200, '[{"id":"t1","name":"Kobo","connected":true},{"name":"no id"}]');
	await settle();
	assert.deepEqual(mac.states.at(-1).tablets, [{ id: "t1", name: "Kobo", added: null, connected: true }]);
	const sent = mac.states.length;
	mac.fromPage("mouse", true);
	assert.deepEqual([mac.states.length, mac.states.at(-1).mouse, mac.defaults["kobodraw.allowMouse"]], [sent + 1, true, true]);
	mac.fromPage("grow", 0);
	mac.fromPage("no such action");
	mac.fromPage("constructor");
	assert.equal(mac.states.length, sent + 1);
	mac.window.hide(); // the close button
	const asked = listings().length;
	await run(3);
	assert.equal(listings().length, asked);
	mac.pressHotkey();
	assert.ok(mac.window.shown);
	mac.pressHotkey();
	assert.ok(!mac.window.shown);
});

test("every switch and button of the panel's page has an action", async () => {
	await openPanel();
	const { Panel } = require("../build/KoboDraw.spoon2/panel");
	const names = [...mac.page.matchAll(/data-[a-z]+="([a-zA-Z]+)"|post\("([a-zA-Z]+)"/g)].map((m) => m[1] ?? m[2]);
	assert.ok(names.length >= 17);
	assert.deepEqual(names.filter((name) => !(name in Panel.actions)), []);
	// The tablet's messages send people to these two.
	for (const label of ["Pair a tablet", "Ask for screen pictures"]) assert.ok(mac.page.includes(`>${label}<`), label);
});

test("the panel grows with its page, up at the bottom of the screen", async () => {
	await openPanel();
	const { rect } = mac.window;
	mac.fromPage("grow", 100);
	assert.deepEqual(mac.window.rect, { ...rect, h: rect.h + 100 });
	mac.window.rect = { ...rect, y: 600, h: 250 };
	mac.fromPage("grow", 200);
	assert.deepEqual(mac.window.rect, { ...rect, y: 450, h: 450 });
});

test("the panel counts down while pairing is open and is not in screen pictures", async () => {
	const { session } = (await openPanel())._debug;
	session.pairing.opened(180);
	await run(30);
	assert.equal(mac.states.at(-1).pairSeconds, 150);
	session.pairing.done({ id: "r1", name: "Kobo", result: "paired" });
	await run(1);
	assert.equal(mac.states.at(-1).pairSeconds, null);
	assert.equal(mac.alerts.at(-1), "Pairing with Kobo ended: paired");
	session.onCapture(true);
	assert.ok(!mac.window.shown);
	session.onCapture(false);
	assert.ok(mac.window.shown);
});

test("the panel comes back where it was left, unless that is off every screen", async () => {
	for (const [left, x] of [[100, 100], [5000, 1124]]) {
		mac = reset();
		mac.defaults["kobodraw.panel"] = { x: left, y: 200 };
		await openPanel();
		assert.equal(mac.window.rect.x, x);
	}
});

test("the menu bar icon is there only when asked for", async () => {
	const spoon = load();
	const hub = { bin: BIN };
	await spoon.run({ hub });
	assert.equal(mac.menuIcons, 0);
	for (let i = 0; i < 2; i++) await spoon.run({ hub, menubar: true });
	assert.equal(mac.menuIcons, 1);
	mac.clickIcon();
	assert.ok(mac.window.shown);
	await spoon.run({ hub });
	assert.equal(mac.menuIcons, 0);
});

const HOME_VIEW = { x: 0, y: 0, scale: 1 };

// A frame of 632 by 840 points at 100, 50 on a screen of 1600 by 1000, and
// where a tablet click at x, y lands.
function uprightFrame() {
	const { Frame } = load("frame");
	const frame = new Frame(screen(1600, 1000));
	frame.rect = { x: 100, y: 50, w: 632, h: 840 };
	const click = (x, y, view = HOME_VIEW, canvas = false) =>
		Frame.mousePoint(canvas ? { scale: 1, ox: 0, oy: 0 } : frame.mapping(view), view, frame.reach(view, canvas), x, y);
	return { Frame, frame, click };
}

test("a tablet click lands inside the frame or nowhere", () => {
	const { frame, click } = uprightFrame();
	assert.deepEqual(click(632, 840), { x: 416, y: 470 });
	assert.deepEqual(click(0, 0), { x: 100, y: 50 });
	for (const [x, y] of [[-1, 10], [10, -1], [1264, 10], [10, 1680], [NaN, 10], [Infinity, 10]]) assert.equal(click(x, y), null);
	const zoomed = { x: 500, y: 500, scale: 2 };
	assert.ok(click(500 + 631, 600, zoomed));
	for (const x of [499, 500 + 632]) assert.equal(click(x, 600, zoomed), null);
	assert.ok(click(1263, 999, HOME_VIEW, true));
	for (const [x, y] of [[1264, 10], [10, 1000], [-1, 10]]) assert.equal(click(x, y, HOME_VIEW, true), null);
	// On its side the tablet covers the screen's width and reaches past its bottom.
	frame.setTablet(1680, 1264);
	assert.ok(click(10, (999 * 1680) / 1600));
	assert.equal(click(10, (1001 * 1680) / 1600), null);
});

test("the screen picture is the whole screen at the sideways tablet's size, either way", () => {
	const { Frame, frame } = uprightFrame();
	assert.deepEqual(frame.captureSize(), { w: 1680, h: 1050 });
	frame.setTablet(1680, 1264);
	assert.deepEqual(frame.captureSize(), { w: 1680, h: 1050 });
	assert.deepEqual(new Frame(screen(1000, 1000)).captureSize(), { w: 1264, h: 1264 });
});
