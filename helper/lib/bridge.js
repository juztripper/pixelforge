"use strict";
// The agent bridge: AI agents call tools here (via MCP or the CLI); the
// PixelForge plugin in Studio long-polls for them and posts results back.
//
//   agent ──/agent/call──▶ bridge ──(permission check, maybe approval)──▶ queue
//   Studio ──/agent/poll (held ≤10 s)──▶ commands ──run──▶ /agent/result ──▶ agent
//
// A Studio plugin can only make requests (nothing can call into it), so the
// plugin keeps exactly one poll in flight and runs commands concurrently; the
// poll also carries Studio's view of approvals, permissions and activity.
// Only ONE Studio window is the bridge at a time. Permission changes and
// approvals require that Studio session (or the dashboard's own keys).

const crypto = require("crypto");
const runtime = require("./runtime");
const permissions = require("./permissions");
const tools = require("./tools");
const { composeSheets, composeSingle } = require("./sheet");
const C = require("./constants");

// Well inside Studio's HttpService timeout.
const HOLD_MS = 10000;
const SESSION_TTL_MS = 45000;
const TAKEOVER_IDLE_MS = 5000;
const DEFAULT_WAIT_MS = 50000;
const MAX_WAIT_MS = 120000;
const JOB_TTL_MS = 10 * 60 * 1000;
const APPROVAL_TTL_MS = 15 * 60 * 1000;
const MAX_ACTIVITY = 30;

const STUDIO_OFFLINE = "PixelForge in Roblox Studio isn't connected. Ask the user to open their place in Studio, click Agent on the PixelForge toolbar and turn on \"Let AI agents use PixelForge\". (Studio and this Uploader must run on the same computer.)";

const KNOWN_CLIENTS = { "claude-code": "Claude Code", "claude-ai": "Claude", cursor: "Cursor", "cursor-vscode": "Cursor", codex: "Codex", "codex-mcp-client": "Codex", vscode: "VS Code", windsurf: "Windsurf", cli: "CLI" };

function prettyClient(name) {
	const raw = String(name || "agent").trim().slice(0, 40) || "agent";
	return KNOWN_CLIENTS[raw.toLowerCase()] || raw;
}

const isPlainObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const newId = (prefix) => prefix + crypto.randomBytes(4).toString("hex");

function createBridge(opts) {
	opts = opts || {};
	const now = opts.now || (() => Date.now());
	const holdMs = opts.holdMs || HOLD_MS;

	let session = null; // { id, lastSeen, waiter }
	let studioVersion = 1;
	const queue = [];
	const cancels = [];
	const jobs = new Map();
	const approvals = new Map();
	const grants = new Set();
	const clients = new Map();
	const activity = [];

	const sessionAlive = () => !!session && (!!session.waiter || now() - session.lastSeen < SESSION_TTL_MS);

	function bumpStudio() {
		studioVersion++;
		runtime.changed();
		wake();
	}

	function addActivity(text, kind) {
		activity.push({ time: now(), text, kind: kind || "info" });
		while (activity.length > MAX_ACTIVITY) activity.shift();
		runtime.log(text, kind === "agent" ? "agent" : kind);
		bumpStudio();
	}

	// ---------- jobs ----------

	function pendingResponse(job) {
		const waitingUser = job.status === "approval";
		return {
			ok: true,
			pending: true,
			job: job.id,
			status: waitingUser ? "waiting_for_approval" : job.status,
			progress: job.progress || null,
			message: waitingUser
				? "Waiting for the user to approve \"" + job.summary + "\" in Studio or the Uploader window. Call wait with this job."
				: "Still working" + (job.progress ? " (" + job.progress + ")" : "") + ". Call wait with this job.",
		};
	}

	function finish(job, response) {
		if (job.response) return;
		job.response = response;
		job.status = response.ok ? "done" : "failed";
		job.finished = now();
		const idx = queue.indexOf(job);
		if (idx >= 0) queue.splice(idx, 1);
		for (const w of job.waiters.splice(0)) w(response);
		if (!job.readOnly) {
			addActivity((response.ok ? "✓ " : "✗ ") + job.summary + (response.ok ? "" : ": " + response.error), response.ok ? "ok" : "error");
		} else {
			runtime.changed();
		}
	}

	function waitFor(job, waitMs) {
		if (job.response) return Promise.resolve(job.response);
		const ms = Math.max(1000, Math.min(Number(waitMs) || DEFAULT_WAIT_MS, MAX_WAIT_MS));
		return new Promise((resolve) => {
			const timer = setTimeout(() => {
				const i = job.waiters.indexOf(onDone);
				if (i >= 0) job.waiters.splice(i, 1);
				resolve(pendingResponse(job));
			}, ms);
			function onDone(response) {
				clearTimeout(timer);
				resolve(response);
			}
			job.waiters.push(onDone);
		});
	}

	function enqueue(job) {
		if (!sessionAlive()) return finish(job, { ok: false, job: job.id, error: STUDIO_OFFLINE });
		job.status = "queued";
		queue.push(job);
		wake();
		runtime.changed();
	}

	function createJob(def, args, client) {
		const job = {
			id: newId("j"),
			tool: def.name,
			args,
			client,
			categories: def.categories(args),
			summary: def.summary(args),
			readOnly: !!def.readOnly,
			status: "new",
			created: now(),
			progress: null,
			response: null,
			waiters: [],
		};
		jobs.set(job.id, job);
		return job;
	}

	// ---------- approvals ----------

	function requestApproval(job) {
		const approval = { id: newId("a"), job, created: now() };
		approvals.set(approval.id, approval);
		job.status = "approval";
		addActivity(job.client + " wants to: " + job.summary, "agent");
		runtime.emit("approval", approval);
	}

	// decision: "once" | "session" | "deny". `from` names who answered.
	function decide(id, decision, from) {
		const approval = approvals.get(id);
		if (!approval) return false;
		approvals.delete(id);
		const job = approval.job;
		const where = from ? " (" + from + ")" : "";
		if (decision === "deny") {
			addActivity("Denied" + where + ": " + job.summary, "warn");
			finish(job, { ok: false, job: job.id, error: "The user declined: " + job.summary + ". Ask them before trying again." });
			return true;
		}
		if (decision === "session") {
			for (const c of job.categories) grants.add(c);
			addActivity("Allowed for this session" + where + ": " + job.categories.map(permissions.label).join(", "), "ok");
		} else {
			addActivity("Allowed once" + where + ": " + job.summary, "ok");
		}
		enqueue(job);
		bumpStudio();
		return true;
	}

	// ---------- plugin session ----------

	function dropSession(reason) {
		if (!session) return;
		if (session.waiter) {
			clearTimeout(session.waiter.timer);
			session.waiter.respond(200, { commands: [], closed: true });
		}
		session = null;
		grants.clear();
		for (const job of jobs.values()) {
			if (job.status === "queued" || job.status === "running") finish(job, { ok: false, job: job.id, error: reason + ". " + STUDIO_OFFLINE });
		}
		addActivity("Studio disconnected: " + reason, "warn");
	}

	function studioState() {
		return {
			version: studioVersion,
			permissions: runtime.agentPermissions(),
			categories: permissions.CATEGORIES.map(({ id, label, detail }) => ({ id, label, detail })),
			grants: Array.from(grants),
			approvals: Array.from(approvals.values()).map((a) => ({ id: a.id, client: a.job.client, summary: a.job.summary })),
			activity: activity.slice(-12),
			clients: Array.from(clients.entries()).map(([name, c]) => ({ name, calls: c.calls, lastSeen: c.lastSeen })),
			canUpload: runtime.canUpload(),
			packageVersion: C.PACKAGE_VERSION,
		};
	}

	function payload(known) {
		const commands = queue.splice(0).map((job) => {
			job.status = "running";
			job.sentAt = now();
			return { id: job.id, tool: job.tool, args: job.args };
		});
		if (commands.length) runtime.changed();
		const out = { commands };
		if (cancels.length) out.cancel = cancels.splice(0);
		if (known < studioVersion) out.state = studioState();
		return out;
	}

	function wake() {
		if (!session || !session.waiter) return;
		if (!queue.length && !cancels.length && session.waiter.known >= studioVersion) return;
		const w = session.waiter;
		session.waiter = null;
		clearTimeout(w.timer);
		w.respond(200, payload(w.known));
	}

	// One held request per Studio. respond(status, body) is called exactly once;
	// the returned function cancels a held poll whose connection closed.
	function poll(sessionId, known, respond) {
		const t = now();
		if (!session || session.id !== sessionId) {
			const idle = session && !session.waiter && t - session.lastSeen > TAKEOVER_IDLE_MS;
			if (session && !idle) {
				respond(409, { error: "Another Studio window is already connected to this Uploader. Turn agent access off there first." });
				return () => {};
			}
			if (session) dropSession("Replaced by another Studio session");
			session = { id: newId("s"), lastSeen: t, waiter: null };
			addActivity("Studio connected: agents can use PixelForge", "ok");
			respond(200, Object.assign({ session: session.id }, payload(0)));
			return () => {};
		}
		session.lastSeen = t;
		if (session.waiter) {
			// A newer poll supersedes an older one still held.
			const old = session.waiter;
			session.waiter = null;
			clearTimeout(old.timer);
			old.respond(200, { commands: [] });
		}
		if (queue.length || cancels.length || known < studioVersion) {
			respond(200, payload(known));
			return () => {};
		}
		const waiter = { respond, known };
		waiter.timer = setTimeout(() => {
			if (session && session.waiter === waiter) session.waiter = null;
			if (session) session.lastSeen = now();
			respond(200, payload(known));
		}, holdMs);
		session.waiter = waiter;
		return () => {
			clearTimeout(waiter.timer);
			if (session && session.waiter === waiter) {
				session.waiter = null;
				session.lastSeen = now();
			}
		};
	}

	function checkSession(sessionId) {
		if (!session || session.id !== sessionId) return { status: 409, body: { error: "Unknown or expired Studio session." } };
		session.lastSeen = now();
		return null;
	}

	// Body = one line of JSON, then (optionally) the raw RGBA of every image
	// listed in meta.images, concatenated in order.
	function result(sessionId, id, body) {
		const bad = checkSession(sessionId);
		if (bad) return bad;
		const job = jobs.get(id);
		if (!job || job.status !== "running") return { status: 404, body: { error: "Unknown job." } };
		const nl = body.indexOf(10);
		let meta;
		try {
			meta = JSON.parse(body.subarray(0, nl < 0 ? body.length : nl).toString("utf8"));
		} catch (_) {
			finish(job, { ok: false, job: id, error: "Studio sent an unreadable result." });
			return { status: 400, body: { error: "Bad result JSON." } };
		}
		if (!meta.ok) {
			finish(job, { ok: false, job: id, error: String(meta.error || "PixelForge reported an error.") });
			return { status: 200, body: { ok: true } };
		}
		let images = [];
		try {
			images = decodeImages(meta.images, nl < 0 ? Buffer.alloc(0) : body.subarray(nl + 1), job.args && job.args.background, meta.sheet);
		} catch (err) {
			finish(job, { ok: false, job: id, error: "Studio sent unreadable pixels: " + err.message });
			return { status: 400, body: { error: err.message } };
		}
		finish(job, { ok: true, job: id, result: meta.result === undefined ? null : meta.result, images });
		return { status: 200, body: { ok: true } };
	}

	function progress(sessionId, id, body) {
		const bad = checkSession(sessionId);
		if (bad) return bad;
		const job = jobs.get(id);
		if (job && job.status === "running") {
			job.progress = String((body && body.text) || "").slice(0, 200);
			runtime.changed();
		}
		return { status: 200, body: { ok: true } };
	}

	function setPermission(category, mode) {
		if (!permissions.MODES.includes(mode) || !permissions.CATEGORIES.some((c) => c.id === category)) return false;
		const next = runtime.agentPermissions();
		next[category] = mode;
		runtime.setAgentPermissions(next);
		if (mode !== "ask") grants.delete(category);
		addActivity(permissions.label(category) + ": " + mode, "info");
		return true;
	}

	function resetPermissions() {
		runtime.setAgentPermissions(permissions.defaults());
		grants.clear();
		addActivity("Agent permissions reset to recommended", "info");
	}

	// Stop: drop queued work and open approvals; ask Studio to stop what runs.
	function stopAll(from) {
		for (const approval of approvals.values()) {
			finish(approval.job, { ok: false, job: approval.job.id, error: "Stopped by the user." });
		}
		approvals.clear();
		for (const job of queue.slice()) finish(job, { ok: false, job: job.id, error: "Stopped by the user." });
		for (const job of jobs.values()) if (job.status === "running") cancels.push(job.id);
		addActivity("Agent work stopped" + (from ? " (" + from + ")" : ""), "warn");
	}

	// Studio-only actions, authenticated by the plugin's session id.
	function studioAction(sessionId, body) {
		const bad = checkSession(sessionId);
		if (bad) return bad;
		switch (body && body.action) {
			case "decide":
				return { status: 200, body: { ok: decide(String(body.id), ["once", "session", "deny"].includes(body.decision) ? body.decision : "deny", "Studio") } };
			case "permission":
				return { status: 200, body: { ok: setPermission(String(body.category), String(body.mode)) } };
			case "resetPermissions":
				resetPermissions();
				return { status: 200, body: { ok: true } };
			case "stop":
				stopAll("Studio");
				return { status: 200, body: { ok: true } };
			case "bye":
				dropSession("agent access turned off in Studio");
				return { status: 200, body: { ok: true } };
			default:
				return { status: 400, body: { error: "Unknown action." } };
		}
	}

	// ---------- agent side ----------

	function touchClient(name) {
		const c = clients.get(name) || { calls: 0, lastSeen: 0 };
		c.calls++;
		c.lastSeen = now();
		clients.set(name, c);
	}

	async function statusCall(client, def) {
		const perms = runtime.agentPermissions();
		const out = {
			uploader: { version: C.PACKAGE_VERSION, canUpload: runtime.canUpload(), saveDir: runtime.saveDir() },
			permissions: perms,
			grantedThisSession: Array.from(grants),
			studio: { connected: sessionAlive() },
		};
		if (out.studio.connected && permissions.resolve(perms, ["look"], grants) === "allow") {
			const job = createJob(def, {}, client);
			enqueue(job);
			const res = await waitFor(job, 15000);
			if (res.ok && !res.pending) Object.assign(out.studio, res.result);
			else if (!res.ok) out.studio.error = res.error;
			else out.studio.busy = true;
		} else if (!out.studio.connected) {
			out.studio.help = STUDIO_OFFLINE;
		}
		return { ok: true, result: out, images: [] };
	}

	async function call({ tool, args, client, waitMs }) {
		const def = tools.get(String(tool || ""));
		if (!def) return { ok: false, error: "Unknown tool \"" + tool + "\". Tools: " + tools.TOOLS.map((t) => t.name).join(", ") + "." };
		args = isPlainObject(args) ? args : {};
		client = prettyClient(client);
		touchClient(client);
		runtime.changed();
		if (def.name === "wait") {
			const job = jobs.get(String(args.job || ""));
			if (!job) return { ok: false, error: "Unknown or expired job \"" + args.job + "\"." };
			return waitFor(job, args.waitSeconds ? args.waitSeconds * 1000 : waitMs);
		}
		if (def.name === "status") return statusCall(client, def);
		const job = createJob(def, args, client);
		const mode = permissions.resolve(runtime.agentPermissions(), job.categories, grants);
		if (mode === "block") {
			const names = job.categories.map(permissions.label).join(" + ");
			finish(job, { ok: false, job: job.id, error: "The user has blocked agents from \"" + names + "\". They can change this in the PixelForge Agent panel in Studio or the AI agents view in the Uploader window." });
			return job.response;
		}
		if (!sessionAlive()) {
			finish(job, { ok: false, job: job.id, error: STUDIO_OFFLINE });
			return job.response;
		}
		if (mode === "ask") {
			requestApproval(job);
		} else {
			if (!job.readOnly) addActivity(client + ": " + job.summary, "agent");
			enqueue(job);
		}
		return waitFor(job, waitMs);
	}

	// ---------- housekeeping ----------

	function sweep() {
		const t = now();
		if (session && !session.waiter && t - session.lastSeen > SESSION_TTL_MS) dropSession("Studio stopped responding");
		for (const approval of approvals.values()) {
			if (t - approval.created > APPROVAL_TTL_MS) {
				approvals.delete(approval.id);
				finish(approval.job, { ok: false, job: approval.job.id, error: "Nobody approved \"" + approval.job.summary + "\" in time." });
			}
		}
		for (const [id, job] of jobs) if (job.finished && t - job.finished > JOB_TTL_MS) jobs.delete(id);
	}
	const sweeper = setInterval(sweep, 5000);
	if (sweeper.unref) sweeper.unref();

	function snapshot() {
		const list = Array.from(jobs.values());
		return Object.assign(studioState(), {
			connected: sessionAlive(),
			running: list.filter((j) => j.status === "running").map((j) => ({ id: j.id, client: j.client, summary: j.summary, progress: j.progress })),
			queued: list.filter((j) => j.status === "queued").length,
		});
	}

	function close() {
		clearInterval(sweeper);
		if (session && session.waiter) {
			clearTimeout(session.waiter.timer);
			session.waiter.respond(200, { commands: [], closed: true });
			session.waiter = null;
		}
	}

	return { call, poll, result, progress, studioAction, decide, setPermission, resetPermissions, stopAll, snapshot, sweep, close, isConnected: sessionAlive };
}

// Decode the plugin's images and compose them: one image stays one PNG, more
// become labelled contact sheets. Returns MCP-shaped image blocks.
function decodeImages(list, bin, background, forceSheet) {
	if (!Array.isArray(list) || list.length === 0) return [];
	let offset = 0;
	const images = list.slice(0, 200).map((m) => {
		const w = Number(m && m.w);
		const h = Number(m && m.h);
		if (!Number.isInteger(w) || !Number.isInteger(h) || w < 1 || h < 1 || w > 4096 || h > 4096) throw new Error("bad image size");
		const size = w * h * 4;
		if (offset + size > bin.length) throw new Error("pixel data is shorter than described");
		const rgba = bin.subarray(offset, offset + size);
		offset += size;
		return { rgba, w, h, label: m.label ? String(m.label).slice(0, 40) : "" };
	});
	const pages = images.length === 1 && !forceSheet
		? [composeSingle(images[0], { background })]
		: composeSheets(images, { background });
	return pages.map((p) => ({ mimeType: "image/png", data: p.png.toString("base64"), labels: p.labels }));
}

module.exports = { createBridge, prettyClient, decodeImages, STUDIO_OFFLINE };
