"use strict";
// The terminal dashboard: three views (Home, Agent, Settings), buttons that
// work with a click or their key, live agent approvals, and the batch
// progress bar. Hand-rolled ANSI on the alternate screen so quitting leaves
// the terminal exactly as it was. Zero dependencies.
//
// Rendering is declarative: each paint rebuilds every line and records where
// each button landed, so a mouse click (SGR mouse mode) maps straight to the
// same action as its key. Repaints are coalesced; anything that changes what
// is shown just emits runtime "change".

const readline = require("readline");
const os = require("os");
const path = require("path");
const cp = require("child_process");
const C = require("./constants");
const runtime = require("./runtime");
const permissions = require("./permissions");
const files = require("./files");
const roblox = require("./roblox");
const clients = require("./clients");
const { listen } = require("./server");
const client = require("./client");

// ---------- styling ----------

const useColor = !!process.stdout.isTTY && !process.env.NO_COLOR;
const SGR = {
	reset: "\x1b[0m", bold: "\x1b[1m", dim: "\x1b[2m", ul: "\x1b[4m",
	green: "\x1b[32m", red: "\x1b[31m", yellow: "\x1b[33m", cyan: "\x1b[36m",
	gray: "\x1b[90m", orange: "\x1b[38;5;214m", white: "\x1b[97m",
};
const paint = (codes, s) => (useColor ? codes + s + SGR.reset : String(s));
const col = (name, s) => paint(SGR[name] || "", s);
const bold = (s) => paint(SGR.bold, s);
const ANSI_RE = /\x1b\[[0-9;?<]*[A-Za-z]|\x1b\]8;;[^\x07]*\x07/g;
const visibleLength = (s) => Array.from(String(s).replace(ANSI_RE, "")).length;
const link = (url, text) => (useColor ? "\x1b]8;;" + url + "\x07" + (text || url) + "\x1b]8;;\x07" : text || url);

const CHIP = {
	button: "\x1b[48;5;237m\x1b[97m",
	primary: "\x1b[48;5;130m\x1b[97m",
	allow: "\x1b[48;5;28m\x1b[97m",
	ask: "\x1b[48;5;136m\x1b[30m",
	block: "\x1b[48;5;124m\x1b[97m",
	tab: "\x1b[48;5;238m\x1b[97m\x1b[1m",
};
function chip(kind, text) {
	return useColor ? CHIP[kind] + text + SGR.reset : "[" + text.trim() + "]";
}

const KIND_STYLE = { ok: "green", error: "red", warn: "yellow", agent: "orange", info: "" };
const TABS = [
	{ id: "home", label: "Home" },
	{ id: "agent", label: "Agent" },
	{ id: "settings", label: "Settings" },
];

// ---------- state ----------

const ui = {
	tab: "home",
	mode: "menu", // "menu" | "prompt" | "busy"
	regions: [],  // { row, x1, x2, run }
	keys: new Map(),
	flash: null,  // { text, kind, until }
	renderTimer: null,
	mouse: true,
	server: null,
};

function termWidth() {
	return Math.max(52, Math.min((process.stdout.columns || 80) - 2, 92));
}

function flash(text, kind) {
	ui.flash = { text, kind: kind || "info", until: Date.now() + 4000 };
	runtime.changed();
	setTimeout(() => runtime.changed(), 4100).unref();
}

// ---------- screen builder ----------

function screen() {
	const lines = [];
	const regions = [];
	const keys = new Map();
	// items: strings (ANSI ok) or { key, label, run, kind } buttons.
	function row(...items) {
		let out = "";
		let x = 1;
		for (const it of items) {
			if (it === null || it === undefined || it === false) continue;
			if (typeof it === "string") {
				out += it;
				x += visibleLength(it);
				continue;
			}
			const text = it.key ? " " + it.key + "  " + it.label + " " : " " + it.label + " ";
			const styled = useColor && it.key
				? CHIP[it.kind || "button"] + " " + SGR.orange + SGR.bold + it.key + SGR.reset + CHIP[it.kind || "button"] + "  " + it.label + " " + SGR.reset
				: chip(it.kind || "button", text);
			const width = visibleLength(styled);
			regions.push({ row: lines.length + 1, x1: x, x2: x + width - 1, run: it.run });
			if (it.key) keys.set(String(it.key).toLowerCase(), it.run);
			out += styled;
			x += width;
		}
		lines.push(out);
	}
	return { lines, regions, keys, row, blank: () => lines.push("") };
}

const pad = (s, n) => s + " ".repeat(Math.max(0, n - visibleLength(s)));
const field = (label, value) => "  " + col("gray", pad(label, 11)) + value;
const ago = (t) => {
	const s = Math.max(0, Math.round((Date.now() - t) / 1000));
	return s < 60 ? s + "s ago" : s < 3600 ? Math.round(s / 60) + "m ago" : Math.round(s / 3600) + "h ago";
};
const creatorPhrase = (cfg) => (!cfg || !cfg.creatorId ? "(not set up)" : (cfg.creatorType === "group" ? "group " : "your account ") + cfg.creatorId);
const maskKey = (k) => (!k ? "(none yet)" : String(k).length <= 4 ? "••••" : "••••••••" + String(k).slice(-4));

// ---------- views ----------

function header(s, W, bridgeState) {
	const title = "  " + col("orange", "◆ ") + bold("PixelForge Uploader");
	const ver = col("gray", "v" + C.PACKAGE_VERSION);
	s.row(title + " ".repeat(Math.max(1, W - visibleLength(title) - visibleLength(ver))) + ver);
	const items = ["  "];
	for (const t of TABS) {
		let label = t.label;
		if (t.id === "agent" && bridgeState.approvals.length) label += " (" + bridgeState.approvals.length + ")";
		if (t.id === ui.tab) {
			items.push({ label, kind: "tab", run: () => setTab(t.id) });
		} else {
			items.push({ label, kind: "button", run: () => setTab(t.id) });
		}
		items.push(" ");
	}
	s.row(...items);
	s.row("  " + col("gray", "─".repeat(W - 2)));
}

function approvalsBox(s, W, state) {
	if (!state.approvals.length) return;
	const a = state.approvals[0];
	const rule = col("orange", "─".repeat(Math.max(4, W - 6)));
	s.blank();
	s.row("  " + col("orange", "┌ ") + bold(a.client + " wants to"));
	s.row("  " + col("orange", "│ ") + a.summary);
	s.row("  " + col("orange", "│ "),
		{ key: "y", label: "Allow once", kind: "allow", run: () => decide(a.id, "once") }, " ",
		{ key: "s", label: "Allow this session", kind: "button", run: () => decide(a.id, "session") }, " ",
		{ key: "n", label: "Deny", kind: "block", run: () => decide(a.id, "deny") });
	if (state.approvals.length > 1) s.row("  " + col("orange", "│ ") + col("gray", "+ " + (state.approvals.length - 1) + " more waiting"));
	s.row("  " + col("orange", "└") + rule);
}

function studioLine(state) {
	return state.connected
		? col("green", "● Connected") + col("gray", ": agents can use PixelForge")
		: col("gray", "○ Not connected: in Studio, PixelForge toolbar > Agent > turn it on");
}

function viewHome(s, W, state) {
	const cfg = runtime.cfg;
	s.blank();
	s.row(field("Status", col("green", "● Running") + col("gray", " on http://localhost:" + C.PORT)));
	s.row(field("Uploads", runtime.canUpload() ? "to " + creatorPhrase(cfg) : col("gray", "off, saving PNGs only (Settings to turn on)")));
	s.row(field("Save to", col("gray", runtime.saveDir())));
	const st = runtime.stats;
	const avg = st.uploads ? col("gray", " (avg " + (st.uploadMs / st.uploads / 1000).toFixed(1) + "s)") : "";
	s.row(field("Session", st.uploads + " uploaded" + avg + " · " + st.saves + " saved"));
	s.row(field("Studio", studioLine(state)));
	for (const job of state.running || []) {
		s.row(field("Agent", col("orange", job.client) + " · " + job.summary + (job.progress ? col("gray", " · " + job.progress) : "")));
	}
	const b = runtime.batch;
	if (b) {
		s.blank();
		s.row("  " + bold("Batch Export") + col("gray", ":  ") + col("cyan", b.name));
		const pct = b.total > 0 ? Math.min(1, b.done / b.total) : 0;
		const barW = Math.max(10, W - 4);
		const filled = Math.round(pct * barW);
		s.row("  " + col("green", "█".repeat(filled)) + col("gray", "░".repeat(barW - filled)));
		const parts = [b.done + " / " + b.total + " steps"];
		if (b.saved) parts.push(col("cyan", b.saved + " saved"));
		if (b.uploaded) parts.push(col("green", b.uploaded + " uploaded"));
		if (b.failed) parts.push(col("red", b.failed + " failed"));
		if (b.done > 0 && b.done < b.total) parts.push(col("gray", "~" + Math.ceil((Date.now() - b.t0) / 1000 / b.done * (b.total - b.done)) + "s left"));
		s.row("  " + parts.join(col("gray", "  ·  ")));
	}
	s.blank();
	s.row("  ", { key: "o", label: "Open save folder", run: openSaveFolder }, " ",
		runtime.canUpload() ? { key: "t", label: "Test API key", run: testKey } : { key: "u", label: "Set up uploading", run: setupUploading });
	s.blank();
	const recent = runtime.logLines.slice(-Math.max(4, (process.stdout.rows || 30) - s.lines.length - 6));
	if (recent.length) {
		s.row("  " + bold("Recent"));
		for (const e of recent) {
			s.row("   " + col("gray", e.time.toTimeString().slice(0, 5)) + "  " + col(KIND_STYLE[e.kind] || "", truncate(e.text, W - 10)));
		}
	} else {
		s.row("  " + col("gray", "Waiting for icons from Studio. Leave this window open."));
	}
}

function viewAgent(s, W, state) {
	s.blank();
	s.row(field("Studio", studioLine(state)));
	const clients = (state.clients || []).slice().sort((a, b) => b.lastSeen - a.lastSeen);
	s.row(field("Agents", clients.length
		? clients.slice(0, 3).map((c) => col("orange", c.name) + col("gray", " · " + c.calls + " calls · " + ago(c.lastSeen))).join(col("gray", "   "))
		: col("gray", "none yet (connect one below)")));
	s.blank();
	s.row("  " + bold("What can agents do?") + col("gray", "   click a choice or press its number to cycle"));
	const perms = state.permissions;
	permissions.CATEGORIES.forEach((c, i) => {
		const mode = perms[c.id];
		const granted = mode === "ask" && (state.grants || []).includes(c.id);
		const detailW = Math.max(0, W - 62);
		const detail = detailW > 8 ? col("gray", pad(truncate(c.detail, detailW), detailW)) : "";
		const items = ["   " + col("orange", String(i + 1)) + "  " + pad(c.label, 22) + detail];
		for (const m of permissions.MODES) {
			const label = m[0].toUpperCase() + m.slice(1);
			items.push(" ", m === mode
				? { label: (m === "allow" ? "● " : m === "ask" ? "◐ " : "○ ") + label, kind: m, run: () => setMode(c.id, m) }
				: { label: "  " + label, kind: "button", run: () => setMode(c.id, m) });
		}
		ui.keys.set(String(i + 1), () => setMode(c.id, permissions.nextMode(mode)));
		s.row(...items, granted ? col("gray", "  allowed this session") : "");
	});
	s.blank();
	s.row("  ", { key: "r", label: "Reset to recommended", run: resetPermissions }, " ",
		{ key: "x", label: "Stop agent work", run: () => runtime.bridge && runtime.bridge.stopAll("terminal") });
	s.blank();
	s.row("  " + bold("Connect an AI tool"));
	const gutter = 16;
	s.row("   " + col("orange", pad("Claude Code", gutter)), { key: "i", label: "Install the MCP server + icon skill", kind: "primary", run: installClaude });
	s.row("   " + pad("", gutter) + col("gray", "same as: " + C.RUN_COMMAND + " setup claude"));
	s.row("   " + col("orange", pad("Cursor, Codex", gutter)) + "see " + col("cyan", C.RUN_COMMAND + " setup"));
	s.row("   " + col("gray", pad("", gutter) + "Then ask: \"Use PixelForge to make shop icons for my pets\""));
	s.blank();
	const act = (state.activity || []).slice(-5);
	if (act.length) {
		s.row("  " + bold("Agent activity"));
		for (const e of act) s.row("   " + col("gray", new Date(e.time).toTimeString().slice(0, 5)) + "  " + col(KIND_STYLE[e.kind] || "", truncate(e.text, W - 10)));
	}
}

function viewSettings(s, W) {
	const cfg = runtime.cfg;
	s.blank();
	if (runtime.canUpload()) {
		s.row(field("Upload to", creatorPhrase(cfg)));
		s.row(field("API key", col("gray", maskKey(cfg && cfg.apiKey))));
	} else {
		s.row(field("Uploading", col("gray", "off, saving PNGs only")));
	}
	s.row(field("Save to", col("gray", runtime.saveDir())));
	s.row(field("Config", col("gray", C.CONFIG_FILE)));
	s.blank();
	if (runtime.canUpload()) {
		s.row("  ", { key: "1", label: "Change API key", run: changeApiKey }, " ",
			{ key: "2", label: "Change creator", run: changeCreator }, " ",
			{ key: "3", label: "Test API key", run: testKey });
	} else {
		s.row("  ", { key: "1", label: "Set up uploading to Roblox", kind: "primary", run: setupUploading });
	}
	s.row("  ", { key: runtime.canUpload() ? "4" : "2", label: "Change save folder", run: changeSaveFolder }, " ",
		{ key: "o", label: "Open save folder", run: openSaveFolder });
	s.blank();
	s.row(field("Mouse", ""), { key: "m", label: ui.mouse ? "Clicks on" : "Clicks off", run: toggleMouse },
		col("gray", ui.mouse ? "  turn off to select text with a plain drag" : "  use the keys shown on each button"));
	s.row(field("Help", link("https://github.com/juztripper/pixelforge/tree/main/helper#readme", col("cyan", "Uploader guide"))
		+ col("gray", " · ") + link(C.CREDENTIALS_URL, col("cyan", "Open Cloud API keys"))));
}

function truncate(text, n) {
	const chars = Array.from(String(text));
	return chars.length > n ? chars.slice(0, Math.max(1, n - 1)).join("") + "…" : String(text);
}

function render() {
	ui.renderTimer = null;
	if (!runtime.interactive || ui.mode !== "menu") return;
	const W = termWidth();
	const state = runtime.bridge ? runtime.bridge.snapshot() : { approvals: [], permissions: runtime.agentPermissions(), connected: false };
	const s = screen();
	ui.keys = new Map();
	header(s, W, state);
	approvalsBox(s, W, state);
	if (ui.tab === "home") viewHome(s, W, state);
	else if (ui.tab === "agent") viewAgent(s, W, state);
	else viewSettings(s, W);
	s.blank();
	if (ui.flash && ui.flash.until > Date.now()) s.row("  " + col(KIND_STYLE[ui.flash.kind] || "", ui.flash.text));
	s.row("  " + col("gray", "Tab / ← → switch view · " + (ui.mouse ? "click a button or " : "") + "press its key · q quit"));
	ui.regions = s.regions;
	for (const [k, run] of s.keys) ui.keys.set(k, run);
	process.stdout.write("\x1b[H\x1b[?25l" + s.lines.map((l) => l + "\x1b[K").join("\n") + "\n\x1b[J");
}

function scheduleRender() {
	if (ui.renderTimer || !runtime.interactive) return;
	ui.renderTimer = setTimeout(render, 30);
}

// ---------- actions ----------

function setTab(id) {
	ui.tab = id;
	scheduleRender();
}

function decide(id, decision) {
	if (runtime.bridge) runtime.bridge.decide(id, decision, "terminal");
}

function setMode(category, mode) {
	if (runtime.bridge) runtime.bridge.setPermission(category, mode);
	else runtime.setAgentPermissions(Object.assign(runtime.agentPermissions(), { [category]: mode }));
}

function resetPermissions() {
	if (runtime.bridge) runtime.bridge.resetPermissions();
	else runtime.setAgentPermissions(permissions.defaults());
	flash("Agent permissions reset to recommended.", "ok");
}

function toggleMouse() {
	ui.mouse = !ui.mouse;
	setMouse(ui.mouse);
	runtime.updateConfig({ tui: Object.assign({}, (runtime.cfg && runtime.cfg.tui) || {}, { mouse: ui.mouse }) });
}

function setMouse(on) {
	// 1000 = button presses, 1006 = SGR coordinates (no 223-column limit).
	process.stdout.write(on ? "\x1b[?1000h\x1b[?1006h" : "\x1b[?1000l\x1b[?1006l");
}

async function openSaveFolder() {
	try {
		await files.openFolder(runtime.saveDir());
		flash("Opened " + runtime.saveDir(), "ok");
	} catch (err) {
		flash("Could not open the save folder: " + (err && err.message ? err.message : err), "error");
	}
}

async function testKey() {
	if (!runtime.canUpload()) return flash("No API key set yet.", "warn");
	flash("Checking your API key with Roblox…", "info");
	const res = await roblox.testKey();
	runtime.log((res.ok ? "✓ " : "✗ ") + res.message, res.ok ? "ok" : "error");
	flash(res.message, res.ok ? "ok" : "error");
}

function installClaude() {
	const res = clients.installClaude();
	const ok = res.skillPath && !res.skillError && res.mcp !== "manual";
	runtime.log(clients.describeInstall(res).split("\n")[ok ? 1 : 0], ok ? "ok" : "warn");
	if (res.mcp === "manual") {
		copy(res.command, true);
		return flash("Skill installed. Claude Code's CLI wasn't found: the claude mcp add command is on your clipboard.", "warn");
	}
	flash(ok ? "✓ Claude Code is set up. Restart it, then ask it to make icons." : clients.describeInstall(res), ok ? "ok" : "warn");
}

// Clipboard via the OS tool, else OSC 52 (most modern terminals honour it).
function copy(text, quiet) {
	const say = quiet ? () => {} : flash;
	const tools = process.platform === "darwin" ? [["pbcopy", []]]
		: process.platform === "win32" ? [["clip", []]]
		: [["wl-copy", []], ["xclip", ["-selection", "clipboard"]], ["xsel", ["--clipboard", "--input"]]];
	const attempt = (i) => {
		if (i >= tools.length) {
			process.stdout.write("\x1b]52;c;" + Buffer.from(text).toString("base64") + "\x07");
			return say("Copied (if your terminal allows it): " + text, "info");
		}
		try {
			const child = cp.spawn(tools[i][0], tools[i][1]);
			child.on("error", () => attempt(i + 1));
			child.on("close", (code) => (code === 0 ? say("Copied ✓", "ok") : attempt(i + 1)));
			child.stdin.on("error", () => {});
			child.stdin.end(text);
		} catch (_) {
			attempt(i + 1);
		}
	};
	attempt(0);
}

// ---------- line prompts (API key, creator, typed folder) ----------

function ask(rl, q) {
	return new Promise((r) => rl.question(q, (a) => r(a.trim())));
}

async function askApiKey(rl) {
	for (;;) {
		const v = await ask(rl, "  Paste your API key (or press Enter to cancel): ");
		if (!v) return null;
		if (v.length >= 10) return v;
		process.stdout.write("  " + col("yellow", "That looks too short. Paste the whole key.") + "\n");
	}
}

async function askCreator(rl) {
	const t = await ask(rl, "  Upload to (1) your account or (2) a group? [1/2]: ");
	if (t === "") return null;
	const creatorType = t === "2" ? "group" : "user";
	for (;;) {
		const id = await ask(rl, "  Enter the " + (creatorType === "group" ? "group" : "account") + " id (numbers only): ");
		if (!id) return null;
		if (/^\d+$/.test(id)) return { creatorType, creatorId: id };
		process.stdout.write("  " + col("yellow", "Please enter digits only (the numeric id).") + "\n");
	}
}

// Pause the dashboard for a few typed answers, then always restore it.
async function lineSession(title, fn) {
	ui.mode = "prompt";
	if (ui.mouse) setMouse(false);
	try { process.stdin.setRawMode(false); } catch (_) {}
	process.stdout.write("\x1b[H\x1b[2J\x1b[?25h\n  " + col("orange", "◆ ") + bold(title) + "\n\n");
	const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
	try {
		return await fn(rl);
	} finally {
		rl.close();
		try { process.stdin.setRawMode(true); } catch (_) {}
		process.stdin.resume();
		if (ui.mouse) setMouse(true);
		ui.mode = "menu";
		process.stdout.write("\x1b[2J");
		scheduleRender();
	}
}

function changeApiKey() {
	return lineSession("Change API key", async (rl) => {
		process.stdout.write("  " + col("gray", "Create one at " + C.CREDENTIALS_URL + " (asset:write).") + "\n");
		const key = await askApiKey(rl);
		if (!key) return flash("Cancelled. API key unchanged.", "warn");
		runtime.updateConfig({ apiKey: key });
		flash("✓ API key updated.", "ok");
	});
}

function changeCreator() {
	return lineSession("Change where icons upload", async (rl) => {
		const cr = await askCreator(rl);
		if (!cr) return flash("Cancelled. Creator unchanged.", "warn");
		runtime.updateConfig(cr);
		flash("✓ Now uploading to " + creatorPhrase(runtime.cfg) + ".", "ok");
	});
}

function setupUploading() {
	return lineSession("Set up uploading to Roblox", async (rl) => {
		process.stdout.write("  1. Create an Open Cloud API key: " + col("cyan", C.CREDENTIALS_URL) + "\n");
		process.stdout.write("     " + col("gray", "Add the \"Assets\" API, tick asset:write, set IP to 0.0.0.0/0.") + "\n\n");
		const key = await askApiKey(rl);
		if (!key) return flash("Cancelled. Still saving PNGs only.", "warn");
		process.stdout.write("\n  2. Where should icons be uploaded?\n");
		const cr = await askCreator(rl);
		if (!cr) return flash("Cancelled. Still saving PNGs only.", "warn");
		runtime.updateConfig(Object.assign({ apiKey: key }, cr));
		flash("✓ Uploading is on. Sending to " + creatorPhrase(runtime.cfg) + ".", "ok");
	});
}

async function changeSaveFolder() {
	ui.mode = "busy";
	flash("Opening a folder chooser… (a window should appear)", "info");
	const res = await files.pickFolderNative(runtime.saveDir(), "Choose where PixelForge saves PNGs");
	ui.mode = "menu";
	if (res.path) return applySaveDir(res.path);
	if (res.unavailable) {
		return lineSession("Change save folder", async (rl) => {
			process.stdout.write("  " + col("gray", "Current: " + runtime.saveDir()) + "\n");
			const v = await ask(rl, "  New folder (absolute path, or Enter to cancel): ");
			if (!v) return flash("Cancelled. Save folder unchanged.", "warn");
			const dir = v.replace(/^~(?=$|[\/\\])/, os.homedir());
			if (!path.isAbsolute(dir)) return flash("Please enter an absolute path.", "warn");
			applySaveDir(dir);
		});
	}
	flash("Cancelled. Save folder unchanged.", "warn");
}

function applySaveDir(dir) {
	dir = dir.replace(/[\/\\]+$/, "") || dir;
	runtime.updateConfig({ saveDir: dir });
	flash("✓ Saving PNGs to " + dir, "ok");
}

// ---------- input ----------

function onMouse(button, x, y, release) {
	if (release || button & 32 || button & 64) return; // only presses (no drags/wheel)
	if ((button & 3) !== 0) return; // left button
	const hit = ui.regions.find((r) => r.row === y && x >= r.x1 && x <= r.x2);
	if (hit) runAction(hit.run);
}

function runAction(run) {
	if (!run || ui.mode !== "menu") return;
	Promise.resolve().then(run).catch((err) => flash(String(err && err.message ? err.message : err), "error"));
	scheduleRender();
}

function onData(data) {
	if (ui.mode === "prompt") return;
	let s = String(data);
	while (s.length) {
		let m;
		if ((m = /^\x1b\[<(\d+);(\d+);(\d+)([Mm])/.exec(s))) {
			onMouse(Number(m[1]), Number(m[2]), Number(m[3]), m[4] === "m");
		} else if ((m = /^\x1b\[(Z|C|D)/.exec(s))) {
			const i = TABS.findIndex((t) => t.id === ui.tab);
			setTab(TABS[(i + (m[1] === "C" ? 1 : TABS.length - 1)) % TABS.length].id);
		} else if ((m = /^\x1b\[[0-9;]*[A-Za-z~]|^\x1b./.exec(s))) {
			// other escape sequences: ignore
		} else {
			m = [s[0]];
			const ch = s[0];
			if (ch === "\x03" || (ch === "q" && ui.mode === "menu")) return quit();
			if (ch === "\t") {
				const i = TABS.findIndex((t) => t.id === ui.tab);
				setTab(TABS[(i + 1) % TABS.length].id);
			} else if (ui.mode === "menu") {
				runAction(ui.keys.get(ch.toLowerCase()));
			}
		}
		s = s.slice(m[0].length);
	}
}

function restoreTerminal() {
	try { process.stdin.setRawMode(false); } catch (_) {}
	setMouse(false);
	process.stdout.write("\x1b[?25h" + SGR.reset + "\x1b[?1049l");
}

function quit() {
	if (runtime.interactive) restoreTerminal();
	console.log("\n  " + col("orange", "PixelForge Uploader closed.") + " See you next time.\n");
	if (ui.server) { try { ui.server.close(); } catch (_) {} }
	process.exit(0);
}

// ---------- first-run setup ----------

async function runSetup() {
	process.stdout.write("\x1b[H\x1b[2J\n  " + col("orange", "◆ ") + bold("Welcome to the PixelForge Uploader") + "\n");
	process.stdout.write("  " + col("gray", "─".repeat(termWidth() - 2)) + "\n\n");
	process.stdout.write("  This little app takes the icons you capture in Studio and either\n");
	process.stdout.write("  saves them as PNG files on your computer or uploads them to Roblox.\n");
	process.stdout.write("  It also lets AI tools (Claude Code, Cursor, Codex) drive PixelForge.\n\n");
	process.stdout.write("  " + col("gray", "Saving works right away. Uploading needs a free Open Cloud key.") + "\n\n");
	const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
	try {
		const want = (await ask(rl, "  Set up uploading to Roblox now? You can skip and just save PNGs. [Y/n]: ")).toLowerCase();
		if (want === "n" || want === "no") return {};
		process.stdout.write("\n  " + bold("1.") + " Create an Open Cloud API key here:\n");
		process.stdout.write("     " + col("cyan", link(C.CREDENTIALS_URL)) + "\n");
		process.stdout.write("     " + col("gray", "Add the \"Assets\" API, tick asset:write, set IP to 0.0.0.0/0.") + "\n\n");
		const key = await askApiKey(rl);
		if (!key) return {};
		process.stdout.write("\n  " + bold("2.") + " Where should your icons be uploaded?\n");
		let cr = null;
		while (!cr) cr = await askCreator(rl);
		return Object.assign({ apiKey: key }, cr);
	} finally {
		rl.close();
	}
}

// ---------- entry ----------

async function run(opts) {
	opts = opts || {};
	runtime.interactive = !!(process.stdin.isTTY && process.stdout.isTTY);
	runtime.cfg = opts.reconfigure ? null : runtime.loadConfig();
	if (!runtime.cfg) {
		if (runtime.interactive) {
			runtime.saveConfig(Object.assign(runtime.loadConfig() || {}, await runSetup()));
		} else {
			console.log("Uploading isn't set up (no API key): running in save-only mode.");
			console.log("To enable uploading, run this in a terminal, or set PIXELFORGE_API_KEY and PIXELFORGE_CREATOR_ID.");
			runtime.cfg = {};
		}
	}
	try {
		ui.server = await listen();
	} catch (err) {
		if (err && err.code === "EADDRINUSE") {
			const info = await client.ping();
			console.error("\n  " + (info
				? (info.mode === "headless"
					? "PixelForge is already running in the background (your AI tool started it), so Studio and agents are connected."
					: "The PixelForge Uploader is already running in another window.")
				: "Port " + C.PORT + " is already in use by another program.") + "\n");
		} else {
			console.error("\n  Server error:", err);
		}
		process.exit(1);
	}
	process.on("SIGINT", quit);
	process.on("SIGTERM", quit);
	if (!runtime.interactive) {
		console.log("PixelForge Uploader running on http://localhost:" + C.PORT);
		console.log(runtime.canUpload()
			? "Uploading to " + creatorPhrase(runtime.cfg) + ". Leave this window open."
			: "Save-only mode (uploading not set up). Saving PNGs to " + runtime.saveDir() + ". Leave this window open.");
		return;
	}
	ui.mouse = !process.env.PIXELFORGE_NO_MOUSE && !(runtime.cfg.tui && runtime.cfg.tui.mouse === false);
	process.stdout.write("\x1b[?1049h\x1b[2J");
	if (ui.mouse) setMouse(true);
	process.on("exit", () => { try { setMouse(false); process.stdout.write("\x1b[?25h\x1b[?1049l"); } catch (_) {} });
	try { process.stdin.setRawMode(true); } catch (_) {}
	process.stdin.setEncoding("utf8");
	process.stdin.resume();
	process.stdin.on("data", onData);
	process.stdout.on("resize", () => { process.stdout.write("\x1b[2J"); scheduleRender(); });
	runtime.on("change", scheduleRender);
	runtime.on("approval", () => {
		process.stdout.write("\x07");
		flash("An agent is waiting for your OK (y / s / n).", "agent");
	});
	// Keep "x ago" labels fresh.
	setInterval(scheduleRender, 15000).unref();
	render();
}

module.exports = { run, visibleLength, screen };
