"use strict";
// Process-wide state shared by the routes, the agent bridge and the dashboard.
// The dashboard never gets called directly: everything that changes what it
// shows emits "change", and the dashboard repaints (throttled) on that.

const EventEmitter = require("events");
const fs = require("fs");
const C = require("./constants");
const permissions = require("./permissions");

const runtime = new EventEmitter();
runtime.setMaxListeners(50);

runtime.cfg = null;          // current config (swapped live from the dashboard)
runtime.interactive = false; // the dashboard owns a real terminal
runtime.headless = false;    // started by `mcp` / `serve`: stdout is not ours
runtime.stats = { uploads: 0, uploadMs: 0, saves: 0 };
runtime.logLines = [];       // recent activity: { time, text }
runtime.batch = null;        // { name, total, done, saved, uploaded, failed, t0, timer }
runtime.bridge = null;       // the agent bridge (created by server.js)

// Swappable I/O so tests can fake Roblox, time, and logging. Null = real one.
runtime.io = { request: null, sleep: null, now: () => Date.now(), random: null, logSink: null };

runtime.changed = function () {
	runtime.emit("change");
};

// kind: "info" | "ok" | "warn" | "error" | "agent"; text is plain (no ANSI).
runtime.log = function (text, kind) {
	const entry = { time: new Date(), text: String(text), kind: kind || "info" };
	runtime.logLines.push(entry);
	while (runtime.logLines.length > 40) runtime.logLines.shift();
	if (runtime.io.logSink) {
		runtime.io.logSink(entry.text);
	} else if (!runtime.interactive) {
		// Headless (MCP) mode owns stdout for JSON-RPC: logs go to stderr.
		const line = entry.time.toTimeString().slice(0, 5) + "  " + entry.text + "\n";
		(runtime.headless ? process.stderr : process.stdout).write(line);
	}
	runtime.changed();
};

// ---------- config ----------

runtime.loadConfig = function () {
	if (process.env.PIXELFORGE_API_KEY && process.env.PIXELFORGE_CREATOR_ID) {
		let saved = {};
		try { saved = JSON.parse(fs.readFileSync(C.CONFIG_FILE, "utf8")) || {}; } catch (_) {}
		return Object.assign({}, saved, {
			apiKey: process.env.PIXELFORGE_API_KEY,
			creatorType: process.env.PIXELFORGE_CREATOR_TYPE === "group" ? "group" : "user",
			creatorId: process.env.PIXELFORGE_CREATOR_ID,
		});
	}
	try {
		const c = JSON.parse(fs.readFileSync(C.CONFIG_FILE, "utf8"));
		// Any saved object counts as "set up" so the wizard never re-runs,
		// including a save-only config with no key/creator yet.
		if (c && typeof c === "object") {
			if (c.creatorType !== undefined) c.creatorType = c.creatorType === "group" ? "group" : "user";
			return c;
		}
	} catch (_) {}
	return null;
};

runtime.saveConfig = function (next) {
	runtime.cfg = next;
	try {
		fs.mkdirSync(C.CONFIG_DIR, { recursive: true });
		// Env-provided keys are never written to disk.
		const disk = Object.assign({}, next);
		if (process.env.PIXELFORGE_API_KEY) { delete disk.apiKey; delete disk.creatorId; delete disk.creatorType; }
		fs.writeFileSync(C.CONFIG_FILE, JSON.stringify(disk, null, 2), { mode: 0o600 });
	} catch (err) {
		runtime.log("Could not save settings: " + (err && err.message ? err.message : err), "error");
	}
	runtime.changed();
};

// Merge a partial update into the config and persist it.
runtime.updateConfig = function (patch) {
	runtime.saveConfig(Object.assign({}, runtime.cfg || {}, patch));
};

// Uploading needs both a key and a creator. Saving PNGs needs neither.
runtime.canUpload = function () {
	const cfg = runtime.cfg;
	return !!(cfg && cfg.apiKey && cfg.creatorId);
};

// The folder "Save PNG" writes to: env, then the saved choice, then default.
runtime.saveDir = function () {
	return process.env.PIXELFORGE_SAVE_DIR || (runtime.cfg && runtime.cfg.saveDir) || C.DEFAULT_SAVE_DIR;
};

runtime.agentPermissions = function () {
	const agent = runtime.cfg && runtime.cfg.agent;
	return permissions.sanitize(agent && agent.permissions);
};

runtime.setAgentPermissions = function (next) {
	const agent = Object.assign({}, (runtime.cfg && runtime.cfg.agent) || {}, { permissions: permissions.sanitize(next) });
	runtime.updateConfig({ agent });
};

module.exports = runtime;
