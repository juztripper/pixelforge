"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { PassThrough } = require("node:stream");

const uploader = require("../src.js");

test("PNG encoder writes a valid RGBA PNG header and dimensions", () => {
	const png = uploader.encodePng(Buffer.from([255, 0, 0, 255, 0, 255, 0, 128]), 2, 1);
	assert.deepEqual(png.subarray(0, 8), Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]));
	assert.equal(png.subarray(12, 16).toString("ascii"), "IHDR");
	assert.equal(png.readUInt32BE(16), 2);
	assert.equal(png.readUInt32BE(20), 1);
	assert.equal(png[24], 8);
	assert.equal(png[25], 6);
});

test("filename and subfolder sanitizers cannot escape the destination", () => {
	assert.equal(uploader.safeFileName(" ../Bad:<Icon>?  "), "BadIcon");
	assert.equal(uploader.safeFileName("..."), "Icon");
	assert.equal(uploader.safeSubdir("../../Batch\\Name"), "BatchName");
	assert.equal(uploader.safeSubdir("  "), "");
	assert.equal(uploader.safeFileName("con"), "_con");
	assert.equal(uploader.safeSubdir("NUL"), "_NUL");
	assert.equal(Array.from(uploader.safeFileName("🐾".repeat(300))).length, 120);
});

test("unique PNG paths never overwrite an existing export", () => {
	const dir = fs.mkdtempSync(path.join(__dirname, ".tmp-"));
	try {
		fs.writeFileSync(path.join(dir, "Icon.png"), "one");
		fs.writeFileSync(path.join(dir, "Icon (2).png"), "two");
		assert.equal(uploader.uniquePngPath(dir, "Icon"), path.join(dir, "Icon (3).png"));
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});

test("dimensions accept PixelForge output bounds only", () => {
	assert.equal(uploader.validateDimensions(1, 4096), null);
	assert.match(uploader.validateDimensions(0, 64), /whole numbers/);
	assert.match(uploader.validateDimensions(4097, 64), /whole numbers/);
	assert.match(uploader.validateDimensions(64.5, 64), /whole numbers/);
	assert.match(uploader.validateDimensions(Infinity, 64), /whole numbers/);
});

test("UTF-8 base64 headers take precedence over the ASCII fallback", () => {
	const original = "Ícone_日本_🐾";
	const headers = {
		"x-pf-name": "cone__",
		"x-pf-name-b64": Buffer.from(original, "utf8").toString("base64"),
	};
	assert.equal(uploader.decodeTextHeader(headers, "x-pf-name", "Icon"), original);
	assert.equal(uploader.decodeTextHeader({ "x-pf-name": "Legacy" }, "x-pf-name", "Icon"), "Legacy");
});

test("request bodies are rejected when their declared or streamed size exceeds the cap", async () => {
	const declared = new PassThrough();
	declared.headers = { "content-length": "5" };
	await assert.rejects(uploader.readBody(declared, 4), (err) => err.statusCode === 413);

	const streamed = new PassThrough();
	streamed.headers = {};
	const body = uploader.readBody(streamed, 4);
	streamed.end(Buffer.alloc(5));
	await assert.rejects(body, (err) => err.statusCode === 413);
});

test("Roblox retry handling backs off for transient failures and returns success", async () => {
	const responses = [
		{ status: 500, headers: {} },
		{ status: 429, headers: { "retry-after": "2" } },
		{ status: 200, headers: {}, json: { ok: true } },
	];
	const waits = [];
	const response = await uploader.robloxRequestRetry("GET", "https://example.invalid", {}, null, {
		request: async () => responses.shift(),
		sleep: async (ms) => waits.push(ms),
		random: () => 0,
		log: () => {},
	});
	assert.equal(response.status, 200);
	assert.deepEqual(waits, [1000, 2000]);
});

test("package and protocol versions are explicit", () => {
	assert.equal(uploader.PACKAGE_VERSION, require("../package.json").version);
	assert.equal(uploader.PROTOCOL_VERSION, "6");
});

// ---------- adaptive operation polling ----------

// A fake clock that only advances when the code under test sleeps.
function fakeClock() {
	const clock = { t: 0, waits: [] };
	clock.now = () => clock.t;
	clock.sleep = async (ms) => { clock.waits.push(ms); clock.t += ms; };
	return clock;
}

const CFG = { apiKey: "test-key-1234567890", creatorType: "user", creatorId: "1" };
const pendingPost = { status: 200, headers: {}, json: { path: "operations/op-1", done: false } };

test("poll schedule starts fast and caps at 1.5s", () => {
	assert.deepEqual([0, 1, 2, 3, 4, 5, 6, 20].map(uploader.pollDelay), [250, 400, 600, 900, 1200, 1500, 1500, 1500]);
});

test("uploadImage polls on the adaptive schedule until the operation is done", async () => {
	const clock = fakeClock();
	let polls = 0;
	const id = await uploader.uploadImage(CFG, "Sword", Buffer.from("png"), {
		now: clock.now,
		sleep: clock.sleep,
		log: () => {},
		request: async (method) => {
			if (method === "POST") return pendingPost;
			polls++;
			return polls < 7
				? { status: 200, headers: {}, json: { done: false } }
				: { status: 200, headers: {}, json: { done: true, response: { assetId: 999 } } };
		},
	});
	assert.equal(id, "999");
	assert.deepEqual(clock.waits, [250, 400, 600, 900, 1200, 1500, 1500]);
});

test("uploadImage returns immediately when the POST is already done", async () => {
	const clock = fakeClock();
	const id = await uploader.uploadImage(CFG, "Sword", Buffer.from("png"), {
		now: clock.now,
		sleep: clock.sleep,
		request: async () => ({ status: 200, headers: {}, json: { done: true, response: { assetId: "42" } } }),
	});
	assert.equal(id, "42");
	assert.deepEqual(clock.waits, []);
});

test("uploadImage keeps polling through transient errors and times out at the deadline", async () => {
	const clock = fakeClock();
	let calls = 0;
	await assert.rejects(uploader.uploadImage(CFG, "Sword", Buffer.from("png"), {
		now: clock.now,
		sleep: clock.sleep,
		request: async (method) => {
			if (method === "POST") return pendingPost;
			calls++;
			if (calls % 3 === 0) throw new Error("ECONNRESET");
			return { status: calls % 3 === 1 ? 503 : 200, headers: {}, json: { done: false } };
		},
	}), /Timed out waiting for Roblox to finish processing the asset/);
	const total = clock.waits.reduce((a, b) => a + b, 0);
	assert.equal(total, uploader.POLL_DEADLINE_MS);
	assert.ok(clock.waits.every((ms) => ms > 0 && ms <= 1500));
});

test("uploadImage surfaces a rejected key and a rejected asset", async () => {
	const clock = fakeClock();
	await assert.rejects(uploader.uploadImage(CFG, "X", Buffer.from("png"), {
		now: clock.now, sleep: clock.sleep,
		request: async () => ({ status: 403, headers: {}, json: {}, raw: "" }),
	}), (err) => err.authRejected === true && /API key rejected/.test(err.message));
	await assert.rejects(uploader.uploadImage(CFG, "X", Buffer.from("png"), {
		now: clock.now, sleep: clock.sleep,
		request: async (method) => method === "POST" ? pendingPost
			: { status: 200, headers: {}, json: { done: true, error: { message: "moderated" } } },
	}), /Asset rejected: moderated/);
});

// ---------- /batch manifest validation ----------

function manifestHeaders(manifest, extra) {
	return Object.assign({ "x-pf-manifest": typeof manifest === "string" ? manifest : JSON.stringify(manifest) }, extra || {});
}

test("parseBatchRequest accepts a valid manifest and computes offsets", () => {
	const name = "Épée_日本";
	const parsed = uploader.parseBatchRequest({
		"x-pf-manifest-b64": Buffer.from(JSON.stringify([{ w: 2, h: 2, name }, { w: 1, h: 3, name: "B", mode: "save" }]), "utf8").toString("base64"),
		"x-pf-mode": "both",
	});
	assert.equal(parsed.mode, "both");
	assert.equal(parsed.expectedBytes, 16 + 12);
	assert.deepEqual(parsed.items.map((it) => [it.name, it.offset, it.size, it.mode]), [[name, 0, 16, "both"], ["B", 16, 12, "save"]]);
	assert.equal(parsed.needsSave, true);
	assert.equal(parsed.needsUpload, true);
	// Raw UTF-8 bytes in a plain header arrive as latin1 text in Node.
	const latin1 = Buffer.from(JSON.stringify([{ w: 1, h: 1, name }]), "utf8").toString("latin1");
	assert.equal(uploader.parseBatchRequest({ "x-pf-manifest": latin1 }).items[0].name, name);
	// Missing names get stable defaults.
	assert.equal(uploader.parseBatchRequest(manifestHeaders([{ w: 1, h: 1 }])).items[0].name, "Icon_1");
});

test("parseBatchRequest rejects malformed manifests with 400", () => {
	const bad = [
		[{}, /Missing x-pf-manifest/],
		[manifestHeaders("{not json"), /not valid JSON/],
		[manifestHeaders({ w: 1, h: 1 }), /must be a JSON array/],
		[manifestHeaders([]), /Empty manifest/],
		[manifestHeaders([{ w: 0, h: 64, name: "A" }]), /whole numbers/],
		[manifestHeaders([{ w: 4097, h: 64, name: "A" }]), /whole numbers/],
		[manifestHeaders([{ w: 2.5, h: 64, name: "A" }]), /whole numbers/],
		[manifestHeaders([{ w: "64", h: 64, name: "A" }]), /whole numbers/],
		[manifestHeaders([null]), /must be an object/],
		[manifestHeaders([{ w: 1, h: 1, name: 5 }]), /name must be a string/],
		[manifestHeaders([{ w: 1, h: 1, name: "A" }], { "x-pf-mode": "delete" }), /Invalid batch mode/],
		[manifestHeaders([{ w: 1, h: 1, name: "A", mode: "nope" }]), /invalid mode/],
		[manifestHeaders(new Array(uploader.MAX_BATCH_ITEMS + 1).fill({ w: 1, h: 1 })), /at most/],
	];
	for (const [headers, pattern] of bad) {
		assert.throws(() => uploader.parseBatchRequest(headers), (err) => err.statusCode === 400 && pattern.test(err.message), JSON.stringify(headers).slice(0, 80));
	}
	assert.throws(() => uploader.parseBatchRequest(manifestHeaders(new Array(5).fill({ w: 4096, h: 4096 }))), (err) => err.statusCode === 413);
});

test("limiter never runs more than its maximum at once", async () => {
	const limit = uploader.createLimiter(3);
	let active = 0;
	let peak = 0;
	const results = await Promise.all(Array.from({ length: 10 }, (_, i) => limit(async () => {
		active++;
		peak = Math.max(peak, active);
		await new Promise((r) => setTimeout(r, 5));
		active--;
		if (i === 4) throw new Error("boom");
		return i;
	}).catch((e) => e.message)));
	assert.equal(peak, 3);
	assert.deepEqual(results, [0, 1, 2, 3, "boom", 5, 6, 7, 8, 9]);
});

// ---------- HTTP routes against a mocked Roblox ----------

const http = require("node:http");

function send(port, method, urlPath, headers, body) {
	return new Promise((resolve, reject) => {
		const req = http.request({ host: "127.0.0.1", port, method, path: urlPath, headers }, (res) => {
			const chunks = [];
			res.on("data", (c) => chunks.push(c));
			res.on("end", () => resolve({ status: res.statusCode, body: JSON.parse(Buffer.concat(chunks).toString("utf8")) }));
		});
		req.on("error", reject);
		req.end(body || undefined);
	});
}

// Roblox stand-in: names starting with "Bad" are rejected, the rest succeed
// after a short delay so concurrency is observable.
function mockRoblox(opts) {
	opts = opts || {};
	const state = { active: 0, peak: 0, posts: 0 };
	state.request = async (method, url, headers, body) => {
		if (method !== "POST") return { status: 200, headers: {}, json: { done: false } };
		state.posts++;
		const name = JSON.parse(/name="request"\r\nContent-Type: application\/json\r\n\r\n(.*?)\r\n/.exec(body.toString("utf8"))[1]).displayName;
		state.active++;
		state.peak = Math.max(state.peak, state.active);
		await new Promise((r) => setTimeout(r, opts.delayMs || 5));
		state.active--;
		if (opts.status) return { status: opts.status, headers: {}, json: {}, raw: "" };
		if (name.startsWith("Bad")) return { status: 400, headers: {}, json: { message: "bad image " + name }, raw: "" };
		return { status: 200, headers: {}, json: { done: true, response: { assetId: "id-" + name } } };
	};
	return state;
}

async function withServer(fn, { mock, config } = {}) {
	const dir = fs.mkdtempSync(path.join(__dirname, ".tmp-"));
	const prevEnv = process.env.PIXELFORGE_SAVE_DIR;
	process.env.PIXELFORGE_SAVE_DIR = dir;
	const logs = [];
	const prevRt = uploader._setRuntime({ request: mock ? mock.request : null, sleep: async () => {}, logSink: (l) => logs.push(l) });
	uploader._setConfig(config === undefined ? CFG : config);
	const server = uploader.createHttpServer();
	await new Promise((r) => server.listen(0, "127.0.0.1", r));
	try {
		await fn({ port: server.address().port, dir, logs });
	} finally {
		await new Promise((r) => server.close(r));
		uploader._setRuntime(prevRt);
		uploader._setConfig(null);
		if (prevEnv === undefined) delete process.env.PIXELFORGE_SAVE_DIR; else process.env.PIXELFORGE_SAVE_DIR = prevEnv;
		fs.rmSync(dir, { recursive: true, force: true });
	}
}

function batchRequest(port, manifest, mode, extraHeaders, bodyOverride) {
	const body = bodyOverride || Buffer.alloc(manifest.reduce((n, e) => n + e.w * e.h * 4, 0), 200);
	return send(port, "POST", "/batch", Object.assign({
		"x-pf-manifest": JSON.stringify(manifest),
		"x-pf-mode": mode,
		"Content-Type": "application/octet-stream",
		"Content-Length": body.length,
	}, extraHeaders || {}), body);
}

test("/ping keeps its fields and advertises batch-v2 + agent-v1", async () => {
	await withServer(async ({ port, dir }) => {
		const res = await send(port, "GET", "/ping", {});
		assert.equal(res.status, 200);
		for (const key of ["ok", "app", "version", "protocolVersion", "packageVersion", "configured", "saveDir"]) {
			assert.ok(key in res.body, key);
		}
		assert.equal(res.body.version, "6");
		assert.equal(res.body.configured, true);
		assert.equal(res.body.saveDir, dir);
		assert.deepEqual(res.body.features, ["batch-v2", "agent-v1"]);
		assert.equal(res.body.limits.maxBatchItems, uploader.MAX_BATCH_ITEMS);
	});
});

test("/batch rejects bad sums, bad dimensions and bad JSON with 400", async () => {
	await withServer(async ({ port }) => {
		const manifest = [{ w: 2, h: 2, name: "A" }, { w: 1, h: 1, name: "B" }];
		let res = await batchRequest(port, manifest, "save", null, Buffer.alloc(19));
		assert.equal(res.status, 400);
		assert.match(res.body.error, /19 bytes, but the manifest describes 20/);
		res = await batchRequest(port, manifest, "save", null, Buffer.alloc(21));
		assert.equal(res.status, 400);
		res = await batchRequest(port, [{ w: 5000, h: 1, name: "A" }], "save", null, Buffer.alloc(4));
		assert.equal(res.status, 400);
		assert.match(res.body.error, /whole numbers/);
		res = await send(port, "POST", "/batch", { "x-pf-manifest": "[{", "Content-Length": 4 }, Buffer.alloc(4));
		assert.equal(res.status, 400);
		assert.match(res.body.error, /not valid JSON/);
	});
});

test("/batch refuses uploads in save-only mode but still saves", async () => {
	await withServer(async ({ port, dir }) => {
		let res = await batchRequest(port, [{ w: 1, h: 1, name: "A" }], "upload");
		assert.equal(res.status, 400);
		assert.match(res.body.error, /isn't set up/);
		res = await batchRequest(port, [{ w: 1, h: 1, name: "A" }], "save", { "x-pf-subdir": "../Pack" });
		assert.equal(res.status, 200);
		assert.equal(res.body.results[0].path, path.join(dir, "Pack", "A.png"));
		assert.ok(fs.existsSync(path.join(dir, "Pack", "A.png")));
	}, { config: {} });
});

test("/batch returns mixed results in manifest order with bounded concurrency", async () => {
	const mock = mockRoblox({ delayMs: 15 });
	await withServer(async ({ port, dir, logs }) => {
		const names = ["A", "Bad1", "C", "D", "Bad2", "F", "G", "H", "I", "J"];
		const manifest = names.map((name, i) => ({ w: 1 + (i % 3), h: 2, name }));
		await send(port, "POST", "/batch-start", { "x-pf-total": "20", "x-pf-name": "Pack" });
		const res = await batchRequest(port, manifest, "both", { "x-pf-subdir": "Pack" });
		await send(port, "POST", "/batch-end", {});
		assert.equal(res.status, 200);
		assert.deepEqual(res.body.results.map((r) => r.name), names);
		for (const [i, r] of res.body.results.entries()) {
			assert.equal(r.savedPath, path.join(dir, "Pack", names[i] + ".png"));
			assert.equal(r.path, r.savedPath);
			if (names[i].startsWith("Bad")) {
				assert.equal(r.imageId, null);
				assert.equal(r.ok, false);
				assert.match(r.uploadError, /Upload failed \(HTTP 400\): bad image/);
				assert.equal(r.error, r.uploadError);
			} else {
				assert.equal(r.imageId, "id-" + names[i]);
				assert.equal(r.ok, true);
				assert.equal(r.error, undefined);
			}
		}
		assert.equal(mock.posts, 10);
		assert.equal(mock.peak, uploader.UPLOAD_CONCURRENCY);
		// Dashboard progress counted every save and upload step.
		assert.ok(logs.some((l) => /Batch "Pack": 10 saved, 8 uploaded, 2 failed/.test(l)), logs.join("\n"));
		assert.ok(logs.some((l) => /Uploaded A · \d+\.\ds/.test(l)), logs.join("\n"));
	}, { mock });
});

test("/batch stops sending uploads once Roblox rejects the key", async () => {
	const mock = mockRoblox({ status: 401 });
	await withServer(async ({ port }) => {
		const manifest = Array.from({ length: 8 }, (_, i) => ({ w: 1, h: 1, name: "N" + i }));
		const res = await batchRequest(port, manifest, "upload");
		assert.equal(res.status, 200);
		assert.ok(res.body.results.every((r) => /API key rejected/.test(r.uploadError)));
		assert.ok(mock.posts <= uploader.UPLOAD_CONCURRENCY, "posts " + mock.posts);
	}, { mock });
});

test("/upload reports its duration", async () => {
	const mock = mockRoblox();
	await withServer(async ({ port }) => {
		const res = await send(port, "POST", "/upload", {
			"x-pf-width": "1", "x-pf-height": "1", "x-pf-name": "Solo", "Content-Length": 4,
		}, Buffer.alloc(4));
		assert.equal(res.status, 200);
		assert.equal(res.body.imageId, "id-Solo");
		assert.equal(typeof res.body.durationMs, "number");
	}, { mock });
});

test("parseBatchRequest shortens over-long names instead of failing the chunk", () => {
	const parsed = uploader.parseBatchRequest(manifestHeaders([{ w: 1, h: 1, name: "x".repeat(250) }]));
	const entry = parsed.items[0];
	assert.ok(entry, "entry parsed");
	assert.equal(entry.name.length, 200);
});
