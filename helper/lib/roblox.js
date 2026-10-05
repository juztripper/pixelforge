"use strict";
// Open Cloud: the ONLY code that talks to Roblox. Uploads PNGs as
// assetType "Image" (the id that renders in ImageLabel.Image), retries 429/5xx
// politely, and polls the operation on an adaptive schedule.

const https = require("https");
const crypto = require("crypto");
const C = require("./constants");
const runtime = require("./runtime");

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
		const limit = timeoutMs || C.ROBLOX_REQUEST_TIMEOUT_MS;
		req.on("error", reject);
		req.setTimeout(limit, () => {
			req.destroy(new Error("Roblox request timed out after " + Math.round(limit / 1000) + " seconds."));
		});
		if (bodyBuffer) req.write(bodyBuffer);
		req.end();
	});
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Honour Retry-After when Roblox sends it, otherwise back off exponentially
// (with a little jitter). Returns the last response so callers can surface
// the real error once attempts run out.
async function robloxRequestRetry(method, url, headers, bodyBuffer, opts) {
	opts = opts || {};
	const io = runtime.io;
	const maxAttempts = opts.maxAttempts || 5;
	const request = opts.request || io.request || robloxRequest;
	const wait = opts.sleep || io.sleep || sleep;
	const random = opts.random || io.random || Math.random;
	const report = opts.log || ((text) => runtime.log(text, "warn"));
	for (let attempt = 1; ; attempt++) {
		const resp = await request(method, url, headers, bodyBuffer, opts.timeoutMs);
		const retryable = resp.status === 429 || (resp.status >= 500 && resp.status <= 599);
		if (!retryable || attempt >= maxAttempts) return resp;
		const retryAfter = Number(resp.headers && resp.headers["retry-after"]);
		const waitMs = Number.isFinite(retryAfter) && retryAfter > 0
			? Math.min(retryAfter * 1000, 60000)
			: Math.min(1000 * 2 ** (attempt - 1), 30000) + Math.floor(random() * 400);
		const why = resp.status === 429 ? "Rate limited by Roblox" : "Roblox returned " + resp.status;
		report("⏳ " + why + "; waiting " + Math.round(waitMs / 1000) + "s (" + attempt + "/" + (maxAttempts - 1) + ")…");
		await wait(waitMs);
	}
}

// Wait before poll number `i` (0-based): grows along POLL_SCHEDULE_MS, then
// stays at its last value.
function pollDelay(i) {
	return C.POLL_SCHEDULE_MS[Math.min(i, C.POLL_SCHEDULE_MS.length - 1)];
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

// Shared by every route so concurrent requests can't multiply the load.
const uploadSlot = createLimiter(C.UPLOAD_CONCURRENCY);

function authError(status) {
	const err = new Error("API key rejected (HTTP " + status + "). Check asset:write and that it matches the creator.");
	err.authRejected = true;
	return err;
}

// opts (tests): request, sleep, now, random, log, deadlineMs.
async function uploadImage(c, name, pngBuffer, opts) {
	opts = opts || {};
	const io = runtime.io;
	const request = opts.request || io.request || robloxRequest;
	const wait = opts.sleep || io.sleep || sleep;
	const now = opts.now || io.now;
	const deadlineMs = opts.deadlineMs || C.POLL_DEADLINE_MS;
	const creator = c.creatorType === "group" ? { groupId: Number(c.creatorId) } : { userId: Number(c.creatorId) };
	const meta = JSON.stringify({ assetType: "Image", displayName: name || "Icon", description: "Created with PixelForge", creationContext: { creator } });
	// Random so concurrent uploads never share a boundary.
	const boundary = "----PixelForgeUploader" + crypto.randomBytes(12).toString("hex");
	const CRLF = "\r\n";
	const pre = Buffer.from(
		`--${boundary}${CRLF}Content-Disposition: form-data; name="request"${CRLF}Content-Type: application/json${CRLF}${CRLF}${meta}${CRLF}` +
		`--${boundary}${CRLF}Content-Disposition: form-data; name="fileContent"; filename="icon.png"${CRLF}Content-Type: image/png${CRLF}${CRLF}`, "utf8");
	const body = Buffer.concat([pre, pngBuffer, Buffer.from(`${CRLF}--${boundary}--${CRLF}`, "utf8")]);

	const post = await robloxRequestRetry("POST", C.ASSETS_URL, {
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
			poll = await request("GET", C.OPERATION_URL + opId[1], { "x-api-key": c.apiKey }, null,
				Math.max(1000, Math.min(C.POLL_REQUEST_TIMEOUT_MS, left)));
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
// `skipReason()` is checked when the slot opens; a message aborts the queued
// upload without contacting Roblox (e.g. the key was already rejected).
function timedUpload(name, png, skipReason) {
	return uploadSlot(async () => {
		const skip = skipReason && skipReason();
		if (skip) throw new Error(skip);
		const t0 = runtime.io.now();
		const imageId = await uploadImage(runtime.cfg, name, png);
		const ms = Math.max(0, runtime.io.now() - t0);
		runtime.stats.uploads++;
		runtime.stats.uploadMs += ms;
		return { imageId, ms };
	});
}

// Non-destructive key check: Open Cloud authenticates before it validates the
// body, so a junk request reveals whether the key is accepted without ever
// creating an asset. Resolves { ok, message }.
async function testKey() {
	const cfg = runtime.cfg;
	if (!cfg || !cfg.apiKey) return { ok: false, message: "No API key set yet." };
	try {
		const resp = await (runtime.io.request || robloxRequest)("POST", C.ASSETS_URL, {
			"x-api-key": cfg.apiKey,
			"Content-Type": "application/json",
			"Content-Length": 2,
		}, Buffer.from("{}"));
		if (resp.status === 401 || resp.status === 403) {
			return { ok: false, message: "Roblox rejected the key (HTTP " + resp.status + "). Check asset:write and the IP setting." };
		}
		return { ok: true, message: "Roblox accepted your key. You're ready to upload." };
	} catch (e) {
		return { ok: false, message: "Couldn't reach Roblox: " + (e && e.message ? e.message : e) };
	}
}

module.exports = { robloxRequest, robloxRequestRetry, pollDelay, createLimiter, uploadImage, timedUpload, testKey };
