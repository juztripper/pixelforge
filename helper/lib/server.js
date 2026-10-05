"use strict";
// The localhost HTTP server. Two audiences:
//   - the PixelForge plugin in Studio: /ping, /upload, /save, /batch(-start|-end)
//     and the agent bridge's plugin side (/agent/poll, /agent/result, ...);
//   - AI agents (through `mcp` / the CLI): /agent/call, /agent/tools.
// Only ever bound to 127.0.0.1. Every request must name a local Host (blocks
// DNS-rebinding pages), and every /agent route needs a custom header, which a
// web page cannot send without a CORS preflight this server never approves.

const http = require("http");
const fs = require("fs");
const path = require("path");
const cp = require("child_process");
const C = require("./constants");
const runtime = require("./runtime");
const { encodePng } = require("./png");
const { safeFileName, safeSubdir, uniquePngPath } = require("./files");
const { timedUpload } = require("./roblox");
const { createBridge } = require("./bridge");
const tools = require("./tools");

// ---------- request helpers ----------

function requestError(statusCode, message) {
	const err = new Error(message);
	err.statusCode = statusCode;
	return err;
}

function readBody(req, maxBytes) {
	const limit = maxBytes || C.MAX_REQUEST_BYTES;
	const tooLarge = () => requestError(413, "Request is too large. PixelForge accepts at most " + Math.floor(limit / 1024 / 1024) + " MiB per request.");
	return new Promise((resolve, reject) => {
		const declared = Number(req.headers && req.headers["content-length"]);
		if (Number.isFinite(declared) && declared > limit) {
			req.resume();
			return reject(tooLarge());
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
				reject(tooLarge());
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

async function readJson(req, maxBytes) {
	const body = await readBody(req, maxBytes || 4 * 1024 * 1024);
	if (body.length === 0) return {};
	try {
		const parsed = JSON.parse(body.toString("utf8"));
		return parsed && typeof parsed === "object" ? parsed : {};
	} catch (_) {
		throw requestError(400, "Body is not valid JSON.");
	}
}

function json(res, status, obj) {
	const b = JSON.stringify(obj);
	res.writeHead(status, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(b), "Cache-Control": "no-store" });
	res.end(b);
}

function validateDimensions(width, height) {
	if (!Number.isInteger(width) || !Number.isInteger(height)
		|| width < C.MIN_IMAGE_DIMENSION || height < C.MIN_IMAGE_DIMENSION
		|| width > C.MAX_IMAGE_DIMENSION || height > C.MAX_IMAGE_DIMENSION) {
		return "Image dimensions must be whole numbers from " + C.MIN_IMAGE_DIMENSION + " to " + C.MAX_IMAGE_DIMENSION + ".";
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
			if (decoded && !decoded.includes("�")) return decoded;
		} catch (_) {}
	}
	const plain = headers && headers[name];
	return typeof plain === "string" && plain !== "" ? plain : fallback;
}

// Manifest headers may arrive as raw UTF-8 bytes, which Node exposes as
// latin1 text; reinterpret them when that decodes cleanly.
function utf8FromLatin1Header(s) {
	if (!/[\u0080-ÿ]/.test(s) || /[^\u0000-ÿ]/.test(s)) return s;
	const decoded = Buffer.from(s, "latin1").toString("utf8");
	return decoded.includes("�") ? s : decoded;
}

// Only a local Host may talk to us: a public page that rebinds its DNS name
// to 127.0.0.1 still sends its own name here.
function isLocalHost(host) {
	return typeof host === "string" && /^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/i.test(host);
}

const shortName = (name) => {
	const s = String(name);
	return s.length > 32 ? s.slice(0, 31) + "…" : s;
};
const fmtSecs = (ms) => (ms / 1000).toFixed(1) + "s";
const errText = (err) => (err && err.message ? err.message : String(err));

// ---------- batch progress (dashboard bar) ----------

// Auto-close a forgotten bracket after this long WITHOUT progress (from the
// last tick, so a long export never loses its progress bar mid-run).
const BATCH_IDLE_MS = 10 * 60 * 1000;

function armBatchTimer() {
	const b = runtime.batch;
	if (!b) return;
	if (b.timer) clearTimeout(b.timer);
	b.timer = setTimeout(batchEnd, BATCH_IDLE_MS);
	if (b.timer.unref) b.timer.unref();
}

function batchTick(kind) {
	const b = runtime.batch;
	if (!b) return;
	b.done++;
	if (kind === "save") b.saved++;
	else if (kind === "upload") b.uploaded++;
	else if (kind === "fail") b.failed++;
	armBatchTimer();
	runtime.changed();
}

function batchEnd() {
	const b = runtime.batch;
	if (!b) return;
	if (b.timer) clearTimeout(b.timer);
	runtime.batch = null;
	const parts = [];
	if (b.saved) parts.push(b.saved + " saved");
	if (b.uploaded) parts.push(b.uploaded + " uploaded");
	if (b.failed) parts.push(b.failed + " failed");
	runtime.log("✓ Batch \"" + b.name + "\": " + parts.join(", ") + " in " + ((Date.now() - b.t0) / 1000).toFixed(1) + "s", "ok");
}

function batchStart(name, total) {
	if (runtime.batch && runtime.batch.timer) clearTimeout(runtime.batch.timer);
	runtime.batch = { name, total, done: 0, saved: 0, uploaded: 0, failed: 0, t0: Date.now() };
	armBatchTimer();
	runtime.log("▶ Batch \"" + shortName(name) + "\": " + total + " steps", "info");
	// Bring the dashboard forward so the progress bar is seen.
	if (!runtime.interactive) return;
	try {
		if (process.platform === "darwin") {
			const app = process.env.TERM_PROGRAM === "iTerm.app" ? "iTerm" : "Terminal";
			cp.exec("osascript -e 'tell application \"" + app + "\" to activate'");
		} else if (process.platform === "win32") {
			process.stdout.write("\x07"); // BEL flashes the taskbar
		}
	} catch (_) {}
}

// ---------- save + upload ----------

function writePng(dir, name, png) {
	fs.mkdirSync(dir, { recursive: true });
	const outPath = uniquePngPath(dir, safeFileName(name));
	fs.writeFileSync(outPath, png);
	runtime.stats.saves++;
	runtime.log("↓ " + shortName(name) + " → " + outPath, "info");
	return outPath;
}

async function uploadPng(name, png, skipReason) {
	const { imageId, ms } = await timedUpload(name, png, skipReason);
	runtime.log("✓ Uploaded " + shortName(name) + " · " + fmtSecs(ms) + " → Image " + imageId, "ok");
	return { imageId, ms };
}

const NOT_SET_UP = "Uploading isn't set up. In the Uploader window, open Settings and choose \"Set up uploading to Roblox\".";

// ---------- /batch (batch-v2) ----------

const BATCH_MODES = ["save", "upload", "both"];

// Validates a /batch request's headers before any body byte is read. Returns
// { mode, sub, items: [{ index, w, h, name, mode, offset, size }], expectedBytes,
// needsSave, needsUpload } or throws a requestError (400/413).
function parseBatchRequest(headers) {
	const raw = decodeTextHeader(headers, "x-pf-manifest", "", C.MAX_MANIFEST_HEADER_CHARS);
	if (!raw) throw requestError(400, "Missing x-pf-manifest header.");
	let manifest;
	try {
		manifest = JSON.parse(utf8FromLatin1Header(raw));
	} catch (_) {
		throw requestError(400, "x-pf-manifest is not valid JSON.");
	}
	if (!Array.isArray(manifest)) throw requestError(400, "x-pf-manifest must be a JSON array.");
	if (manifest.length === 0) throw requestError(400, "Empty manifest.");
	if (manifest.length > C.MAX_BATCH_ITEMS) throw requestError(400, "A batch can contain at most " + C.MAX_BATCH_ITEMS + " images.");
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
		if (!entry || typeof entry !== "object" || Array.isArray(entry)) throw requestError(400, label + " must be an object { w, h, name }.");
		let name = entry.name;
		if (name === undefined || name === null) name = "";
		if (typeof name !== "string") throw requestError(400, label + ": name must be a string.");
		name = name.trim();
		// An over-long name (e.g. a long workflow template) must never fail the
		// whole chunk: shorten it, keeping whole code points.
		if (name.length > C.MAX_NAME_CHARS) name = Array.from(name).slice(0, C.MAX_NAME_CHARS).join("").trim();
		if (name === "") name = "Icon_" + (i + 1);
		const w = entry.w;
		const h = entry.h;
		const dimensionError = typeof w === "number" && typeof h === "number" ? validateDimensions(w, h) : validateDimensions(NaN, NaN);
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
		if (expectedBytes > C.MAX_REQUEST_BYTES) {
			throw requestError(413, "Batch pixel data exceeds the " + Math.floor(C.MAX_REQUEST_BYTES / 1024 / 1024) + " MiB request limit. Send smaller chunks.");
		}
	}
	return { mode, sub, items, expectedBytes, needsSave, needsUpload };
}

// Yield between CPU-heavy PNG encodes so /ping stays snappy.
const yieldTick = () => new Promise((r) => setImmediate(r));

// Saves run sequentially in manifest order (deterministic "(2)" suffixes);
// uploads then run through the shared slot pool. One entry failing never fails
// the others. Results come back in manifest order.
async function processBatch(parsed, body) {
	const { items, sub } = parsed;
	const results = items.map((it) => ({ name: it.name, savedPath: null, imageId: null }));
	const dir = sub ? path.join(runtime.saveDir(), sub) : runtime.saveDir();
	const pending = [];

	for (const it of items) {
		const r = results[it.index];
		const wantsSave = it.mode !== "upload";
		const wantsUpload = it.mode !== "save";
		let png;
		try {
			png = encodePng(body.subarray(it.offset, it.offset + it.size), it.w, it.h);
		} catch (err) {
			const msg = "Could not encode PNG: " + errText(err);
			if (wantsSave) { r.saveError = msg; batchTick("fail"); }
			if (wantsUpload) { r.uploadError = msg; batchTick("fail"); }
			continue;
		}
		if (wantsSave) {
			try {
				r.savedPath = r.path = writePng(dir, it.name, png);
				batchTick("save");
			} catch (err) {
				r.saveError = "Could not save: " + errText(err);
				batchTick("fail");
				runtime.log("✗ " + shortName(it.name) + ": " + r.saveError, "error");
			}
		}
		if (wantsUpload) pending.push({ it, png });
		await yieldTick();
	}

	// A rejected key fails every remaining upload the same way, so stop sending
	// them to Roblox once one comes back 401/403.
	let authFailure = null;
	await Promise.all(pending.map(({ it, png }) => {
		const r = results[it.index];
		const fail = (msg) => {
			r.uploadError = msg;
			batchTick("fail");
			runtime.log("✗ " + shortName(it.name) + ": " + msg, "error");
		};
		if (authFailure) { fail(authFailure); return null; }
		return uploadPng(it.name, png, () => authFailure).then(({ imageId, ms }) => {
			r.imageId = imageId;
			r.uploadMs = ms;
			batchTick("upload");
		}, (err) => {
			if (err && err.authRejected && !authFailure) authFailure = err.message;
			fail(errText(err));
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
		if (parsed.needsUpload && !runtime.canUpload()) throw requestError(400, NOT_SET_UP);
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
			: errText(err);
		return json(res, 400, { error: msg });
	}
	if (body.length !== parsed.expectedBytes) {
		return json(res, 400, { error: "Batch pixel data is " + body.length + " bytes, but the manifest describes " + parsed.expectedBytes + "." });
	}
	const n = parsed.items.length;
	runtime.log("⇢ Batch of " + n + " icon" + (n === 1 ? "" : "s") + " (" + parsed.mode + ")", "info");
	return json(res, 200, { results: await processBatch(parsed, body) });
}

// ---------- single-image routes ----------

async function handleSave(req, res) {
	const rawName = decodeTextHeader(req.headers, "x-pf-name", "Icon");
	try {
		const width = Number(req.headers["x-pf-width"]);
		const height = Number(req.headers["x-pf-height"]);
		const dimensionError = validateDimensions(width, height);
		if (dimensionError) return json(res, 400, { error: dimensionError });
		const rgba = await readBody(req);
		const chunkSize = width * height * 4;
		const sub = safeSubdir(decodeTextHeader(req.headers, "x-pf-subdir", ""));
		const dir = sub ? path.join(runtime.saveDir(), sub) : runtime.saveDir();
		if (rgba.length > chunkSize) return handleLegacyMultiSave(res, rgba, chunkSize, width, height, rawName, dir);
		if (rgba.length !== chunkSize) return json(res, 400, { error: `Pixel data is ${rgba.length} bytes, expected ${chunkSize}.` });
		const outPath = writePng(dir, rawName, encodePng(rgba, width, height));
		batchTick("save");
		return json(res, 200, { path: outPath });
	} catch (err) {
		batchTick("fail");
		runtime.log("✗ " + shortName(rawName) + ": " + errText(err), "error");
		return json(res, err && err.statusCode ? err.statusCode : 502, { error: errText(err) });
	}
}

// Legacy multi-image /save (superseded by /batch, kept for old callers): the
// body holds several w*h*4 images, the name header is "mode:Name1,Name2,...".
async function handleLegacyMultiSave(res, rgba, chunkSize, width, height, rawName, dir) {
	let mode = "save";
	let nameStr = rawName;
	const colonIdx = rawName.indexOf(":");
	if (colonIdx > 0 && BATCH_MODES.includes(rawName.slice(0, colonIdx))) {
		mode = rawName.slice(0, colonIdx);
		nameStr = rawName.slice(colonIdx + 1);
	}
	const names = nameStr.split(",");
	if (rgba.length % chunkSize !== 0) return json(res, 400, { error: "Batch pixel data is truncated or has trailing bytes." });
	const count = rgba.length / chunkSize;
	if (count > C.MAX_BATCH_ITEMS) return json(res, 400, { error: "A batch can contain at most " + C.MAX_BATCH_ITEMS + " images." });
	const results = [];
	for (let i = 0; i < count; i++) {
		const n = safeFileName(names[i] || `Icon_${i + 1}`);
		const png = encodePng(rgba.subarray(i * chunkSize, (i + 1) * chunkSize), width, height);
		let savedPath = null;
		let imageId = null;
		if (mode !== "upload") {
			savedPath = writePng(dir, n, png);
			batchTick("save");
		}
		if (mode !== "save" && runtime.canUpload()) {
			try {
				imageId = (await uploadPng(n, png)).imageId;
				batchTick("upload");
			} catch (upErr) {
				batchTick("fail");
				results.push({ name: n, savedPath, error: errText(upErr) });
				continue;
			}
		}
		results.push({ name: n, savedPath, imageId });
	}
	return json(res, 200, { path: dir, results, count });
}

async function handleUpload(req, res) {
	const name = decodeTextHeader(req.headers, "x-pf-name", "Icon");
	try {
		if (!runtime.canUpload()) return json(res, 400, { error: NOT_SET_UP });
		const width = Number(req.headers["x-pf-width"]);
		const height = Number(req.headers["x-pf-height"]);
		const dimensionError = validateDimensions(width, height);
		if (dimensionError) return json(res, 400, { error: dimensionError });
		const rgba = await readBody(req);
		if (rgba.length !== width * height * 4) {
			return json(res, 400, { error: `Pixel data is ${rgba.length} bytes, expected ${width * height * 4}.` });
		}
		runtime.log("↑ " + shortName(name) + " (" + width + "×" + height + ")", "info");
		const { imageId, ms } = await uploadPng(name, encodePng(rgba, width, height));
		batchTick("upload");
		return json(res, 200, { imageId, durationMs: ms });
	} catch (err) {
		batchTick("fail");
		runtime.log("✗ " + shortName(name) + ": " + errText(err), "error");
		return json(res, err && err.statusCode ? err.statusCode : 502, { error: errText(err) });
	}
}

function pingInfo() {
	return {
		ok: true,
		app: "PixelForge Uploader",
		version: C.PROTOCOL_VERSION, // backward-compatible protocol field
		protocolVersion: C.PROTOCOL_VERSION,
		packageVersion: C.PACKAGE_VERSION,
		packageName: C.PACKAGE_NAME,
		configured: runtime.canUpload(),
		saveDir: runtime.saveDir(),
		features: C.FEATURES.slice(),
		mode: runtime.headless ? "headless" : "dashboard",
		limits: {
			maxBatchItems: C.MAX_BATCH_ITEMS,
			maxRequestBytes: C.MAX_REQUEST_BYTES,
			maxImageDimension: C.MAX_IMAGE_DIMENSION,
			uploadConcurrency: C.UPLOAD_CONCURRENCY,
		},
	};
}

// ---------- agent routes ----------

// The plugin's session header gates everything only Studio may do (approve,
// change permissions, stop): an agent calling localhost does not have it.
async function handleAgent(req, res, pathname, bridge) {
	const h = req.headers;
	const session = typeof h["x-pf-session"] === "string" ? h["x-pf-session"] : "";
	const route = req.method + " " + pathname;
	switch (route) {
		case "GET /agent/tools":
			return json(res, 200, { tools: tools.list() });
		case "GET /agent/state":
			return json(res, 200, bridge.snapshot());
		case "POST /agent/call": {
			const body = await readJson(req);
			const client = String(h["x-pf-client"] || "agent").slice(0, 60);
			return json(res, 200, await bridge.call({ tool: body.tool, args: body.args, client, waitMs: body.waitMs }));
		}
		case "POST /agent/poll": {
			req.resume();
			const cancel = bridge.poll(session, Number(h["x-pf-state"]) || 0, (status, obj) => {
				if (!res.headersSent) json(res, status, obj);
			});
			res.on("close", cancel);
			return undefined;
		}
		case "POST /agent/result": {
			const body = await readBody(req);
			const out = bridge.result(session, String(h["x-pf-id"] || ""), body);
			return json(res, out.status, out.body);
		}
		case "POST /agent/progress": {
			const body = await readJson(req, 64 * 1024);
			const out = bridge.progress(session, String(h["x-pf-id"] || ""), body);
			return json(res, out.status, out.body);
		}
		case "POST /agent/studio": {
			const body = await readJson(req, 64 * 1024);
			const out = bridge.studioAction(session, body);
			return json(res, out.status, out.body);
		}
		default:
			req.resume();
			return json(res, 404, { error: "Not found" });
	}
}

async function handleRequest(req, res, bridge) {
	if (!isLocalHost(req.headers.host)) {
		req.resume();
		return json(res, 403, { error: "PixelForge only answers requests addressed to localhost." });
	}
	let url;
	try {
		url = new URL(req.url, "http://localhost");
	} catch (_) {
		req.resume();
		return json(res, 400, { error: "Bad request URL." });
	}
	const pathname = url.pathname;
	if (pathname.startsWith("/agent/")) {
		if (!req.headers["x-pf-agent"]) {
			req.resume();
			return json(res, 403, { error: "Missing x-pf-agent header." });
		}
		return handleAgent(req, res, pathname, bridge);
	}
	if (req.method === "GET" && pathname === "/ping") return json(res, 200, pingInfo());
	if (req.method === "POST") {
		switch (pathname) {
			case "/upload": return handleUpload(req, res);
			case "/save": return handleSave(req, res);
			case "/batch": return handleBatch(req, res);
			case "/batch-start": {
				req.resume(); // progress signal body is intentionally ignored
				const rawTotal = Number(req.headers["x-pf-total"] || url.searchParams.get("total") || 0);
				batchStart(decodeTextHeader(req.headers, "x-pf-name", url.searchParams.get("name") || "Export"),
					Number.isFinite(rawTotal) && rawTotal > 0 ? Math.floor(rawTotal) : 0);
				return json(res, 200, { ok: true });
			}
			case "/batch-end":
				req.resume();
				batchEnd();
				return json(res, 200, { ok: true });
		}
	}
	req.resume();
	return json(res, 404, { error: "Not found" });
}

// opts.bridge: the agent bridge to serve (default: the process-wide one).
function createHttpServer(opts) {
	const bridge = (opts && opts.bridge) || runtime.bridge || (runtime.bridge = createBridge());
	const server = http.createServer({ maxHeaderSize: C.MAX_HEADER_BYTES }, (req, res) => {
		handleRequest(req, res, bridge).catch((err) => {
			// Last-resort guard: never leave a caller hanging.
			if (!res.headersSent) {
				try { json(res, err && err.statusCode ? err.statusCode : 500, { error: errText(err) }); } catch (_) {}
			}
		});
	});
	// Agent calls (a 60-icon capture) can legitimately run for minutes.
	server.requestTimeout = 0;
	server.on("close", () => bridge.close());
	return server;
}

// Resolves with the listening server, or rejects with the listen error
// (err.code === "EADDRINUSE" when another copy already runs).
function listen(port) {
	return new Promise((resolve, reject) => {
		const server = createHttpServer();
		server.once("error", reject);
		server.listen(port || C.PORT, C.HOST, () => {
			server.removeListener("error", reject);
			resolve(server);
		});
	});
}

module.exports = {
	createHttpServer,
	listen,
	readBody,
	validateDimensions,
	decodeTextHeader,
	parseBatchRequest,
	pingInfo,
	isLocalHost,
};
