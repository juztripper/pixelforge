#!/usr/bin/env node
// PixelForge Uploader - local helper.
//
// A Creator-Store plugin can't upload an asset itself (no CreateAssetAsync, and
// HttpService can't reach apis.roblox.com), and routing through a REMOTE proxy
// gets it disabled for "Misusing Roblox Systems". But a plugin CAN talk to
// localhost. So the plugin sends the captured image here and this server does
// everything Roblox-related:
// it holds the API key, encodes the PNG, and uploads via Open Cloud from the
// user's own machine. The plugin itself stores no key and references no Roblox
// API - it only POSTs raw pixels to localhost. It can also write the encoded
// PNG straight to a folder on disk (the /save route) for offline use.
//
// Zero dependencies: plain Node http/https/zlib (+ readline/child_process for
// the friendly terminal UI). The UI is hand-rolled ANSI so there's nothing to
// npm-install: `npx pixelforge-uploader` just runs.
//
// Config (API key + creator) is collected once, interactively, and saved to
//   ~/.pixelforge-uploader/config.json
// (override with env PIXELFORGE_API_KEY / PIXELFORGE_CREATOR_TYPE /
// PIXELFORGE_CREATOR_ID; re-run setup with `node src.js reconfigure`). The setup
// is optional: skip it to run "save-only" (the /save route needs no key), and
// add uploading later from the dashboard. When running in a real terminal it
// shows a live dashboard with single-key commands to change the key, switch
// creator, test the key, etc. without restarting.
//
// Transport from the plugin (the plugin depends on this exactly):
//   POST http://127.0.0.1:<PORT>/upload
//     headers: x-pf-width, x-pf-height, x-pf-name (ASCII fallback),
//              x-pf-name-b64 (optional UTF-8 name encoded as base64)
//     body:    raw RGBA bytes (width*height*4)
//   -> 200 { imageId } | { error }
//   POST http://127.0.0.1:<PORT>/save  (same headers + body)
//   -> 200 { path }    | { error }    -- writes the PNG to disk instead
//   GET /ping -> { ok, app, version, protocolVersion, packageVersion,
//                  configured, saveDir }

const http = require("http");
const https = require("https");
const zlib = require("zlib");
const fs = require("fs");
const os = require("os");
const path = require("path");
const readline = require("readline");
const PACKAGE_VERSION = require("./package.json").version;

const PORT = Number(process.env.PIXELFORGE_PORT || process.argv[3] || 34890);
const HOST = "127.0.0.1";
const PROTOCOL_VERSION = "7";
const MIN_IMAGE_DIMENSION = 1;
const MAX_IMAGE_DIMENSION = 4096;
const MAX_BATCH_ITEMS = 256;
const MAX_REQUEST_BYTES = 256 * 1024 * 1024;
const ROBLOX_REQUEST_TIMEOUT_MS = 45000;
const CONFIG_DIR = path.join(os.homedir(), ".pixelforge-uploader");
const CONFIG_FILE = path.join(CONFIG_DIR, "config.json");
// Where "Save PNG" writes files. Overridable from the dashboard (saved on cfg).
const DEFAULT_SAVE_DIR = path.join(os.homedir(), "Pictures", "PixelForge");

const ASSETS_URL = "https://apis.roblox.com/assets/v1/assets";
const OPERATION_URL = "https://apis.roblox.com/assets/v1/operations/";
const POLL_INTERVAL_MS = 1500;
const POLL_MAX_ATTEMPTS = 30;
const CREDENTIALS_URL = "https://create.roblox.com/dashboard/credentials";

// ---------- terminal styling (zero-dep ANSI) ----------

// Only style when we're attached to a real terminal, and honour NO_COLOR.
const useColor = !!process.stdout.isTTY && !process.env.NO_COLOR;
const C = {
	reset: "\x1b[0m", bold: "\x1b[1m", dim: "\x1b[2m",
	green: "\x1b[32m", red: "\x1b[31m", yellow: "\x1b[33m",
	cyan: "\x1b[36m", gray: "\x1b[90m", orange: "\x1b[38;5;214m",
};
const CLEAR = "\x1b[2J\x1b[3J\x1b[H"; // clear screen + scrollback + home
const HIDE_CURSOR = "\x1b[?25l";
const SHOW_CURSOR = "\x1b[?25h";

const paint = (code, s) => (useColor ? code + s + C.reset : String(s));
const col = (name, s) => paint(C[name] || "", s);
const bold = (s) => paint(C.bold, s);
const stripAnsi = (s) => String(s).replace(/\x1b\[[0-9;]*m/g, "");

function termWidth() {
	return Math.max(44, Math.min((process.stdout.columns || 60) - 2, 66));
}

function maskKey(k) {
	if (!k) return "(none yet)";
	const s = String(k);
	return s.length <= 4 ? "••••" : "••••••••" + s.slice(-4);
}

function creatorPhrase(cfg) {
	if (!cfg || !cfg.creatorId) return "(not set up)";
	return (cfg.creatorType === "group" ? "group " : "your account ") + cfg.creatorId;
}

// Uploading needs both a key and a creator. Saving PNGs needs neither, so the
// server happily runs "save-only" with cfg lacking these (or no cfg at all).
function canUpload() {
	return !!(cfg && cfg.apiKey && cfg.creatorId);
}

// ---------- runtime state ----------

let cfg = null;            // current config (may be swapped live from the menu)
let server = null;
let interactive = false;   // true only when both stdin and stdout are a TTY
let uiMode = "plain";      // "plain" | "menu" | "busy" | "prompt"
let uploadCount = 0;
let saveCount = 0;
const logLines = [];       // recent activity shown in the dashboard

// Batch progress (set by /batch-start, cleared by /batch-end or timeout)
let batch = null; // { name, total, done, saved, uploaded, failed, t0, timer }

function log(msg) {
	const ts = new Date().toTimeString().slice(0, 5);
	logLines.push(col("gray", ts) + "  " + msg);
	while (logLines.length > 8) logLines.shift();
	if (uiMode === "menu" || uiMode === "busy") renderDashboard();
	else if (!interactive) console.log(stripAnsi(ts + "  " + msg));
	// uiMode === "prompt": hold off, the prompt owns the screen; it renders after.
}

function batchTick(kind) {
	if (!batch) return;
	batch.done++;
	if (kind === "save") batch.saved++;
	else if (kind === "upload") batch.uploaded++;
	else if (kind === "fail") batch.failed++;
	if (interactive) renderDashboard();
}

function batchEnd() {
	if (!batch) return;
	if (batch.timer) clearTimeout(batch.timer);
	const b = batch;
	batch = null;
	const elapsed = ((Date.now() - b.t0) / 1000).toFixed(1);
	const parts = [];
	if (b.saved) parts.push(b.saved + " saved");
	if (b.uploaded) parts.push(b.uploaded + " uploaded");
	if (b.failed) parts.push(b.failed + " failed");
	log(col("green", "✓ ") + bold("Batch \"" + b.name + "\"") + col("gray", ": " + parts.join(", ") + " in " + elapsed + "s"));
}

// ---------- config ----------

function loadConfig() {
	if (process.env.PIXELFORGE_API_KEY && process.env.PIXELFORGE_CREATOR_ID) {
		return {
			apiKey: process.env.PIXELFORGE_API_KEY,
			creatorType: process.env.PIXELFORGE_CREATOR_TYPE === "group" ? "group" : "user",
			creatorId: process.env.PIXELFORGE_CREATOR_ID,
		};
	}
	try {
		const c = JSON.parse(fs.readFileSync(CONFIG_FILE, "utf8"));
		// Any saved object counts as "set up" so we don't re-run the wizard --
		// including a save-only config that has no apiKey/creator yet.
		if (c && typeof c === "object") {
			if (c.creatorType !== undefined) c.creatorType = c.creatorType === "group" ? "group" : "user";
			return c;
		}
	} catch (_) {}
	return null;
}

function saveConfig(c) {
	fs.mkdirSync(CONFIG_DIR, { recursive: true });
	fs.writeFileSync(CONFIG_FILE, JSON.stringify(c, null, 2), { mode: 0o600 });
}

// The folder "Save PNG" writes to. Env var wins (matches the API-key/creator
// overrides), then the dashboard-set cfg value, then the default.
function saveDir() {
	return process.env.PIXELFORGE_SAVE_DIR || (cfg && cfg.saveDir) || DEFAULT_SAVE_DIR;
}

// ---------- the dashboard ----------

function renderDashboard() {
	if (!interactive) return;
	const W = termWidth();
	const rule = col("gray", "─".repeat(W));
	const row = (label, value) => "  " + col("gray", label.padEnd(11)) + value;

	const out = [CLEAR + HIDE_CURSOR, ""];
	out.push("  " + col("orange", "◆ ") + bold("PixelForge Uploader"));
	out.push("  " + rule);

	if (batch) {
		// Dedicated batch view: progress only, no menu
		out.push("");
		out.push("  " + bold("Batch Export") + col("gray", ":  ") + col("cyan", batch.name));
		out.push("");
		const pct = batch.total > 0 ? batch.done / batch.total : 0;
		const barW = Math.max(10, W - 4);
		const filled = Math.round(pct * barW);
		const bar = col("green", "█".repeat(filled)) + col("gray", "░".repeat(barW - filled));
		out.push("  " + bar);
		out.push("");
		const countStr = batch.done + " / " + batch.total + " steps";
		const parts = [countStr];
		if (batch.saved) parts.push(col("cyan", batch.saved + " saved"));
		if (batch.uploaded) parts.push(col("green", batch.uploaded + " uploaded"));
		if (batch.failed) parts.push(col("red", batch.failed + " failed"));
		if (batch.done > 0 && batch.done < batch.total) {
			const elapsed = (Date.now() - batch.t0) / 1000;
			const eta = Math.ceil(elapsed / batch.done * (batch.total - batch.done));
			parts.push(col("gray", "~" + eta + "s left"));
		}
		out.push("  " + parts.join(col("gray", "  ·  ")));
		out.push("");
		out.push("  " + rule);
		if (logLines.length) {
			for (const l of logLines) out.push("    " + l);
		}
		out.push("");
	} else {
		// Normal dashboard with status + menu
		out.push("");
		out.push(row("Status", col("green", "● running") + (canUpload() ? "" : col("gray", "  (save-only)"))));
		out.push(row("Address", col("cyan", "http://localhost:" + PORT)));
		out.push(row("Version", col("gray", "v" + PACKAGE_VERSION + "  (protocol " + PROTOCOL_VERSION + ")")));
		if (canUpload()) {
			out.push(row("Upload to", creatorPhrase(cfg)));
			out.push(row("API key", col("gray", maskKey(cfg && cfg.apiKey))));
		}
		out.push(row("Save to", col("gray", saveDir())));
		out.push(row("Session", uploadCount + " uploaded · " + saveCount + " saved"));
		out.push("");
		out.push("  " + rule);
		out.push("  " + bold("What would you like to do?"));
		out.push("");
		for (const it of menuItems()) {
			out.push("    " + col("orange", it.k) + col("gray", "  ") + it.label);
		}
		out.push("  " + rule);
		if (logLines.length) {
			out.push("  " + bold("Recent"));
			for (const l of logLines) out.push("    " + l);
		} else {
			out.push("  " + col("gray", "Waiting for icons from Studio. Leave this window open."));
		}
		out.push("");
	}
	process.stdout.write(out.join("\n") + "\n");
}

// ---------- interactive prompts (shared by setup + the live menu) ----------

// Reads a line of input. Loops on bad input; Enter on its own returns null so
// callers can treat empty as "cancel / keep current".
async function askApiKey(ask) {
	while (true) {
		const v = await ask("  Paste your API key (or press Enter to cancel): ");
		if (!v) return null;
		if (v.length < 10) { console.log("  " + col("yellow", "That looks too short. Paste the whole key.")); continue; }
		return v;
	}
}

async function askCreator(ask) {
	const t = await ask("  Upload to (1) your account or (2) a group? [1/2]: ");
	if (t === "") return null;
	const creatorType = t === "2" ? "group" : "user";
	while (true) {
		const id = await ask("  Enter the " + (creatorType === "group" ? "group" : "account") + " id (numbers only): ");
		if (!id) return null;
		if (/^\d+$/.test(id)) return { creatorType, creatorId: id };
		console.log("  " + col("yellow", "Please enter digits only (the numeric id)."));
	}
}

// Runs `fn` with a line-reading prompt while the dashboard is paused. Restores
// the dashboard (and raw key handling) afterwards no matter what.
async function lineSession(fn) {
	uiMode = "prompt";
	if (interactive) { try { process.stdin.setRawMode(false); } catch (_) {} }
	process.stdout.write(SHOW_CURSOR);
	const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
	const ask = (q) => new Promise((r) => rl.question(q, (a) => r(a.trim())));
	try {
		return await fn(ask);
	} finally {
		rl.close();
		if (interactive) {
			try { process.stdin.setRawMode(true); } catch (_) {}
			process.stdin.resume();
		}
		uiMode = "menu";
		renderDashboard();
	}
}

// ---------- first-run setup wizard ----------

async function runSetup() {
	if (interactive) process.stdout.write(CLEAR + SHOW_CURSOR);
	const W = termWidth();
	process.stdout.write("\n");
	process.stdout.write("  " + col("orange", "◆ ") + bold("Welcome to the PixelForge Uploader") + "\n");
	process.stdout.write("  " + col("gray", "─".repeat(W)) + "\n\n");
	process.stdout.write("  This little server takes the icons you capture in Studio and either\n");
	process.stdout.write("  saves them as PNG files on your computer or uploads them to Roblox.\n\n");
	process.stdout.write("  " + col("gray", "Saving works right away. Uploading needs a free Open Cloud key.") + "\n\n");

	const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
	const ask = (q) => new Promise((r) => rl.question(q, (a) => r(a.trim())));

	// Persist + announce save-only mode (an empty config, no key/creator). The
	// user can add uploading later from the dashboard with `k`/`c`.
	const saveOnly = (note) => {
		const next = {};
		saveConfig(next);
		process.stdout.write("\n  " + col("green", "✓ Ready to save PNGs.") + " " + col("gray", note) + "\n");
		return next;
	};

	const wantUpload = (await ask("  Set up uploading to Roblox now? You can skip and just save PNGs. [Y/n]: ")).toLowerCase();
	if (wantUpload === "n" || wantUpload === "no") {
		rl.close();
		return saveOnly("Choose \"Set up uploading\" in the window to add it anytime.");
	}

	process.stdout.write("\n  " + bold("1.") + " Create an Open Cloud API key here:\n");
	process.stdout.write("     " + col("cyan", CREDENTIALS_URL) + "\n");
	process.stdout.write("     " + col("gray", 'Add the "Assets" API, tick asset:write, set IP to 0.0.0.0/0.') + "\n\n");

	const key = await askApiKey(ask);
	if (!key) {
		rl.close();
		return saveOnly("Skipped the key. Choose \"Set up uploading\" to add it later.");
	}

	process.stdout.write("\n  " + bold("2.") + " Where should your icons be uploaded?\n");
	let cr;
	while (true) {
		cr = await askCreator(ask);
		if (cr) break;
		process.stdout.write("  " + col("gray", "(Pick 1 or 2, then enter the numeric id.)") + "\n");
	}

	process.stdout.write("\n  " + bold("Does this look right?") + "\n");
	process.stdout.write("    API key    " + col("gray", maskKey(key)) + "\n");
	process.stdout.write("    Upload to  " + (cr.creatorType === "group" ? "group " : "your account ") + cr.creatorId + "\n\n");
	const ok = (await ask("  Save and start? [Y/n]: ")).toLowerCase();
	rl.close();

	if (ok === "n" || ok === "no") {
		process.stdout.write("\n  " + col("gray", "No problem, let's go again.") + "\n");
		return runSetup();
	}

	const next = { apiKey: key, creatorType: cr.creatorType, creatorId: cr.creatorId };
	saveConfig(next);
	process.stdout.write("\n  " + col("green", "✓ Saved.") + " " + col("gray", "(" + CONFIG_FILE + ")") + "\n");
	return next;
}

// ---------- live menu actions ----------

function changeApiKey() {
	return lineSession(async (ask) => {
		process.stdout.write("\n  " + bold("Change API key") + "\n");
		process.stdout.write("  " + col("gray", "Create one at " + CREDENTIALS_URL + " (asset:write).") + "\n");
		const key = await askApiKey(ask);
		if (!key) { log(col("yellow", "Cancelled. API key unchanged.")); return; }
		cfg = Object.assign({}, cfg, { apiKey: key });
		saveConfig(cfg);
		log(col("green", "✓ API key updated."));
	});
}

function changeCreator() {
	return lineSession(async (ask) => {
		process.stdout.write("\n  " + bold("Change where icons upload") + "\n");
		const cr = await askCreator(ask);
		if (!cr) { log(col("yellow", "Cancelled. Creator unchanged.")); return; }
		cfg = Object.assign({}, cfg, cr);
		saveConfig(cfg);
		log(col("green", "✓ Now uploading to " + creatorPhrase(cfg) + "."));
	});
}

// Turn save-only into upload mode: ask for the key + creator in one go.
function setupUploading() {
	return lineSession(async (ask) => {
		process.stdout.write("\n  " + bold("Set up uploading to Roblox") + "\n");
		process.stdout.write("  " + col("gray", "Create an asset:write key at " + CREDENTIALS_URL + ".") + "\n");
		const key = await askApiKey(ask);
		if (!key) { log(col("yellow", "Cancelled. Still in save-only mode.")); return; }
		const cr = await askCreator(ask);
		if (!cr) { log(col("yellow", "Cancelled. Still in save-only mode.")); return; }
		cfg = Object.assign({}, cfg, { apiKey: key, creatorType: cr.creatorType, creatorId: cr.creatorId });
		saveConfig(cfg);
		log(col("green", "✓ Uploading is on. Sending to " + creatorPhrase(cfg) + "."));
	});
}

function applySaveDir(dir) {
	dir = dir.replace(/[\/\\]+$/, "") || dir; // drop any trailing slash
	cfg = Object.assign({}, cfg, { saveDir: dir });
	saveConfig(cfg);
	log(col("green", "✓ Saving PNGs to " + dir));
}

// Open the OS native folder chooser (Finder/Explorer) so the user clicks a
// folder instead of typing a path. Resolves { path } on pick, { cancelled } if
// they closed it, or { unavailable } if the platform has no chooser available.
function pickFolderNative() {
	return new Promise((resolve) => {
		const cp = require("child_process");
		const current = saveDir();
		const prompt = "Choose where PixelForge saves PNGs";
		let cmd, args;
		if (process.platform === "darwin") {
			const def = fs.existsSync(current) ? ' default location (POSIX file "' + current.replace(/"/g, '\\"') + '")' : "";
			cmd = "osascript";
			args = ["-e", 'POSIX path of (choose folder with prompt "' + prompt + '"' + def + ")"];
		} else if (process.platform === "win32") {
			// Shell.Application COM picker: works without WinForms/STA quirks.
			cmd = "powershell";
			args = ["-NoProfile", "-Command",
				"$s=New-Object -ComObject Shell.Application; $f=$s.BrowseForFolder(0,'" + prompt + "',0); if($f -ne $null){[Console]::Out.Write($f.Self.Path)}"];
		} else {
			cmd = "zenity"; // best-effort on Linux; ENOENT below falls back to typing
			args = ["--file-selection", "--directory", "--title=" + prompt];
		}
		let out = "";
		let child;
		try {
			child = cp.spawn(cmd, args);
		} catch (_) {
			return resolve({ unavailable: true });
		}
		child.on("error", () => resolve({ unavailable: true })); // command not found
		if (child.stdout) child.stdout.on("data", (d) => (out += d));
		child.on("close", () => {
			const picked = out.trim();
			resolve(picked ? { path: picked } : { cancelled: true });
		});
	});
}

async function changeSaveFolder() {
	uiMode = "busy";
	log(col("cyan", "→ Opening a folder chooser…") + col("gray", " (a window should appear)"));
	const res = await pickFolderNative();
	uiMode = "menu";
	if (res.path) { applySaveDir(res.path); return; }
	if (res.unavailable) return changeSaveFolderTyped(); // no native chooser here
	log(col("yellow", "Cancelled. Save folder unchanged."));
}

// Fallback for systems without a native chooser: type/paste an absolute path.
function changeSaveFolderTyped() {
	return lineSession(async (ask) => {
		process.stdout.write("\n  " + bold("Change save folder") + "\n");
		process.stdout.write("  " + col("gray", "Current: " + saveDir()) + "\n");
		const v = await ask("  New folder (absolute path, or Enter to cancel): ");
		if (!v) { log(col("yellow", "Cancelled. Save folder unchanged.")); return; }
		// Expand a leading ~ to the home directory; require an absolute path.
		const dir = v.replace(/^~(?=$|[\/\\])/, os.homedir());
		if (!path.isAbsolute(dir)) { log(col("yellow", "Please enter an absolute path.")); return; }
		applySaveDir(dir);
	});
}

// Open the configured destination only when the user explicitly asks. Saving
// itself stays silent so repeated exports never steal focus or create windows.
function openSaveFolder() {
	const dir = saveDir();
	try {
		fs.mkdirSync(dir, { recursive: true });
		const cp = require("child_process");
		let child;
		if (process.platform === "darwin") {
			child = cp.spawn("open", [dir], { detached: true, stdio: "ignore" });
		} else if (process.platform === "win32") {
			child = cp.spawn("explorer", [dir], { detached: true, stdio: "ignore" });
		} else {
			child = cp.spawn("xdg-open", [dir], { detached: true, stdio: "ignore" });
		}
		child.once("spawn", () => log(col("green", "Opened save folder: " + dir)));
		child.on("error", (err) => log(col("red", "Could not open the save folder: " + err.message)));
		child.unref();
	} catch (err) {
		log(col("red", "Could not open the save folder: " + (err && err.message ? err.message : err)));
	}
}

// Non-destructive key check: Open Cloud authenticates before it validates the
// request body, so a junk request reveals whether the key is accepted without
// ever creating an asset. 401/403 => bad key; anything else => key recognised.
async function testKey() {
	if (!cfg || !cfg.apiKey) {
		log(col("yellow", "No API key set yet."));
		return;
	}
	uiMode = "busy";
	log(col("cyan", "→ Checking your API key with Roblox..."));
	try {
		const resp = await robloxRequest("POST", ASSETS_URL, {
			"x-api-key": cfg.apiKey,
			"Content-Type": "application/json",
			"Content-Length": 2,
		}, Buffer.from("{}"));
		if (resp.status === 401 || resp.status === 403) {
			log(col("red", "✗ Roblox rejected the key (HTTP " + resp.status + "). Check asset:write and the IP setting."));
		} else {
			log(col("green", "✓ Roblox accepted your key. You're ready to upload."));
		}
	} catch (e) {
		log(col("red", "✗ Couldn't reach Roblox: " + (e && e.message ? e.message : e)));
	} finally {
		uiMode = "menu";
		renderDashboard();
	}
}

function quit() {
	if (interactive) {
		try { process.stdin.setRawMode(false); } catch (_) {}
		process.stdout.write(SHOW_CURSOR + C.reset);
	}
	process.stdout.write("\n");
	console.log("  " + col("orange", "PixelForge Uploader closed.") + " See you next time.\n");
	if (server) { try { server.close(); } catch (_) {} }
	process.exit(0);
}

// The live menu, numbered and adapted to the mode. Upload-only actions are
// hidden in save-only so the screen only ever shows what's relevant.
function menuItems() {
	const items = [];
	if (canUpload()) {
		items.push({ k: "1", label: "Change API key", run: changeApiKey });
		items.push({ k: "2", label: "Change creator (account or group)", run: changeCreator });
		items.push({ k: "3", label: "Change save folder", run: changeSaveFolder });
		items.push({ k: "4", label: "Test API key", run: testKey });
	} else {
		items.push({ k: "1", label: "Set up uploading to Roblox", run: setupUploading });
		items.push({ k: "2", label: "Change save folder", run: changeSaveFolder });
	}
	items.push({ k: "o", label: "Open save folder", run: openSaveFolder });
	items.push({ k: "q", label: "Quit", run: quit });
	return items;
}

function handleMenuKey(name) {
	const item = menuItems().find((it) => it.k === name);
	if (item) return item.run();
	// anything else: ignore
}

function onKeypress(str, key) {
	if (key && key.ctrl && key.name === "c") return quit();
	if (uiMode !== "menu") return;
	const name = (key && key.name) || str;
	if (typeof name === "string") handleMenuKey(name.toLowerCase());
}

function attachMenu() {
	if (!interactive) return;
	readline.emitKeypressEvents(process.stdin);
	try { process.stdin.setRawMode(true); } catch (_) {}
	process.stdin.resume();
	process.stdin.on("keypress", onKeypress);
	uiMode = "menu";
	// The first paint comes from the server's listen callback once the port is
	// actually bound, so the dashboard never claims "running" prematurely.
}

// ---------- PNG encode (raw RGBA -> PNG, zlib) ----------

let CRC_TABLE;
function crc32(buf) {
	if (!CRC_TABLE) {
		CRC_TABLE = new Int32Array(256);
		for (let n = 0; n < 256; n++) {
			let c = n;
			for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
			CRC_TABLE[n] = c;
		}
	}
	let crc = -1;
	for (let i = 0; i < buf.length; i++) crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ buf[i]) & 0xff];
	return (crc ^ -1) >>> 0;
}

function pngChunk(type, data) {
	const len = Buffer.alloc(4);
	len.writeUInt32BE(data.length, 0);
	const t = Buffer.from(type, "ascii");
	const crc = Buffer.alloc(4);
	crc.writeUInt32BE(crc32(Buffer.concat([t, data])), 0);
	return Buffer.concat([len, t, data, crc]);
}

function encodePng(rgba, width, height) {
	const stride = width * 4;
	const raw = Buffer.alloc((stride + 1) * height);
	for (let y = 0; y < height; y++) {
		raw[y * (stride + 1)] = 0; // filter type 0 (none)
		rgba.copy(raw, y * (stride + 1) + 1, y * stride, y * stride + stride);
	}
	const ihdr = Buffer.alloc(13);
	ihdr.writeUInt32BE(width, 0);
	ihdr.writeUInt32BE(height, 4);
	ihdr[8] = 8;  // bit depth
	ihdr[9] = 6;  // color type RGBA
	return Buffer.concat([
		Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
		pngChunk("IHDR", ihdr),
		pngChunk("IDAT", zlib.deflateSync(raw, { level: 6 })),
		pngChunk("IEND", Buffer.alloc(0)),
	]);
}

// ---------- Open Cloud upload ----------

function robloxRequest(method, url, headers, bodyBuffer, timeoutMs) {
	return new Promise((resolve, reject) => {
		const u = new URL(url);
		const req = https.request({ method, hostname: u.hostname, path: u.pathname + u.search, headers }, (resp) => {
			const chunks = [];
			resp.on("data", (c) => chunks.push(c));
			resp.on("end", () => {
				const raw = Buffer.concat(chunks).toString("utf8");
				let json = null;
				try { json = JSON.parse(raw); } catch (_) {}
				resolve({ status: resp.statusCode, json, raw, headers: resp.headers });
			});
		});
		const deadlineTimer = setTimeout(() => req.destroy(new Error("Roblox request timed out.")), timeoutMs || ROBLOX_REQUEST_TIMEOUT_MS);
		req.on("close", () => clearTimeout(deadlineTimer));
		req.on("error", reject);
		req.setTimeout(timeoutMs || ROBLOX_REQUEST_TIMEOUT_MS, () => {
			req.destroy(new Error("Roblox request timed out after " + Math.round((timeoutMs || ROBLOX_REQUEST_TIMEOUT_MS) / 1000) + " seconds."));
		});
		if (bodyBuffer) req.write(bodyBuffer);
		req.end();
	});
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Open Cloud rate-limits (429), and occasionally returns a transient 5xx. A
// batch upload can hit those fast, so retry with backoff instead of hammering:
// honour Retry-After when Roblox sends it, otherwise grow the wait
// exponentially (with a little jitter) up to a cap. Gives up after maxAttempts
// and returns the last response so the caller can surface the real error.
async function robloxRequestRetry(method, url, headers, bodyBuffer, opts) {
	opts = opts || {};
	const maxAttempts = opts.maxAttempts || 5;
	const request = opts.request || robloxRequest;
	const wait = opts.sleep || sleep;
	const random = opts.random || Math.random;
	const report = opts.log || log;
	for (let attempt = 1; ; attempt++) {
		if (opts.deadline && Date.now() >= opts.deadline) throw new Error("Upload timed out. Check Roblox before retrying an accepted image.");
		const started = Date.now();
		if (opts.onStage) opts.onStage("sending", { attempt });
		const timeout = opts.deadline ? Math.max(1, Math.min(opts.timeoutMs || ROBLOX_REQUEST_TIMEOUT_MS, opts.deadline - Date.now())) : opts.timeoutMs;
		const resp = await request(method, url, headers, bodyBuffer, timeout);
		if (opts.onResponse) opts.onResponse({ attempt, httpStatusClass: Math.floor(resp.status / 100), elapsedMs: Date.now() - started });
		const retryable = resp.status === 429 || (resp.status >= 500 && resp.status <= 599);
		if (!retryable || attempt >= maxAttempts) return resp;
		const header = resp.headers && resp.headers["retry-after"];
		const retryAfter = Number.isFinite(Number(header)) ? Number(header) : (Date.parse(header) - Date.now()) / 1000;
		let waitMs;
		if (Number.isFinite(retryAfter) && retryAfter > 0) {
			waitMs = Math.min(retryAfter * 1000, 60000);
		} else {
			waitMs = Math.min(1000 * 2 ** (attempt - 1), 30000) + Math.floor(random() * 400);
		}
		const why = resp.status === 429 ? "Rate limited by Roblox" : "Roblox returned " + resp.status;
		report(col("yellow", "⏳ " + why + "; waiting " + Math.round(waitMs / 1000) + "s (" + attempt + "/" + (maxAttempts - 1) + ")…"));
		if (opts.deadline && Date.now() + waitMs >= opts.deadline) throw new Error("Upload timed out during Roblox retry. Try again later.");
		if (opts.onRetry) opts.onRetry(waitMs);
		if (opts.onStage) opts.onStage("retrying", { attempt, waitMs, reason: resp.status === 429 ? "rate-limit" : "service" });
		await wait(waitMs);
	}
}

async function uploadImage(c, name, pngBuffer, options = {}) {
	const deadline = options.deadline || Date.now() + 8 * 60 * 1000;
	const metrics = options.metrics || {};
	const onStage = options.onStage || (() => {});
	const request = options.request || robloxRequest;
	const wait = options.sleep || sleep;
	const creator = c.creatorType === "group" ? { groupId: Number(c.creatorId) } : { userId: Number(c.creatorId) };
	const meta = JSON.stringify({ assetType: "Image", displayName: name || "Icon", description: "Created with PixelForge", creationContext: { creator } });
	const boundary = "----PixelForgeUploader" + Date.now().toString(16);
	const CRLF = "\r\n";
	const pre = Buffer.from(
		`--${boundary}${CRLF}Content-Disposition: form-data; name="request"${CRLF}Content-Type: application/json${CRLF}${CRLF}${meta}${CRLF}` +
		`--${boundary}${CRLF}Content-Disposition: form-data; name="fileContent"; filename="icon.png"${CRLF}Content-Type: image/png${CRLF}${CRLF}`, "utf8");
	const body = Buffer.concat([pre, pngBuffer, Buffer.from(`${CRLF}--${boundary}--${CRLF}`, "utf8")]);

	const post = await robloxRequestRetry("POST", ASSETS_URL, {
		"x-api-key": c.apiKey,
		"Content-Type": "multipart/form-data; boundary=" + boundary,
		"Content-Length": body.length,
	}, body, {
		request, sleep: wait, deadline, onStage,
		onRetry: ms => { metrics.retryMs = (metrics.retryMs || 0) + ms; },
		log: options.log || log,
		onResponse: (r) => { metrics.attemptCount = r.attempt; metrics.httpStatusClass = r.httpStatusClass; metrics.postMs = (metrics.postMs || 0) + r.elapsedMs; },
	});
	metrics.retryMs = metrics.retryMs || 0;

	if (post.status === 401 || post.status === 403) {
		throw new Error("API key rejected (HTTP " + post.status + "). Check asset:write and that it matches the creator.");
	}
	if (post.status !== 200 || !post.json) {
		throw new Error("Upload failed (HTTP " + post.status + "). Check the Uploader settings or try again later.");
	}

	const readId = (op) => {
		if (!op || op.done !== true) return null;
		if (op.error && op.error.message) throw new Error("Roblox rejected this asset. Check the image and creator permissions before retrying.");
		return op.response && op.response.assetId != null ? String(op.response.assetId) : null;
	};
	let id = readId(post.json);
	if (id) return id;
	const opId = (post.json.path || "").match(/operations\/(.+)$/);
	if (!opId) throw new Error("Upload accepted but no operation id returned.");
	onStage("processing", {});
	const pollStarted = Date.now();
	for (let i = 0; i < POLL_MAX_ATTEMPTS; i++) {
		if (Date.now() + POLL_INTERVAL_MS >= deadline) break;
		await wait(POLL_INTERVAL_MS);
		const poll = await robloxRequestRetry("GET", OPERATION_URL + opId[1], { "x-api-key": c.apiKey }, null, {
			request, sleep: wait, deadline, log: options.log || log,
			onRetry: ms => { metrics.retryMs = (metrics.retryMs || 0) + ms; },
			onResponse: r => { metrics.pollAttemptCount = (metrics.pollAttemptCount || 0) + 1; metrics.httpStatusClass = r.httpStatusClass; },
			onStage: (stage, data) => onStage(stage === "sending" ? "processing" : stage, data),
		});
		metrics.pollMs = Date.now() - pollStarted;
		if (poll.status === 401 || poll.status === 403) throw new Error("Roblox rejected the key while checking the image. Check creator permissions.");
		if (poll.status === 200 && poll.json) {
			id = readId(poll.json);
			if (id) return id;
		}
	}
	throw new Error("Timed out waiting for Roblox to finish processing the asset.");
}

// ---------- server ----------

function requestError(statusCode, message) {
	const err = new Error(message);
	err.statusCode = statusCode;
	return err;
}

function readBody(req, maxBytes) {
	const limit = maxBytes || MAX_REQUEST_BYTES;
	return new Promise((resolve, reject) => {
		const declared = Number(req.headers && req.headers["content-length"]);
		if (Number.isFinite(declared) && declared > limit) {
			req.resume();
			return reject(requestError(413, "Request is too large. PixelForge accepts at most " + Math.floor(limit / 1024 / 1024) + " MiB per request."));
		}
		const chunks = [];
		let total = 0;
		let settled = false;
		req.on("data", (c) => {
			if (settled) return;
			total += c.length;
			if (total > limit) {
				settled = true;
				chunks.length = 0;
				reject(requestError(413, "Request is too large. PixelForge accepts at most " + Math.floor(limit / 1024 / 1024) + " MiB per request."));
				return;
			}
			chunks.push(c);
		});
		req.on("end", () => {
			if (!settled) resolve(Buffer.concat(chunks, total));
		});
		req.on("error", reject);
		req.on("aborted", () => reject(requestError(400, "Image transfer was interrupted. Try again.")));
	});
}

function json(res, status, obj) {
	const b = JSON.stringify(obj);
	res.writeHead(status, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(b), "Cache-Control": "no-store" });
	res.end(b);
}

function validateDimensions(width, height) {
	if (!Number.isInteger(width) || !Number.isInteger(height)
		|| width < MIN_IMAGE_DIMENSION || height < MIN_IMAGE_DIMENSION
		|| width > MAX_IMAGE_DIMENSION || height > MAX_IMAGE_DIMENSION) {
		return "Image dimensions must be whole numbers from " + MIN_IMAGE_DIMENSION + " to " + MAX_IMAGE_DIMENSION + ".";
	}
	return null;
}

// Names travel in ASCII HTTP headers. New clients send UTF-8 as base64 while
// retaining the old plain header as a fallback for older helper versions.
function decodeTextHeader(headers, name, fallback) {
	const encoded = headers && headers[name + "-b64"];
	if (typeof encoded === "string" && encoded.length <= 8192
		&& encoded.length % 4 === 0 && /^[A-Za-z0-9+/]*={0,2}$/.test(encoded)) {
		try {
			const decoded = Buffer.from(encoded, "base64").toString("utf8");
			if (decoded && !decoded.includes("\uFFFD")) return decoded;
		} catch (_) {}
	}
	const plain = headers && headers[name];
	return typeof plain === "string" && plain !== "" ? plain : fallback;
}

// Turn an icon name into a safe single-segment filename. Strips path separators,
// reserved characters and control bytes so /save can never escape saveDir().
function safeFileName(name) {
	let s = String(name || "Icon").trim();
	s = s.replace(/[\/\\:*?"<>|\x00-\x1f]/g, "").replace(/^\.+/, "").replace(/[. ]+$/, "").trim();
	return normalizeSegment(s) || "Icon";
}

// Like safeFileName but for an optional single subfolder segment (mass exports
// drop their PNGs in a folder named after the export). Returns "" for missing
// or unusable input so /save just writes straight to saveDir(). Strips path
// separators so it can never escape saveDir().
function safeSubdir(name) {
	if (!name) return "";
	let s = String(name).replace(/[\/\\:*?"<>|\x00-\x1f]/g, "").replace(/^\.+/, "").replace(/[. ]+$/, "").trim();
	return normalizeSegment(s);
}

function normalizeSegment(s) {
	if (/^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i.test(s)) s = "_" + s;
	// Bound UTF-8 bytes without splitting an emoji or accent.
	let out = "";
	for (const character of s) { if (Buffer.byteLength(out + character) > 160) break; out += character; }
	return out;
}

function savePng(png, baseDir, subdir, name) {
	fs.mkdirSync(baseDir, { recursive: true });
	const base = fs.realpathSync(baseDir);
	const sub = safeSubdir(subdir);
	const dir = sub ? path.join(base, sub) : base;
	if (sub) {
		try { fs.mkdirSync(dir); } catch (err) { if (err.code !== "EEXIST") throw err; }
		if (fs.lstatSync(dir).isSymbolicLink() || fs.realpathSync(dir) !== dir) throw requestError(400, "Choose a folder inside the configured save location, not a linked folder.");
	}
	const stem = safeFileName(name);
	for (let i = 1; ; i++) {
		const output = path.join(dir, stem + (i === 1 ? "" : " (" + i + ")") + ".png");
		try { fs.writeFileSync(output, png, { flag: "wx" }); return output; }
		catch (err) { if (err.code !== "EEXIST") throw err; }
	}
}

// Save and upload are independent outcomes: a disk failure must not discard
// a valid upload, and an upload failure must not hide a successfully saved PNG.
async function exportPng(png, name, mode, options) {
	const result = { name, savedPath: null, imageId: null };
	if (mode === "save" || mode === "both") {
		try { result.savedPath = await options.save(png, name); }
		catch (err) { result.saveError = err.message || String(err); }
	}
	if (mode === "upload" || mode === "both") {
		try { result.imageId = await options.upload(png, name); }
		catch (err) { result.uploadError = err.message || String(err); }
	}
	const errors = [result.saveError && "Save failed: " + result.saveError, result.uploadError && "Upload failed: " + result.uploadError].filter(Boolean);
	if (errors.length) result.error = errors.join("; ");
	return result;
}

function batchExportOptions(sub) {
	return {
		save(png, name) {
			const output = savePng(png, saveDir(), sub, name);
			saveCount++;
			log(col("cyan", "↓ ") + name + col("gray", " → " + output));
			return output;
		},
		async upload(png, name) {
			if (!canUpload()) throw new Error("Uploading isn't set up. Choose Set up uploading in the Uploader.");
			const id = await uploadImage(cfg, name, png);
			uploadCount++;
			log(col("green", "✓ ") + name + col("gray", " → Image ") + col("cyan", id));
			return id;
		},
	};
}

// The job registry contains only progress/metrics. Receipt is reserved before
// reading pixels, and encoding drops its raw buffer before awaiting Roblox.
function createUploadJobs(options = {}) {
	const jobs = new Map();
	const receiving = new Set();
	const now = options.now || Date.now;
	const upload = options.upload || uploadImage;
	const getConfig = options.getConfig || (() => cfg);
	const ttl = options.ttlMs || 10 * 60 * 1000;
	const maxActive = options.maxActive || 2;
	const maxRecords = options.maxRecords || 64;
	let active = 0;
	function prune() {
		for (const [id, job] of jobs) if (job.finishedAt && now() - job.finishedAt >= ttl) jobs.delete(id);
		for (const [id, job] of jobs) { if (jobs.size < maxRecords) break; if (job.finishedAt) jobs.delete(id); }
	}
	function publicJob(job) {
		return { jobId: job.jobId, stage: job.stage, waitMs: Math.max(0, (job.retryAt || 0) - now()), reason: job.reason,
			imageId: job.imageId, error: job.error, metrics: { ...job.metrics } };
	}
	return {
		async handle(req, res) {
			if (req.method === "GET" && /^\/upload-jobs\/[a-f0-9-]+$/i.test(req.url)) {
				prune();
				const job = jobs.get(req.url.slice("/upload-jobs/".length).toLowerCase());
				json(res, job ? 200 : 404, job ? publicJob(job) : { error: "This upload record expired. Check Roblox before uploading again." });
				return true;
			}
			if (req.method !== "POST" || req.url !== "/upload-jobs") return false;
			const config = { ...getConfig() };
			if (!config.apiKey || !config.creatorId) { req.resume(); json(res, 400, { error: "Uploading isn't set up. In the Uploader, choose Set up uploading to Roblox." }); return true; }
			prune();
			const requestId = req.headers["x-pf-job-id"]?.toLowerCase();
			if (requestId && !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(requestId)) { req.resume(); json(res,400,{error:"Invalid upload request id."}); return true; }
			if (requestId && jobs.has(requestId)) { req.resume(); json(res,202,{jobId:requestId}); return true; }
			if (requestId && receiving.has(requestId)) { req.resume(); json(res,429,{error:"This image is still being received. Try reconnecting shortly."}); return true; }
			if (active >= maxActive || jobs.size >= maxRecords) { req.resume(); json(res, 429, { error: "Uploader is busy. Wait for the current image, then try again." }); return true; }
			active++;
			if (requestId) receiving.add(requestId);
			const receivedAt = now();
			let rgba;
			try {
				const width = Number(req.headers["x-pf-width"]), height = Number(req.headers["x-pf-height"]);
				const error = validateDimensions(width, height);
				if (error) throw requestError(400, error);
				rgba = await readBody(req, width * height * 4);
				if (rgba.length !== width * height * 4) throw requestError(400, "Pixel data does not match the image dimensions.");
				const name = decodeTextHeader(req.headers, "x-pf-name", "Icon");
				const jobId = requestId || require("crypto").randomUUID();
				const job = { jobId, stage: "encoding", metrics: { width, height, transferMs: now() - receivedAt, attemptCount: 0 } };
				jobs.set(jobId, job);
				if (requestId) receiving.delete(requestId);
				json(res, 202, { jobId });
				setImmediate(async () => {
					try {
						const t = now();
						const png = encodePng(rgba, width, height);
						rgba = null;
						job.metrics.encodeMs = now() - t;
						job.metrics.encodedBytes = png.length;
						job.imageId = await upload(config, name, png, {
							metrics: job.metrics, deadline: Date.now() + 8 * 60 * 1000,
							onStage(stage, details = {}) { job.stage = stage; job.retryAt = details.waitMs ? now() + details.waitMs : 0; job.reason = details.reason; },
						});
						job.stage = "complete"; uploadCount++; batchTick("upload");
					} catch (err) {
						job.stage = "failed";
						job.error = String(err.message || "Upload failed. Try again.").split(config.apiKey).join("[redacted]");
						batchTick("fail");
					} finally {
						rgba = null; active--; job.finishedAt = now(); job.retryAt = 0;
						job.metrics.totalMs = now() - receivedAt;
						if (process.env.PIXELFORGE_DEBUG === "1") log("Upload timings " + JSON.stringify(job.metrics));
					}
				});
			} catch (err) { rgba = null; active--; if (requestId) receiving.delete(requestId); req.resume(); json(res, err.statusCode || 502, { error: err.message }); }
			return true;
		},
	};
}

// First free "<base>.png", then "<base> (2).png", ... so saves never overwrite.
function uniquePngPath(dir, base) {
	let p = path.join(dir, base + ".png");
	for (let i = 2; fs.existsSync(p); i++) p = path.join(dir, base + " (" + i + ").png");
	return p;
}

function startServer() {
	const uploadJobs = createUploadJobs();
	server = http.createServer(async (req, res) => {
		if (await uploadJobs.handle(req, res)) return;
		if (req.method === "GET" && req.url === "/ping") {
			return json(res, 200, {
				ok: true,
				app: "PixelForge Uploader",
				version: PROTOCOL_VERSION, // backward-compatible protocol field
				protocolVersion: PROTOCOL_VERSION,
				packageVersion: PACKAGE_VERSION,
				configured: canUpload(),
				saveDir: saveDir(),
			});
		}
		if (req.method === "POST" && req.url.startsWith("/batch-start")) {
			req.resume(); // progress signal body is intentionally ignored
			const urlParams = new URL(req.url, "http://localhost").searchParams;
			const total = Number(req.headers["x-pf-total"] || urlParams.get("total") || 0);
			const name = decodeTextHeader(req.headers, "x-pf-name", urlParams.get("name") || "Export");
			if (batch && batch.timer) clearTimeout(batch.timer);
			batch = { name, total, done: 0, saved: 0, uploaded: 0, failed: 0, t0: Date.now() };
			batch.timer = setTimeout(batchEnd, 10 * 60 * 1000);
			log(col("cyan", "▶ ") + bold("Batch \"" + name + "\"") + col("gray", ": " + total + " icons"));
			// Bring terminal window to foreground
			try {
				const cp = require("child_process");
				if (process.platform === "darwin") {
					const tp = process.env.TERM_PROGRAM || "";
					const app = tp === "iTerm.app" ? "iTerm" : "Terminal";
					cp.exec("osascript -e 'tell application \"" + app + "\" to activate'");
				} else if (process.platform === "win32") {
					// BEL flashes the taskbar on Windows
					process.stdout.write("\x07");
				}
			} catch (_) {}
			return json(res, 200, { ok: true });
		}
		if (req.method === "POST" && req.url === "/batch-end") {
			req.resume(); // progress signal body is intentionally ignored
			batchEnd();
			return json(res, 200, { ok: true });
		}
		if (req.method === "POST" && req.url === "/save") {
			const rawName = decodeTextHeader(req.headers, "x-pf-name", "Icon");
			try {
				const width = Number(req.headers["x-pf-width"]);
				const height = Number(req.headers["x-pf-height"]);
				const dimensionError = validateDimensions(width, height);
				if (dimensionError) return json(res, 400, { error: dimensionError });
				const rgba = await readBody(req);
				const chunkSize = width * height * 4;
				const sub = safeSubdir(decodeTextHeader(req.headers, "x-pf-subdir", ""));
				// Batch mode: body contains multiple images (each w*h*4 bytes).
				// Name header format: "mode:Name1|Name2|Name3"
				// mode = save | upload | both
				if (rgba.length > chunkSize) {
					let mode = "save";
					let nameStr = rawName;
					const colonIdx = rawName.indexOf(":");
					if (colonIdx > 0) {
						const prefix = rawName.slice(0, colonIdx);
						if (prefix === "save" || prefix === "upload" || prefix === "both") {
							mode = prefix;
							nameStr = rawName.slice(colonIdx + 1);
						}
					}
					const names = nameStr.split(",");
					if (rgba.length % chunkSize !== 0) return json(res, 400, { error: "Batch pixel data is truncated or has trailing bytes." });
					const count = rgba.length / chunkSize;
					if (count > MAX_BATCH_ITEMS) return json(res, 400, { error: "A batch can contain at most " + MAX_BATCH_ITEMS + " images." });
					const dir = sub ? path.join(saveDir(), sub) : saveDir();

					const results = [];
					for (let i = 0; i < count; i++) {
						const n = safeFileName(names[i] || `Icon_${i + 1}`);
						const chunk = rgba.slice(i * chunkSize, (i + 1) * chunkSize);
						const png = encodePng(chunk, width, height);
						results.push(await exportPng(png, n, mode, batchExportOptions(sub)));
					}
					return json(res, 200, { path: dir, results, count });
				}
				if (rgba.length !== chunkSize) {
					return json(res, 400, { error: `Pixel data is ${rgba.length} bytes, expected ${chunkSize}.` });
				}
				const dir = sub ? path.join(saveDir(), sub) : saveDir();
				const png = encodePng(rgba, width, height);
				const outPath = savePng(png, saveDir(), sub, rawName);
				saveCount++;
				batchTick("save");
				log(col("cyan", "↓ ") + rawName + col("gray", " → " + outPath));
				return json(res, 200, { path: outPath });
			} catch (err) {
				batchTick("fail");
				const msg = err && err.message ? err.message : String(err);
				log(col("red", "✗ " + rawName + ": " + msg));
				return json(res, err && err.statusCode ? err.statusCode : 502, { error: msg });
			}
		}
		if (req.method === "POST" && req.url === "/upload") {
			const name = decodeTextHeader(req.headers, "x-pf-name", "Icon");
			try {
				if (!canUpload()) return json(res, 400, { error: "Uploading isn't set up. In the Uploader window, choose \"Set up uploading to Roblox\" (press 1)." });
				const width = Number(req.headers["x-pf-width"]);
				const height = Number(req.headers["x-pf-height"]);
				const dimensionError = validateDimensions(width, height);
				if (dimensionError) return json(res, 400, { error: dimensionError });
				const rgba = await readBody(req);
				if (rgba.length !== width * height * 4) {
					return json(res, 400, { error: `Pixel data is ${rgba.length} bytes, expected ${width * height * 4}.` });
				}
				log(col("cyan", "↑ ") + name + col("gray", " (" + width + "×" + height + ")"));
				const png = encodePng(rgba, width, height);
				const imageId = await uploadImage(cfg, name, png);
				uploadCount++;
				batchTick("upload");
				log(col("green", "✓ " + name) + col("gray", " → Image ") + col("cyan", imageId));
				return json(res, 200, { imageId });
			} catch (err) {
				batchTick("fail");
				const msg = err && err.message ? err.message : String(err);
				log(col("red", "✗ " + name + ": " + msg));
				return json(res, err && err.statusCode ? err.statusCode : 502, { error: msg });
			}
		}
		if (req.method === "POST" && req.url === "/batch") {
			try {
				const manifest = JSON.parse(decodeTextHeader(req.headers, "x-pf-manifest", "[]"));
				const mode = req.headers["x-pf-mode"] || "save";
				const sub = safeSubdir(decodeTextHeader(req.headers, "x-pf-subdir", ""));
				if (mode !== "save" && mode !== "upload" && mode !== "both") {
					return json(res, 400, { error: "Invalid batch mode." });
				}
				if (!Array.isArray(manifest) || manifest.length === 0) {
					return json(res, 400, { error: "Empty manifest." });
				}
				if (manifest.length > MAX_BATCH_ITEMS) {
					return json(res, 400, { error: "A batch can contain at most " + MAX_BATCH_ITEMS + " images." });
				}
				if (mode === "upload" && !canUpload()) {
					return json(res, 400, { error: "Uploading isn't set up." });
				}
				let expectedBytes = 0;
				const items = [];
				for (const item of manifest) {
					const w = Number(item.w);
					const h = Number(item.h);
					const name = safeFileName(item.name);
					const dimensionError = validateDimensions(w, h);
					if (dimensionError) return json(res, 400, { error: name + ": " + dimensionError });
					expectedBytes += w * h * 4;
					items.push({ w, h, name });
				}
				if (expectedBytes > MAX_REQUEST_BYTES) {
					return json(res, 413, { error: "Batch pixel data exceeds the " + Math.floor(MAX_REQUEST_BYTES / 1024 / 1024) + " MiB request limit." });
				}
				const body = await readBody(req);
				if (body.length !== expectedBytes) {
					return json(res, 400, { error: "Batch pixel data does not match its manifest." });
				}
				const results = [];
				let offset = 0;
				const dir = sub ? path.join(saveDir(), sub) : saveDir();

				for (const item of items) {
					const { w, h, name } = item;
					const size = w * h * 4;
					const rgba = body.slice(offset, offset + size);
					offset += size;
					const png = encodePng(rgba, w, h);
					results.push(await exportPng(png, name, mode, batchExportOptions(sub)));
				}
				return json(res, 200, { results });
			} catch (err) {
				return json(res, err && err.statusCode ? err.statusCode : 400, { error: err.message || String(err) });
			}
		}
		json(res, 404, { error: "Not found" });
	});

	server.requestTimeout = 30000;
	server.headersTimeout = 30000;
	server.listen(PORT, HOST, () => {
		if (interactive) {
			renderDashboard();
		} else {
			console.log("PixelForge Uploader running on http://localhost:" + PORT);
			if (canUpload()) {
				console.log("Uploading to " + creatorPhrase(cfg) + ". Leave this window open.");
			} else {
				console.log("Save-only mode (uploading not set up). Saving PNGs to " + saveDir() + ". Leave this window open.");
			}
		}
	});
	server.on("error", (err) => {
		if (interactive) {
			try { process.stdin.setRawMode(false); } catch (_) {}
			process.stdout.write(SHOW_CURSOR + C.reset);
		}
		if (err && err.code === "EADDRINUSE") {
			console.error("\n  Port " + PORT + " is already in use. Another copy may already be running.");
		} else {
			console.error("\n  Server error:", err);
		}
		process.exit(1);
	});
}

// ---------- entry ----------

async function main() {
	interactive = !!(process.stdin.isTTY && process.stdout.isTTY);
	cfg = loadConfig();

	const wantReconfigure = process.argv[2] === "reconfigure";
	if (wantReconfigure) cfg = null;

	if (!cfg) {
		if (interactive) {
			cfg = await runSetup();
		} else {
			// No terminal to run the wizard in: still start, in save-only mode,
			// rather than exiting. Uploading stays off until a key is provided.
			console.log("Uploading isn't set up (no API key) -- running in save-only mode.");
			console.log("To enable uploading, run this in a terminal, or set PIXELFORGE_API_KEY and PIXELFORGE_CREATOR_ID.");
			cfg = {};
		}
	}

	startServer();
	attachMenu();
}

if (require.main === module) {
	process.on("SIGINT", quit);
	process.on("SIGTERM", quit);
	main().catch((err) => {
		console.error("PixelForge Uploader failed to start:", err);
		process.exit(1);
	});
}

module.exports = {
	exportPng,
	createUploadJobs,
	savePng,
	uploadImage,
	MAX_BATCH_ITEMS,
	MAX_IMAGE_DIMENSION,
	MAX_REQUEST_BYTES,
	MIN_IMAGE_DIMENSION,
	PACKAGE_VERSION,
	PROTOCOL_VERSION,
	ROBLOX_REQUEST_TIMEOUT_MS,
	decodeTextHeader,
	encodePng,
	readBody,
	robloxRequestRetry,
	safeFileName,
	safeSubdir,
	uniquePngPath,
	validateDimensions,
};
