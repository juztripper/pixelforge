"use strict";
// Agent bridge end-to-end against a fake Studio plugin: long-poll delivery,
// results with images, permissions, approvals, session rules, MCP framing.

const test = require("node:test");
const assert = require("node:assert/strict");
const http = require("node:http");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const uploader = require("../src.js");
const runtime = require("../lib/runtime");
const permissions = require("../lib/permissions");
const tools = require("../lib/tools");
const { composeSheets } = require("../lib/sheet");
const { createBridge, prettyClient } = require("../lib/bridge");
const mcp = require("../lib/mcp");

function send(port, method, urlPath, headers, body) {
	return new Promise((resolve, reject) => {
		const payload = body === undefined ? undefined : Buffer.isBuffer(body) ? body : Buffer.from(JSON.stringify(body));
		const req = http.request({ host: "127.0.0.1", port, method, path: urlPath, headers: Object.assign({ "x-pf-agent": "1" }, headers) }, (res) => {
			const chunks = [];
			res.on("data", (c) => chunks.push(c));
			res.on("end", () => {
				const text = Buffer.concat(chunks).toString("utf8");
				let json = null;
				try { json = JSON.parse(text); } catch (_) {}
				resolve({ status: res.statusCode, body: json });
			});
		});
		req.on("error", reject);
		req.end(payload);
	});
}

// A fake plugin: polls, answers every command through `handler`.
function fakeStudio(port, handler) {
	const studio = { session: "", version: 0, running: true, states: [], cancels: [], seen: [] };
	studio.loop = (async () => {
		while (studio.running) {
			let res;
			try {
				res = await send(port, "POST", "/agent/poll", { "x-pf-session": studio.session, "x-pf-state": String(studio.version) });
			} catch (_) {
				break; // server closed at the end of the test
			}
			if (res.status !== 200) { await new Promise((r) => setTimeout(r, 20)); continue; }
			if (res.body.session) studio.session = res.body.session;
			if (res.body.state) { studio.version = res.body.state.version; studio.states.push(res.body.state); }
			if (res.body.cancel) studio.cancels.push(...res.body.cancel);
			for (const cmd of res.body.commands || []) {
				studio.seen.push(cmd);
				Promise.resolve(handler(cmd)).then(({ meta, bin }) => {
					const body = Buffer.concat([Buffer.from(JSON.stringify(meta) + "\n"), bin || Buffer.alloc(0)]);
					return send(port, "POST", "/agent/result", { "x-pf-session": studio.session, "x-pf-id": cmd.id }, body);
				}).catch(() => {});
			}
		}
	})();
	studio.action = (body) => send(port, "POST", "/agent/studio", { "x-pf-session": studio.session }, body);
	studio.stop = () => {
		studio.running = false;
		return studio.loop;
	};
	return studio;
}

async function withBridge(fn, opts) {
	opts = opts || {};
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pf-agent-"));
	const prevEnv = process.env.PIXELFORGE_SAVE_DIR;
	process.env.PIXELFORGE_SAVE_DIR = dir;
	const prevSave = runtime.saveConfig;
	runtime.saveConfig = (next) => { runtime.cfg = next; runtime.changed(); }; // never touch the real config file
	const prevRt = uploader._setRuntime({ logSink: () => {} });
	uploader._setConfig(opts.config || {});
	const bridge = createBridge({ holdMs: opts.holdMs || 200 });
	const server = uploader.createHttpServer({ bridge });
	await new Promise((r) => server.listen(0, "127.0.0.1", r));
	const port = server.address().port;
	const call = (tool, args, waitMs) => send(port, "POST", "/agent/call", { "x-pf-client": "claude-code" }, { tool, args, waitMs }).then((r) => r.body);
	try {
		await fn({ port, bridge, call });
	} finally {
		bridge.close();
		await new Promise((r) => server.close(r));
		uploader._setRuntime(prevRt);
		uploader._setConfig(null);
		runtime.saveConfig = prevSave;
		if (prevEnv === undefined) delete process.env.PIXELFORGE_SAVE_DIR; else process.env.PIXELFORGE_SAVE_DIR = prevEnv;
		fs.rmSync(dir, { recursive: true, force: true });
	}
}

const rgba = (w, h, v) => Buffer.alloc(w * h * 4, v);

test("permissions resolve to the strictest mode and honour session grants", () => {
	const p = permissions.sanitize({ look: "allow", upload: "ask", save: "block", presets: "nonsense" });
	assert.equal(p.presets, "ask");
	assert.equal(permissions.resolve(p, ["look"], new Set()), "allow");
	assert.equal(permissions.resolve(p, ["upload"], new Set()), "ask");
	assert.equal(permissions.resolve(p, ["upload"], new Set(["upload"])), "allow");
	assert.equal(permissions.resolve(p, ["save", "upload"], new Set(["upload"])), "block");
	assert.deepEqual(permissions.defaults(), { look: "allow", capture: "allow", save: "allow", presets: "ask", library: "ask", upload: "ask" });
});

test("tool catalog: every tool has a schema, categories and a summary", () => {
	for (const t of tools.TOOLS) {
		assert.equal(t.inputSchema.type, "object", t.name);
		assert.ok(Array.isArray(t.categories({})), t.name);
		assert.equal(typeof t.summary({}), "string", t.name);
	}
	assert.deepEqual(tools.get("publish").categories({ mode: "both" }), ["save", "upload"]);
	assert.equal(tools.get("publish").summary({ shots: ["s1", "s2"], mode: "upload", folder: "Pets" }), "Upload 2 icons to Roblox (folder \"Pets\")");
	assert.equal(prettyClient("claude-code"), "Claude Code");
});

test("tool catalog: reading is Look around; changing saved data asks under its own category", () => {
	const cats = (name, args) => tools.get(name).categories(args);
	assert.deepEqual(cats("workflows", { action: "list" }), ["look"]);
	assert.deepEqual(cats("workflows", { action: "preview", name: "W" }), ["look"]);
	assert.deepEqual(cats("workflows", { action: "save", workflow: { name: "W" } }), ["presets"]);
	assert.deepEqual(cats("presets", { action: "save", kind: "scene", name: "Lobby" }), ["presets"]);
	assert.deepEqual(cats("library", {}), ["look"]);
	assert.deepEqual(cats("library", { action: "move", items: ["1"], folder: "Pets" }), ["library"]);
	assert.deepEqual(cats("filmstrip", { action: "import", ids: ["all"] }), ["look"]);
	assert.deepEqual(cats("filmstrip", { action: "send", shots: ["s1"] }), ["capture"]);
	assert.deepEqual(cats("capture_view", {}), ["capture"]);
	assert.equal(tools.get("workflows").summary({ action: "save", workflow: { name: "Pet colors" } }), "Save workflow \"Pet colors\"");
	assert.equal(tools.get("library").summary({ action: "remove", items: ["1", "2"] }), "Library: remove 2 entries (images stay on Roblox)");
	assert.equal(tools.get("capture").summary({ targets: ["a", "b"], workflow: "Pet colors" }), "Run workflow \"Pet colors\" on 2 models");
	assert.equal(tools.get("presets").summary({ action: "delete", kind: "scene", name: "Lobby" }), "Delete view \"Lobby\"");
});

test("contact sheets lay images out in a labelled grid PNG", () => {
	const pages = composeSheets([1, 2, 3, 4, 5].map((i) => ({ rgba: rgba(32, 32, 0), w: 32, h: 32, label: "s" + i })));
	assert.equal(pages.length, 1);
	assert.deepEqual(pages[0].labels, ["s1", "s2", "s3", "s4", "s5"]);
	const png = pages[0].png;
	assert.equal(png.subarray(12, 16).toString("ascii"), "IHDR");
	assert.ok(png.readUInt32BE(16) > 64 && png.readUInt32BE(20) > 64);
	assert.equal(composeSheets(new Array(30).fill({ rgba: rgba(8, 8, 9), w: 8, h: 8 }), { perSheet: 24 }).length, 2);
});

test("agent calls fail clearly while Studio is not connected", async () => {
	await withBridge(async ({ call }) => {
		const res = await call("capture", { targets: ["Workspace/Dog"] });
		assert.equal(res.ok, false);
		assert.match(res.error, /isn't connected/);
		const status = await call("status", {});
		assert.equal(status.ok, true);
		assert.equal(status.result.studio.connected, false);
	});
});

test("commands reach Studio, results come back with a composed image", async () => {
	await withBridge(async ({ port, call }) => {
		const studio = fakeStudio(port, (cmd) => {
			if (cmd.tool === "status") return { meta: { ok: true, result: { place: "Test" } } };
			return {
				meta: { ok: true, result: { shots: [{ id: "s1" }, { id: "s2" }] }, images: [{ w: 16, h: 16, label: "s1" }, { w: 16, h: 16, label: "s2" }] },
				bin: Buffer.concat([rgba(16, 16, 200), rgba(16, 16, 100)]),
			};
		});
		try {
			const res = await call("capture", { targets: ["Workspace/Dog"], variants: [{ label: "A" }, { label: "B" }] });
			assert.equal(res.ok, true, JSON.stringify(res));
			assert.deepEqual(res.result.shots.map((s) => s.id), ["s1", "s2"]);
			assert.equal(res.images.length, 1);
			assert.equal(res.images[0].mimeType, "image/png");
			assert.deepEqual(res.images[0].labels, ["s1", "s2"]);
			const status = await call("status", {});
			assert.equal(status.result.studio.connected, true);
			assert.equal(status.result.studio.place, "Test");
			assert.ok(studio.states.length > 0 && studio.states[0].categories.length === 6);
		} finally {
			await studio.stop();
		}
	});
});

test("ask permissions wait for an approval; deny and session grants work", async () => {
	await withBridge(async ({ port, call, bridge }) => {
		const studio = fakeStudio(port, () => ({ meta: { ok: true, result: { saved: 1 } } }));
		try {
			// Wait for the first state so the session exists.
			while (!studio.session) await new Promise((r) => setTimeout(r, 10));
			const pending = await call("publish", { shots: ["s1"], mode: "upload" }, 300);
			assert.equal(pending.pending, true);
			assert.equal(pending.status, "waiting_for_approval");
			const approval = bridge.snapshot().approvals[0];
			assert.match(approval.summary, /Upload 1 icon to Roblox/);
			assert.equal(approval.client, "Claude Code");
			// Studio denies.
			await studio.action({ action: "decide", id: approval.id, decision: "deny" });
			const denied = await call("wait", { job: pending.job });
			assert.equal(denied.ok, false);
			assert.match(denied.error, /declined/);
			// Next time Studio allows for the session; later uploads skip the prompt.
			const second = await call("publish", { shots: ["s1"], mode: "upload" }, 300);
			await studio.action({ action: "decide", id: bridge.snapshot().approvals[0].id, decision: "session" });
			assert.equal((await call("wait", { job: second.job })).ok, true);
			const third = await call("publish", { shots: ["s2"], mode: "upload" });
			assert.equal(third.ok, true);
			assert.equal(bridge.snapshot().approvals.length, 0);
		} finally {
			await studio.stop();
		}
	});
});

test("blocked categories never reach Studio; only Studio's session can change permissions", async () => {
	await withBridge(async ({ port, call }) => {
		const studio = fakeStudio(port, () => ({ meta: { ok: true, result: {} } }));
		try {
			while (!studio.session) await new Promise((r) => setTimeout(r, 10));
			const forged = await send(port, "POST", "/agent/studio", { "x-pf-session": "nope" }, { action: "permission", category: "upload", mode: "allow" });
			assert.equal(forged.status, 409);
			await studio.action({ action: "permission", category: "save", mode: "block" });
			assert.equal(runtime.agentPermissions().save, "block");
			const res = await call("publish", { shots: ["s1"], mode: "save" });
			assert.equal(res.ok, false);
			assert.match(res.error, /blocked agents from "Save PNGs"/);
			assert.ok(!studio.seen.some((c) => c.tool === "publish"));
		} finally {
			await studio.stop();
		}
	}, { config: {} });
});

test("a second Studio window is refused while the first is live", async () => {
	await withBridge(async ({ port }) => {
		const studio = fakeStudio(port, () => ({ meta: { ok: true, result: {} } }));
		try {
			while (!studio.session) await new Promise((r) => setTimeout(r, 10));
			await new Promise((r) => setTimeout(r, 30)); // first poll is now held
			const other = await send(port, "POST", "/agent/poll", { "x-pf-session": "", "x-pf-state": "0" });
			assert.equal(other.status, 409);
		} finally {
			await studio.stop();
		}
	});
});

test("long jobs answer pending, then wait returns the result; stop cancels", async () => {
	await withBridge(async ({ port, call }) => {
		let release;
		const gate = new Promise((r) => { release = r; });
		const studio = fakeStudio(port, async () => {
			await gate;
			return { meta: { ok: true, result: { done: true } } };
		});
		try {
			while (!studio.session) await new Promise((r) => setTimeout(r, 10));
			const first = await call("edit", { shots: ["all"], effects: {} }, 200);
			assert.equal(first.pending, true);
			release();
			const done = await call("wait", { job: first.job });
			assert.deepEqual(done.result, { done: true });
			const unknown = await call("wait", { job: "j-nope" });
			assert.equal(unknown.ok, false);
			// Stop from Studio drops work still waiting for approval.
			const asking = await call("presets", { action: "delete", name: "Old" }, 200);
			assert.equal(asking.status, "waiting_for_approval");
			await studio.action({ action: "stop" });
			const stopped = await call("wait", { job: asking.job });
			assert.match(stopped.error, /Stopped by the user/);
		} finally {
			await studio.stop();
		}
	});
});

test("agent routes reject browsers: no custom header, or a foreign Host", async () => {
	await withBridge(async ({ port }) => {
		const noHeader = await new Promise((resolve) => {
			const req = http.request({ host: "127.0.0.1", port, method: "POST", path: "/agent/call", headers: { "Content-Type": "text/plain" } }, (res) => { res.resume(); resolve(res.statusCode); });
			req.end("{}");
		});
		assert.equal(noHeader, 403);
		const rebound = await send(port, "GET", "/ping", { host: "evil.example:34890" });
		assert.equal(rebound.status, 403);
		const ok = await send(port, "GET", "/agent/tools", {});
		assert.equal(ok.status, 200);
		assert.ok(ok.body.tools.some((t) => t.name === "capture"));
	});
});

test("MCP framing: initialize, tools/list, and tool results as text + image", async () => {
	const out = [];
	const write = process.stdout.write;
	process.stdout.write = (chunk) => { out.push(JSON.parse(String(chunk))); return true; };
	try {
		const ctx = {};
		await mcp.handle({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", clientInfo: { name: "claude-code" } } }, ctx);
		await mcp.handle({ jsonrpc: "2.0", method: "notifications/initialized" }, ctx);
		await mcp.handle({ jsonrpc: "2.0", id: 2, method: "tools/list" }, ctx);
		await mcp.handle({ jsonrpc: "2.0", id: 3, method: "nope" }, ctx);
	} finally {
		process.stdout.write = write;
	}
	assert.equal(out.length, 3);
	assert.equal(out[0].result.protocolVersion, "2025-06-18");
	assert.equal(out[0].result.serverInfo.name, "pixelforge");
	assert.ok(out[1].result.tools.length >= 10);
	assert.equal(out[2].error.code, -32601);
	const content = mcp.toContent({ ok: true, result: { a: 1 }, images: [{ data: "AAAA", mimeType: "image/png", labels: ["s1", "s2"] }] });
	assert.deepEqual(content.content.map((c) => c.type), ["text", "text", "image"]);
	assert.equal(mcp.toContent({ ok: false, error: "x" }).isError, true);
});
