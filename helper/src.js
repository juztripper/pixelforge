#!/usr/bin/env node
// PixelForge Uploader - the local companion of the PixelForge Studio plugin.
//
// A Creator Store plugin can't upload an asset itself (HttpService can't reach
// apis.roblox.com, and a REMOTE proxy gets the plugin disabled), but it CAN
// talk to localhost. So the plugin sends captured pixels here and this program
// does everything Roblox-related from the user's own machine: it holds the API
// key, encodes the PNG and uploads it via Open Cloud, or saves the PNG to disk.
//
// Since 2.7 it is also the bridge for AI agents: tools like Claude Code,
// Cursor and Codex connect over MCP (`mcp` command) or the CLI, and the
// plugin in Studio carries out their requests, within the permissions the
// user chose (Agent tab here, or the Agent panel in Studio).
//
// Zero dependencies, plain Node. The code lives in lib/:
//   constants, runtime (shared state + config), png, sheet (contact sheets),
//   files, roblox (Open Cloud), server (HTTP routes), bridge (agent jobs,
//   approvals, permissions), tools (agent tool catalog), mcp, client, cli,
//   clients (connection snippets), tui (the dashboard).
//
// Transport from the plugin (the plugin depends on this exactly):
//   POST /upload  headers x-pf-width, x-pf-height, x-pf-name(-b64); body RGBA
//                 -> 200 { imageId } | { error }
//   POST /save    same, plus optional x-pf-subdir(-b64) -> { path } | { error }
//   POST /batch   "batch-v2": x-pf-manifest(-b64) JSON [{ w, h, name, mode? }],
//                 x-pf-mode, x-pf-subdir; body = every entry's RGBA in order
//                 -> { results: [...] }
//   GET  /ping    -> { ok, version (protocol "6"), packageVersion, configured,
//                      saveDir, features, limits, mode }
//   /agent/*      the agent bridge (see lib/bridge.js and lib/server.js)

"use strict";

// --port N must be applied before the constants are read.
{
	const i = process.argv.indexOf("--port");
	if (i > 1 && process.argv[i + 1]) {
		process.env.PIXELFORGE_PORT = process.argv[i + 1];
		process.argv.splice(i, 2);
	}
}

const C = require("./lib/constants");
const runtime = require("./lib/runtime");
const png = require("./lib/png");
const files = require("./lib/files");
const roblox = require("./lib/roblox");
const server = require("./lib/server");

if (require.main === module) {
	require("./lib/cli").main(process.argv.slice(2)).then((code) => {
		if (typeof code === "number") process.exitCode = code;
	}, (err) => {
		console.error("PixelForge Uploader failed:", err && err.stack ? err.stack : err);
		process.exit(1);
	});
}

// Test hooks: swap the Roblox request layer / clock / log sink, and set the
// live config without the setup wizard. Returns the previous values.
function _setRuntime(overrides) {
	const prev = Object.assign({}, runtime.io);
	Object.assign(runtime.io, overrides || {});
	return prev;
}

function _setConfig(next) {
	runtime.cfg = next;
}

module.exports = {
	FEATURES: C.FEATURES,
	MAX_BATCH_ITEMS: C.MAX_BATCH_ITEMS,
	MAX_IMAGE_DIMENSION: C.MAX_IMAGE_DIMENSION,
	MAX_REQUEST_BYTES: C.MAX_REQUEST_BYTES,
	MIN_IMAGE_DIMENSION: C.MIN_IMAGE_DIMENSION,
	PACKAGE_VERSION: C.PACKAGE_VERSION,
	POLL_DEADLINE_MS: C.POLL_DEADLINE_MS,
	POLL_SCHEDULE_MS: C.POLL_SCHEDULE_MS,
	PROTOCOL_VERSION: C.PROTOCOL_VERSION,
	ROBLOX_REQUEST_TIMEOUT_MS: C.ROBLOX_REQUEST_TIMEOUT_MS,
	UPLOAD_CONCURRENCY: C.UPLOAD_CONCURRENCY,
	createHttpServer: server.createHttpServer,
	createLimiter: roblox.createLimiter,
	decodeTextHeader: server.decodeTextHeader,
	encodePng: png.encodePng,
	parseBatchRequest: server.parseBatchRequest,
	pollDelay: roblox.pollDelay,
	readBody: server.readBody,
	robloxRequestRetry: roblox.robloxRequestRetry,
	safeFileName: files.safeFileName,
	safeSubdir: files.safeSubdir,
	uniquePngPath: files.uniquePngPath,
	uploadImage: roblox.uploadImage,
	validateDimensions: server.validateDimensions,
	_setConfig,
	_setRuntime,
};
