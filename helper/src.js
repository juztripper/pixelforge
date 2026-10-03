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
// npm-install: `npx @rippersgames/pixelforge-uploader` just runs. (Published as the unscoped
// "pixelforge-uploader" up to 2.5.0; the config folder below keeps that name
// on purpose so users who switch packages keep their saved key and settings.)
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
//   POST http://127.0.0.1:<PORT>/batch  ("batch-v2", see handleBatch)
//     headers: x-pf-manifest (JSON [{ w, h, name, mode? }]) or
//              x-pf-manifest-b64 (the same JSON as UTF-8 base64),
//              x-pf-mode (save | upload | both), x-pf-subdir(-b64) optional
//     body:    every entry's RGBA bytes concatenated in manifest order
//   -> 200 { results: [...] } in manifest order (per-entry errors inside)
//   GET /ping -> { ok, app, version, protocolVersion, packageVersion,
//                  configured, saveDir, features, limits }

const http = require("http");
const https = require("https");
const zlib = require("zlib");
const fs = require("fs");
const os = require("os");
const path = require("path");
const readline = require("readline");
const PACKAGE_VERSION = require("./package.json").version;
const PACKAGE_NAME = require("./package.json").name;

const PORT = Number(process.env.PIXELFORGE_PORT || process.argv[3] || 34890);
const HOST = "127.0.0.1";
const PROTOCOL_VERSION = "6";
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
// Most Image operations finish within a second, so poll early and back off
// instead of paying a fixed 1.5s before every check. The last value repeats
// until the overall deadline.
const POLL_SCHEDULE_MS = [250, 400, 600, 900, 1200, 1500];
const POLL_DEADLINE_MS = 60000;
const POLL_REQUEST_TIMEOUT_MS = 15000;
// Simultaneous Open Cloud uploads across every route (Roblox rate-limits).
const UPLOAD_CONCURRENCY = 3;
// A /batch manifest travels in a header; Node's 16 KiB default is too small
// for a full chunk of long names.
const MAX_HEADER_BYTES = 512 * 1024;
const MAX_MANIFEST_HEADER_CHARS = 384 * 1024;
const MAX_NAME_CHARS = 200;
// Additive capability flags for /ping so the plugin can feature-detect.
const FEATURES = ["batch-v2"];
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
let uploadMsTotal = 0;     // summed Roblox-side upload time, for the average
let saveCount = 0;
const logLines = [];       // recent activity shown in the dashboard

// Swappable I/O so tests can fake Roblox, time, and logging. Null = real one.
const rt = { request: null, sleep: null, now: () => Date.now(), random: null, logSink: null };

// Batch progress (set by /batch-start, cleared by /batch-end or timeout)
let batch = null; // { name, total, done, saved, uploaded, failed, t0, timer }

function log(msg) {
	const ts = new Date().toTimeString().slice(0, 5);
	logLines.push(col("gray", ts) + "  " + msg);
	while (logLines.length > 8) logLines.shift();
	if (rt.logSink) { rt.logSink(stripAnsi(msg)); return; }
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
	armBatchTimer();
	if (interactive) renderDashboard();
}

// Auto-close a forgotten bracket after this long WITHOUT progress (measured
// from the last tick, so a long export never loses its progress bar mid-run).
const BATCH_IDLE_MS = 10 * 60 * 1000;

function armBatchTimer() {
	if (!batch) return;
	if (batch.timer) clearTimeout(batch.timer);
	batch.timer = setTimeout(batchEnd, BATCH_IDLE_MS);
	if (batch.timer.unref) batch.timer.unref();
}

// Short display form for the dashboard so one long name can't wrap the layout.
function shortName(name) {
	const s = String(name);
	return s.length > 32 ? s.slice(0, 31) + "…" : s;
}

function fmtSecs(ms) {
	return (ms / 1000).toFixed(1) + "s";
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
		const avg = uploadCount ? col("gray", " (avg " + fmtSecs(uploadMsTotal / uploadCount) + ")") : "";
		out.push(row("Session", uploadCount + " uploaded" + avg + " · " + saveCount + " saved"));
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
			resp.on("error", reject); // a reset mid-body must not hang the upload
			resp.on("data", (c) => chunks.push(c));
			resp.on("end", () => {
				const raw = Buffer.concat(chunks).toString("utf8");
				let json = null;
				try { json = JSON.parse(raw); } catch (_) {}
				resolve({ status: resp.statusCode, json, raw, headers: resp.headers });
			});
		});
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
	const request = opts.request || rt.request || robloxRequest;
	const wait = opts.sleep || rt.sleep || sleep;
	const random = opts.random || rt.random || Math.random;
	const report = opts.log || log;
	for (let attempt = 1; ; attempt++) {
		const resp = await request(method, url, headers, bodyBuffer, opts.timeoutMs);
		const retryable = resp.status === 429 || (resp.status >= 500 && resp.status <= 599);
		if (!retryable || attempt >= maxAttempts) return resp;
		const retryAfter = Number(resp.headers && resp.headers["retry-after"]);
		let waitMs;
		if (Number.isFinite(retryAfter) && retryAfter > 0) {
			waitMs = Math.min(retryAfter * 1000, 60000);
		} else {
			waitMs = Math.min(1000 * 2 ** (attempt - 1), 30000) + Math.floor(random() * 400);
		}
		const why = resp.status === 429 ? "Rate limited by Roblox" : "Roblox returned " + resp.status;
		report(col("yellow", "⏳ " + why + "; waiting " + Math.round(waitMs / 1000) + "s (" + attempt + "/" + (maxAttempts - 1) + ")…"));
		await wait(waitMs);
	}
}

// Wait before poll number `i` (0-based): grows along POLL_SCHEDULE_MS, then
// stays at its last value.
function pollDelay(i) {
	return POLL_SCHEDULE_MS[Math.min(i, POLL_SCHEDULE_MS.length - 1)];
}

// Tiny FIFO semaphore: at most `max` tasks run at once, the rest queue.
function createLimiter(max) {
	let active = 0;
	const queue = [];
	const next = () => {
		if (active >= max || queue.length === 0) return;
		active++;
		const job = queue.shift();
		Promise.resolve()
			.then(job.fn)
			.then(job.resolve, job.reject)
			.finally(() => { active--; next(); });
	};
	return (fn) => new Promise((resolve, reject) => {
		queue.push({ fn, resolve, reject });
		next();
	});
}

// Shared by /upload and /batch so concurrent requests can't multiply the load.
const uploadSlot = createLimiter(UPLOAD_CONCURRENCY);

function authError(status) {
	const err = new Error("API key rejected (HTTP " + status + "). Check asset:write and that it matches the creator.");
	err.authRejected = true;
	return err;
}

// opts (tests): request, sleep, now, random, log, deadlineMs.
async function uploadImage(c, name, pngBuffer, opts) {
	opts = opts || {};
	const request = opts.request || rt.request || robloxRequest;
	const wait = opts.sleep || rt.sleep || sleep;
	const now = opts.now || rt.now;
	const deadlineMs = opts.deadlineMs || POLL_DEADLINE_MS;
	const creator = c.creatorType === "group" ? { groupId: Number(c.creatorId) } : { userId: Number(c.creatorId) };
	const meta = JSON.stringify({ assetType: "Image", displayName: name || "Icon", description: "Created with PixelForge", creationContext: { creator } });
	// Random so concurrent uploads never share a boundary.
	const boundary = "----PixelForgeUploader" + require("crypto").randomBytes(12).toString("hex");
	const CRLF = "\r\n";
	const pre = Buffer.from(
		`--${boundary}${CRLF}Content-Disposition: form-data; name="request"${CRLF}Content-Type: application/json${CRLF}${CRLF}${meta}${CRLF}` +
		`--${boundary}${CRLF}Content-Disposition: form-data; name="fileContent"; filename="icon.png"${CRLF}Content-Type: image/png${CRLF}${CRLF}`, "utf8");
	const body = Buffer.concat([pre, pngBuffer, Buffer.from(`${CRLF}--${boundary}--${CRLF}`, "utf8")]);

	const post = await robloxRequestRetry("POST", ASSETS_URL, {
		"x-api-key": c.apiKey,
		"Content-Type": "multipart/form-data; boundary=" + boundary,
		"Content-Length": body.length,
	}, body, { request, sleep: wait, random: opts.random, log: opts.log });

	if (post.status === 401 || post.status === 403) throw authError(post.status);
	if (post.status !== 200 || !post.json) {
		const detail = (post.json && (post.json.message || (post.json.error && post.json.error.message))) || String(post.raw || "").slice(0, 200);
		throw new Error("Upload failed (HTTP " + post.status + "): " + detail);
	}

	const readId = (op) => {
		if (!op || op.done !== true) return null;
		if (op.error) throw new Error("Asset rejected: " + (op.error.message || JSON.stringify(op.error)));
		if (op.response && op.response.assetId != null) return String(op.response.assetId);
		// Done with no id will never change; don't burn the whole deadline.
		throw new Error("Roblox finished processing but returned no asset id.");
	};
	let id = readId(post.json);
	if (id) return id;
	const opId = (post.json.path || "").match(/operations\/(.+)$/);
	if (!opId) throw new Error("Upload accepted but no operation id returned.");
	const started = now();
	for (let i = 0; ; i++) {
		const remaining = deadlineMs - (now() - started);
		if (remaining <= 0) break;
		await wait(Math.min(pollDelay(i), remaining));
		const left = deadlineMs - (now() - started);
		let poll;
		try {
			poll = await request("GET", OPERATION_URL + opId[1], { "x-api-key": c.apiKey }, null,
				Math.max(1000, Math.min(POLL_REQUEST_TIMEOUT_MS, left)));
		} catch (_) {
			continue; // transient network hiccup: keep polling until the deadline
		}
		if (poll.status === 401 || poll.status === 403) throw authError(poll.status);
		if (poll.status === 200 && poll.json) {
			id = readId(poll.json);
			if (id) return id;
		}
		// 404/429/5xx while the operation propagates: just poll again.
	}
	throw new Error("Timed out waiting for Roblox to finish processing the asset.");
}

// One upload through the shared slot pool, timed from when it actually starts
// (queue wait excluded) so the dashboard shows Roblox-side latency.
// `skipReason()` is checked when the slot opens; a non-null message aborts
// the queued upload without contacting Roblox (e.g. the key was rejected).
async function timedUpload(name, png, skipReason) {
	return uploadSlot(async () => {
		const skip = skipReason && skipReason();
		if (skip) throw new Error(skip);
		const t0 = rt.now();
		const imageId = await uploadImage(cfg, name, png);
		const ms = Math.max(0, rt.now() - t0);
		uploadCount++;
		uploadMsTotal += ms;
		return { imageId, ms };
	});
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
function decodeTextHeader(headers, name, fallback, maxEncodedChars) {
	const encoded = headers && headers[name + "-b64"];
	if (typeof encoded === "string" && encoded.length <= (maxEncodedChars || 8192)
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
	// Keep well under the 255-byte filename limit (room for " (12).png").
	if (s.length > 120) s = Array.from(s).slice(0, 120).join("").replace(/[. ]+$/, "").trim();
	// Windows refuses device names like CON.png / NUL.png.
	if (/^(con|prn|aux|nul|com\d|lpt\d)$/i.test(s)) s = "_" + s;
	return s || "Icon";
}

// Like safeFileName but for an optional single subfolder segment (mass exports
// drop their PNGs in a folder named after the export). Returns "" for missing
// or unusable input so /save just writes straight to saveDir(). Strips path
// separators so it can never escape saveDir().
function safeSubdir(name) {
	if (!name) return "";
	let s = String(name).replace(/[\/\\:*?"<>|\x00-\x1f]/g, "").replace(/^\.+/, "").replace(/[. ]+$/, "").trim();
	if (s.length > 120) s = Array.from(s).slice(0, 120).join("").replace(/[. ]+$/, "").trim();
	if (/^(con|prn|aux|nul|com\d|lpt\d)$/i.test(s)) s = "_" + s;
	return s;
}

// First free "<base>.png", then "<base> (2).png", ... so saves never overwrite.
function uniquePngPath(dir, base) {
	let p = path.join(dir, base + ".png");
	for (let i = 2; fs.existsSync(p); i++) p = path.join(dir, base + " (" + i + ").png");
	return p;
}

// ---------- /batch (batch-v2) ----------

// Manifest headers may arrive as raw UTF-8 bytes, which Node exposes as
// latin1 text; reinterpret them when that decodes cleanly.
function utf8FromLatin1Header(s) {
	if (!/[\u0080-ÿ]/.test(s) || /[^\u0000-ÿ]/.test(s)) return s;
	const decoded = Buffer.from(s, "latin1").toString("utf8");
	return decoded.includes("�") ? s : decoded;
}

const BATCH_MODES = ["save", "upload", "both"];

// Validates a /batch request's headers before any body byte is read. Returns
// { mode, sub, items: [{ index, w, h, name, mode, offset, size }], expectedBytes,
// needsSave, needsUpload } or throws a requestError (400/413).
function parseBatchRequest(headers) {
	const raw = decodeTextHeader(headers, "x-pf-manifest", "", MAX_MANIFEST_HEADER_CHARS);
	if (!raw) throw requestError(400, "Missing x-pf-manifest header.");
	let manifest;
	try {
		manifest = JSON.parse(utf8FromLatin1Header(raw));
	} catch (_) {
		throw requestError(400, "x-pf-manifest is not valid JSON.");
	}
	if (!Array.isArray(manifest)) throw requestError(400, "x-pf-manifest must be a JSON array.");
	if (manifest.length === 0) throw requestError(400, "Empty manifest.");
	if (manifest.length > MAX_BATCH_ITEMS) {
		throw requestError(400, "A batch can contain at most " + MAX_BATCH_ITEMS + " images.");
	}
	const mode = String((headers && headers["x-pf-mode"]) || "save").trim().toLowerCase();
	if (!BATCH_MODES.includes(mode)) throw requestError(400, "Invalid batch mode (use save, upload or both).");
	const sub = safeSubdir(decodeTextHeader(headers, "x-pf-subdir", ""));

	const items = [];
	let expectedBytes = 0;
	let needsSave = false;
	let needsUpload = false;
	for (let i = 0; i < manifest.length; i++) {
		const entry = manifest[i];
		const label = "Entry " + (i + 1);
		if (!entry || typeof entry !== "object" || Array.isArray(entry)) {
			throw requestError(400, label + " must be an object { w, h, name }.");
		}
		let name = entry.name;
		if (name === undefined || name === null) name = "";
		if (typeof name !== "string") throw requestError(400, label + ": name must be a string.");
		name = name.trim();
		// An over-long name (e.g. a long workflow template) must never fail the
		// whole chunk: shorten it, keeping whole UTF-16 code points.
		if (name.length > MAX_NAME_CHARS) name = Array.from(name).slice(0, MAX_NAME_CHARS).join("").trim();
		if (name === "") name = "Icon_" + (i + 1);
		const w = entry.w;
		const h = entry.h;
		const dimensionError = typeof w === "number" && typeof h === "number" ? validateDimensions(w, h)
			: "Image dimensions must be whole numbers from " + MIN_IMAGE_DIMENSION + " to " + MAX_IMAGE_DIMENSION + ".";
		if (dimensionError) throw requestError(400, label + " (" + name + "): " + dimensionError);
		let itemMode = mode;
		if (entry.mode !== undefined && entry.mode !== null) {
			itemMode = String(entry.mode).trim().toLowerCase();
			if (!BATCH_MODES.includes(itemMode)) throw requestError(400, label + " (" + name + "): invalid mode.");
		}
		if (itemMode !== "upload") needsSave = true;
		if (itemMode !== "save") needsUpload = true;
		const size = w * h * 4;
		items.push({ index: i, w, h, name, mode: itemMode, offset: expectedBytes, size });
		expectedBytes += size;
		if (expectedBytes > MAX_REQUEST_BYTES) {
			throw requestError(413, "Batch pixel data exceeds the " + Math.floor(MAX_REQUEST_BYTES / 1024 / 1024) + " MiB request limit. Send smaller chunks.");
		}
	}
	return { mode, sub, items, expectedBytes, needsSave, needsUpload };
}

// Yield to the event loop between CPU-heavy PNG encodes so /ping stays snappy.
const yieldTick = () => new Promise((r) => setImmediate(r));

// Saves run sequentially in manifest order (deterministic "(2)" suffixes);
// uploads then run through the shared 3-slot pool. One entry failing never
// fails the others. Results come back in manifest order.
async function processBatch(parsed, body) {
	const { items, sub } = parsed;
	const results = items.map((it) => ({ name: it.name, savedPath: null, imageId: null }));
	const dir = sub ? path.join(saveDir(), sub) : saveDir();
	let dirError = null;
	let dirReady = false;
	const pending = [];

	for (const it of items) {
		const r = results[it.index];
		const wantsSave = it.mode !== "upload";
		const wantsUpload = it.mode !== "save";
		let png;
		try {
			png = encodePng(body.subarray(it.offset, it.offset + it.size), it.w, it.h);
		} catch (err) {
			const msg = "Could not encode PNG: " + (err && err.message ? err.message : err);
			if (wantsSave) { r.saveError = msg; batchTick("fail"); }
			if (wantsUpload) { r.uploadError = msg; batchTick("fail"); }
			continue;
		}
		if (wantsSave) {
			try {
				if (!dirReady && !dirError) {
					try { fs.mkdirSync(dir, { recursive: true }); dirReady = true; } catch (e) { dirError = e; }
				}
				if (dirError) throw dirError;
				const outPath = uniquePngPath(dir, safeFileName(it.name));
				fs.writeFileSync(outPath, png);
				r.savedPath = outPath;
				r.path = outPath;
				saveCount++;
				batchTick("save");
				log(col("cyan", "↓ ") + shortName(it.name) + col("gray", " → " + outPath));
			} catch (err) {
				r.saveError = "Could not save: " + (err && err.message ? err.message : err);
				batchTick("fail");
				log(col("red", "✗ " + shortName(it.name) + ": " + r.saveError));
			}
		}
		if (wantsUpload) pending.push({ it, png });
		await yieldTick();
	}

	// A rejected key fails every remaining upload the same way, so stop
	// sending them to Roblox once one comes back 401/403.
	let authFailure = null;
	await Promise.all(pending.map(({ it, png }) => {
		const r = results[it.index];
		const fail = (msg) => {
			r.uploadError = msg;
			batchTick("fail");
			log(col("red", "✗ " + shortName(it.name) + ": " + msg));
		};
		if (authFailure) { fail(authFailure); return null; }
		return timedUpload(it.name, png, () => authFailure).then(({ imageId, ms }) => {
			r.imageId = imageId;
			r.uploadMs = ms;
			batchTick("upload");
			log(col("green", "✓ ") + "Uploaded " + shortName(it.name) + col("gray", " · " + fmtSecs(ms) + " → Image ") + col("cyan", imageId));
		}, (err) => {
			if (err && err.authRejected && !authFailure) authFailure = err.message;
			fail(err && err.message ? err.message : String(err));
		});
	}));

	for (const r of results) {
		if (r.saveError && r.uploadError) r.error = r.saveError + " " + r.uploadError;
		else if (r.saveError || r.uploadError) r.error = r.saveError || r.uploadError;
		r.ok = !r.error;
	}
	return results;
}

async function handleBatch(req, res) {
	let parsed;
	try {
		parsed = parseBatchRequest(req.headers);
		if (parsed.needsUpload && !canUpload()) {
			throw requestError(400, "Uploading isn't set up. In the Uploader window, choose \"Set up uploading to Roblox\" (press 1).");
		}
		const declaredRaw = req.headers["content-length"];
		const declared = Number(declaredRaw);
		if (declaredRaw !== undefined && Number.isFinite(declared) && declared !== parsed.expectedBytes) {
			throw requestError(400, "Batch pixel data is " + declared + " bytes, but the manifest describes " + parsed.expectedBytes + ".");
		}
	} catch (err) {
		req.resume();
		return json(res, err.statusCode || 400, { error: err.message });
	}
	let body;
	try {
		body = await readBody(req, parsed.expectedBytes);
	} catch (err) {
		const msg = err && err.statusCode === 413
			? "Batch pixel data is longer than the " + parsed.expectedBytes + " bytes the manifest describes."
			: (err && err.message ? err.message : String(err));
		return json(res, 400, { error: msg });
	}
	if (body.length !== parsed.expectedBytes) {
		return json(res, 400, { error: "Batch pixel data is " + body.length + " bytes, but the manifest describes " + parsed.expectedBytes + "." });
	}
	const n = parsed.items.length;
	log(col("cyan", "⇢ ") + "Batch of " + n + " icon" + (n === 1 ? "" : "s") + col("gray", " (" + parsed.mode + ")"));
	const results = await processBatch(parsed, body);
	return json(res, 200, { results });
}

// ---------- routes ----------

function pingInfo() {
	return {
		ok: true,
		app: "PixelForge Uploader",
		version: PROTOCOL_VERSION, // backward-compatible protocol field
		protocolVersion: PROTOCOL_VERSION,
		packageVersion: PACKAGE_VERSION,
		packageName: PACKAGE_NAME,
		configured: canUpload(),
		saveDir: saveDir(),
		features: FEATURES.slice(),
		limits: {
			maxBatchItems: MAX_BATCH_ITEMS,
			maxRequestBytes: MAX_REQUEST_BYTES,
			maxImageDimension: MAX_IMAGE_DIMENSION,
			uploadConcurrency: UPLOAD_CONCURRENCY,
		},
	};
}

async function handleRequest(req, res) {
	let pathname;
	try {
		pathname = new URL(req.url, "http://localhost").pathname;
	} catch (_) {
		req.resume();
		return json(res, 400, { error: "Bad request URL." });
	}
	if (req.method === "GET" && pathname === "/ping") {
		return json(res, 200, pingInfo());
	}
	if (req.method === "POST" && pathname === "/batch-start") {
		req.resume(); // progress signal body is intentionally ignored
		const urlParams = new URL(req.url, "http://localhost").searchParams;
		const rawTotal = Number(req.headers["x-pf-total"] || urlParams.get("total") || 0);
		const total = Number.isFinite(rawTotal) && rawTotal > 0 ? Math.floor(rawTotal) : 0;
		const name = decodeTextHeader(req.headers, "x-pf-name", urlParams.get("name") || "Export");
		if (batch && batch.timer) clearTimeout(batch.timer);
		batch = { name, total, done: 0, saved: 0, uploaded: 0, failed: 0, t0: Date.now() };
		armBatchTimer();
		log(col("cyan", "▶ ") + bold("Batch \"" + shortName(name) + "\"") + col("gray", ": " + total + " steps"));
		// Bring terminal window to foreground
		try {
			const cp = require("child_process");
			if (process.platform === "darwin") {
				const tp = process.env.TERM_PROGRAM || "";
				const app = tp === "iTerm.app" ? "iTerm" : "Terminal";
				cp.exec("osascript -e 'tell application \"" + app + "\" to activate'");
			} else if (process.platform === "win32" && interactive) {
				// BEL flashes the taskbar on Windows
				process.stdout.write("\x07");
			}
		} catch (_) {}
		return json(res, 200, { ok: true });
	}
	if (req.method === "POST" && pathname === "/batch-end") {
		req.resume(); // progress signal body is intentionally ignored
		batchEnd();
		return json(res, 200, { ok: true });
	}
	if (req.method === "POST" && pathname === "/batch") {
		return handleBatch(req, res);
	}
	if (req.method === "POST" && pathname === "/save") {
		const rawName = decodeTextHeader(req.headers, "x-pf-name", "Icon");
		try {
			const width = Number(req.headers["x-pf-width"]);
			const height = Number(req.headers["x-pf-height"]);
			const dimensionError = validateDimensions(width, height);
			if (dimensionError) return json(res, 400, { error: dimensionError });
			const rgba = await readBody(req);
			const chunkSize = width * height * 4;
			const sub = safeSubdir(decodeTextHeader(req.headers, "x-pf-subdir", ""));
			// Legacy multi-image form (superseded by /batch, kept for old
			// callers): body holds several w*h*4 images, name header is
			// "mode:Name1,Name2,..." with mode = save | upload | both.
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
				if (mode === "save" || mode === "both") fs.mkdirSync(dir, { recursive: true });
				const results = [];
				for (let i = 0; i < count; i++) {
					const n = safeFileName(names[i] || `Icon_${i + 1}`);
					const chunk = rgba.subarray(i * chunkSize, (i + 1) * chunkSize);
					const png = encodePng(chunk, width, height);
					let savedPath = null;
					let imageId = null;
					if (mode === "save" || mode === "both") {
						const outPath = uniquePngPath(dir, n);
						fs.writeFileSync(outPath, png);
						savedPath = outPath;
						saveCount++;
						batchTick("save");
						log(col("cyan", "↓ ") + shortName(n) + col("gray", " → " + outPath));
					}
					if ((mode === "upload" || mode === "both") && canUpload()) {
						try {
							const up = await timedUpload(n, png);
							imageId = up.imageId;
							batchTick("upload");
							log(col("green", "✓ ") + "Uploaded " + shortName(n) + col("gray", " · " + fmtSecs(up.ms) + " → Image ") + col("cyan", imageId));
						} catch (upErr) {
							batchTick("fail");
							results.push({ name: n, savedPath, error: upErr.message || String(upErr) });
							continue;
						}
					}
					results.push({ name: n, savedPath, imageId });
				}
				return json(res, 200, { path: dir, results, count });
			}
			if (rgba.length !== chunkSize) {
				return json(res, 400, { error: `Pixel data is ${rgba.length} bytes, expected ${chunkSize}.` });
			}
			const dir = sub ? path.join(saveDir(), sub) : saveDir();
			fs.mkdirSync(dir, { recursive: true });
			const png = encodePng(rgba, width, height);
			const outPath = uniquePngPath(dir, safeFileName(rawName));
			fs.writeFileSync(outPath, png);
			saveCount++;
			batchTick("save");
			log(col("cyan", "↓ ") + shortName(rawName) + col("gray", " → " + outPath));
			return json(res, 200, { path: outPath });
		} catch (err) {
			batchTick("fail");
			const msg = err && err.message ? err.message : String(err);
			log(col("red", "✗ " + shortName(rawName) + ": " + msg));
			return json(res, err && err.statusCode ? err.statusCode : 502, { error: msg });
		}
	}
	if (req.method === "POST" && pathname === "/upload") {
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
			log(col("cyan", "↑ ") + shortName(name) + col("gray", " (" + width + "×" + height + ")"));
			const png = encodePng(rgba, width, height);
			const { imageId, ms } = await timedUpload(name, png);
			batchTick("upload");
			log(col("green", "✓ ") + "Uploaded " + shortName(name) + col("gray", " · " + fmtSecs(ms) + " → Image ") + col("cyan", imageId));
			return json(res, 200, { imageId, durationMs: ms });
		} catch (err) {
			batchTick("fail");
			const msg = err && err.message ? err.message : String(err);
			log(col("red", "✗ " + shortName(name) + ": " + msg));
			return json(res, err && err.statusCode ? err.statusCode : 502, { error: msg });
		}
	}
	req.resume();
	json(res, 404, { error: "Not found" });
}

function createHttpServer() {
	return http.createServer({ maxHeaderSize: MAX_HEADER_BYTES }, (req, res) => {
		handleRequest(req, res).catch((err) => {
			// Last-resort guard: never leave Studio's request hanging.
			if (!res.headersSent) {
				try { json(res, 500, { error: err && err.message ? err.message : String(err) }); } catch (_) {}
			}
		});
	});
}

function startServer() {
	server = createHttpServer();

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

// Test-only hooks: swap the Roblox request layer / clock / log sink, and set
// the live config without the setup wizard. Returns the previous values.
function _setRuntime(overrides) {
	const prev = Object.assign({}, rt);
	Object.assign(rt, overrides || {});
	return prev;
}

function _setConfig(next) {
	cfg = next;
}

module.exports = {
	FEATURES,
	MAX_BATCH_ITEMS,
	MAX_IMAGE_DIMENSION,
	MAX_REQUEST_BYTES,
	MIN_IMAGE_DIMENSION,
	PACKAGE_VERSION,
	POLL_DEADLINE_MS,
	POLL_SCHEDULE_MS,
	PROTOCOL_VERSION,
	ROBLOX_REQUEST_TIMEOUT_MS,
	UPLOAD_CONCURRENCY,
	createHttpServer,
	createLimiter,
	decodeTextHeader,
	encodePng,
	parseBatchRequest,
	pollDelay,
	readBody,
	robloxRequestRetry,
	safeFileName,
	safeSubdir,
	uniquePngPath,
	uploadImage,
	validateDimensions,
	_setConfig,
	_setRuntime,
};
