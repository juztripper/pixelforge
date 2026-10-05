"use strict";
// Shared constants. Everything the plugin depends on byte-for-byte (port,
// protocol, limits) lives here so the routes, the bridge and the dashboard
// can never disagree.

const os = require("os");
const path = require("path");
const pkg = require("../package.json");

const PACKAGE_VERSION = pkg.version;
const PACKAGE_NAME = pkg.name;

module.exports = {
	PACKAGE_VERSION,
	PACKAGE_NAME,
	RUN_COMMAND: "npx " + PACKAGE_NAME,
	MCP_COMMAND: ["npx", "-y", PACKAGE_NAME, "mcp"],
	PORT: Number(process.env.PIXELFORGE_PORT || 34890),
	HOST: "127.0.0.1",
	// The plugin compares this exactly; additive features go in FEATURES.
	PROTOCOL_VERSION: "6",
	FEATURES: ["batch-v2", "agent-v1"],
	MIN_IMAGE_DIMENSION: 1,
	MAX_IMAGE_DIMENSION: 4096,
	MAX_BATCH_ITEMS: 256,
	MAX_REQUEST_BYTES: 256 * 1024 * 1024,
	// A /batch manifest travels in a header; Node's 16 KiB default is too small
	// for a full chunk of long names.
	MAX_HEADER_BYTES: 512 * 1024,
	MAX_MANIFEST_HEADER_CHARS: 384 * 1024,
	MAX_NAME_CHARS: 200,
	ROBLOX_REQUEST_TIMEOUT_MS: 45000,
	// Most Image operations finish within a second, so poll early and back off
	// instead of paying a fixed 1.5s before every check. The last value repeats
	// until the overall deadline.
	POLL_SCHEDULE_MS: [250, 400, 600, 900, 1200, 1500],
	POLL_DEADLINE_MS: 60000,
	POLL_REQUEST_TIMEOUT_MS: 15000,
	// Simultaneous Open Cloud uploads across every route (Roblox rate-limits).
	UPLOAD_CONCURRENCY: 3,
	// Config keeps the pre-2.6 folder name so switching packages keeps keys.
	CONFIG_DIR: path.join(os.homedir(), ".pixelforge-uploader"),
	CONFIG_FILE: path.join(os.homedir(), ".pixelforge-uploader", "config.json"),
	DEFAULT_SAVE_DIR: path.join(os.homedir(), "Pictures", "PixelForge"),
	ASSETS_URL: "https://apis.roblox.com/assets/v1/assets",
	OPERATION_URL: "https://apis.roblox.com/assets/v1/operations/",
	CREDENTIALS_URL: "https://create.roblox.com/dashboard/credentials",
};
