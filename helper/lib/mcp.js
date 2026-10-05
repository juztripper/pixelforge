"use strict";
// MCP server over stdio (newline-delimited JSON-RPC 2.0), launched by the AI
// tool as `npx @rippersgames/pixelforge-uploader mcp`. It forwards tool calls
// to the Uploader on localhost. If no Uploader is running, it starts one
// inside this process (headless: no dashboard; approvals then happen in
// Studio), so connecting an agent needs nothing else running.
// stdout belongs to the protocol: every log line goes to stderr.

const readline = require("readline");
const C = require("./constants");
const runtime = require("./runtime");
const tools = require("./tools");
const client = require("./client");

const SUPPORTED_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

function send(msg) {
	process.stdout.write(JSON.stringify(msg) + "\n");
}

function reply(id, result) {
	send({ jsonrpc: "2.0", id, result });
}

function replyError(id, code, message) {
	send({ jsonrpc: "2.0", id, error: { code, message } });
}

// Make sure an agent-capable Uploader answers on the port; start one here
// when nothing does. Returns null, or an error message for the agent.
let embedded = null;
async function ensureServer() {
	const info = await client.ping();
	if (info) {
		if ((info.features || []).includes("agent-v1")) return null;
		return "An older PixelForge Uploader (" + (info.packageVersion || "unknown version") + ") is running on port " + C.PORT
			+ " and has no agent support. Ask the user to close it and run: " + C.RUN_COMMAND + "@latest";
	}
	if (embedded) return null;
	try {
		runtime.headless = true;
		runtime.cfg = runtime.loadConfig() || {};
		embedded = await require("./server").listen();
		process.stderr.write("PixelForge: started the Uploader in this process on http://localhost:" + C.PORT + "\n");
		return null;
	} catch (err) {
		if (err && err.code === "EADDRINUSE") return (await client.ping()) ? null : "Port " + C.PORT + " is busy with another program.";
		return "Could not start the PixelForge Uploader: " + (err && err.message ? err.message : err);
	}
}

function toContent(res) {
	if (!res.ok) return { content: [{ type: "text", text: res.error || "PixelForge reported an error." }], isError: true };
	const images = res.images || [];
	const body = res.pending ? res : res.result;
	const content = [{ type: "text", text: JSON.stringify(body === undefined ? null : body) }];
	images.forEach((img, i) => {
		if (img.labels && img.labels.some(Boolean)) {
			content.push({ type: "text", text: (images.length > 1 ? "Sheet " + (i + 1) + ": " : "Image: ") + img.labels.join(", ") });
		}
		content.push({ type: "image", data: img.data, mimeType: img.mimeType || "image/png" });
	});
	return { content, isError: false };
}

async function callTool(name, args, clientName) {
	let problem = await ensureServer();
	if (problem) return { ok: false, error: problem };
	try {
		return await client.callTool(name, args, { client: clientName });
	} catch (err) {
		// The dashboard we were using was closed: take over and retry once.
		if (err && err.code === "ECONNREFUSED") {
			problem = await ensureServer();
			if (problem) return { ok: false, error: problem };
			return client.callTool(name, args, { client: clientName });
		}
		throw err;
	}
}

async function handle(msg, ctx) {
	const { id, method, params } = msg;
	const isRequest = id !== undefined && id !== null;
	switch (method) {
		case "initialize": {
			const requested = params && params.protocolVersion;
			ctx.client = (params && params.clientInfo && params.clientInfo.name) || "agent";
			return reply(id, {
				protocolVersion: SUPPORTED_VERSIONS.includes(requested) ? requested : SUPPORTED_VERSIONS[1],
				capabilities: { tools: { listChanged: false } },
				serverInfo: { name: "pixelforge", title: "PixelForge", version: C.PACKAGE_VERSION },
				instructions: tools.INSTRUCTIONS,
			});
		}
		case "ping":
			return isRequest ? reply(id, {}) : undefined;
		case "tools/list":
			return reply(id, { tools: tools.list() });
		case "tools/call": {
			const name = params && params.name;
			if (!tools.get(name)) return replyError(id, -32602, "Unknown tool: " + name);
			try {
				return reply(id, toContent(await callTool(name, (params && params.arguments) || {}, ctx.client)));
			} catch (err) {
				return reply(id, toContent({ ok: false, error: "PixelForge Uploader error: " + (err && err.message ? err.message : err) }));
			}
		}
		default:
			if (isRequest) return replyError(id, -32601, "Method not found: " + method);
			return undefined; // notifications (initialized, cancelled, ...)
	}
}

function run() {
	runtime.headless = true;
	const ctx = { client: "agent" };
	const rl = readline.createInterface({ input: process.stdin, terminal: false });
	rl.on("line", (line) => {
		if (!line.trim()) return;
		let msg;
		try {
			msg = JSON.parse(line);
		} catch (_) {
			return replyError(null, -32700, "Parse error");
		}
		for (const m of Array.isArray(msg) ? msg : [msg]) {
			handle(m, ctx).catch((err) => {
				if (m && m.id !== undefined) replyError(m.id, -32603, String(err && err.message ? err.message : err));
			});
		}
	});
	rl.on("close", () => process.exit(0));
	// Warm up early so Studio can connect before the first tool call.
	ensureServer().then((problem) => { if (problem) process.stderr.write("PixelForge: " + problem + "\n"); });
}

module.exports = { run, toContent, handle, SUPPORTED_VERSIONS };
