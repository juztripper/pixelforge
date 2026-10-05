"use strict";
// Tiny HTTP client for the processes that talk TO a running Uploader: the MCP
// server and the CLI. Localhost only.

const http = require("http");
const C = require("./constants");

function request(method, urlPath, body, opts) {
	opts = opts || {};
	return new Promise((resolve, reject) => {
		const payload = body === undefined ? null : Buffer.from(JSON.stringify(body));
		const headers = Object.assign({ "x-pf-agent": "1" }, opts.headers || {});
		if (payload) {
			headers["Content-Type"] = "application/json";
			headers["Content-Length"] = payload.length;
		}
		const req = http.request({ host: C.HOST, port: opts.port || C.PORT, method, path: urlPath, headers }, (res) => {
			const chunks = [];
			res.on("data", (c) => chunks.push(c));
			res.on("end", () => {
				let json = null;
				try { json = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch (_) {}
				resolve({ status: res.statusCode, json });
			});
			res.on("error", reject);
		});
		req.on("error", reject);
		if (opts.timeoutMs) req.setTimeout(opts.timeoutMs, () => req.destroy(new Error("timed out")));
		req.end(payload || undefined);
	});
}

// The running Uploader's /ping, or null when nothing answers.
async function ping(port) {
	try {
		const res = await request("GET", "/ping", undefined, { port, timeoutMs: 2000 });
		return res.status === 200 && res.json && res.json.ok ? res.json : null;
	} catch (_) {
		return null;
	}
}

async function callTool(tool, args, opts) {
	opts = opts || {};
	const waitMs = opts.waitMs || 50000;
	const res = await request("POST", "/agent/call", { tool, args: args || {}, waitMs }, {
		port: opts.port,
		headers: { "x-pf-client": opts.client || "cli" },
		timeoutMs: waitMs + 30000,
	});
	if (!res.json) return { ok: false, error: "The Uploader answered HTTP " + res.status + " without a result." };
	if (res.status !== 200 && res.json.error) return { ok: false, error: res.json.error };
	return res.json;
}

module.exports = { request, ping, callTool };
