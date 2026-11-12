#!/usr/bin/env node
// Publish PixelForge.rbxmx as a new version of the Creator Store plugin,
// without Studio. Repo-only tool: never ship it in helper/ (the npm package).
//
// Open Cloud API keys cannot upload plugins (Roblox staff, 2025-10: "use the
// Assets API with user cookie authentication"), so this signs in with the
// account's .ROBLOSECURITY cookie against apis.roblox.com/assets/user-auth/v1.
// That cookie is full account access: it is read from the macOS Keychain (or
// an env var), sent only to apis.roblox.com, and never printed or written.
//
//   node tools/publish-store.mjs check            read-only: cookie works, asset is ours
//   node tools/publish-store.mjs publish [file]   upload a new version (asks first)
//
// One-time setup (macOS): copy the cookie value, then run the line below. It
// reads the clipboard, so the cookie never hits the screen or shell history
// (the interactive -w prompt silently rejects values this long). Then clear
// the clipboard with: pbcopy </dev/null
//   security add-generic-password -U -a "$USER" -s pixelforge-store-cookie -w "$(pbpaste)"

import { execFileSync } from "node:child_process";
import { readFileSync, existsSync } from "node:fs";
import { createInterface } from "node:readline/promises";
import { randomBytes } from "node:crypto";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const ASSET_ID = process.env.PIXELFORGE_STORE_ASSET_ID || "103129928198990";
const BASE = "https://apis.roblox.com/assets/user-auth/v1";
const KEYCHAIN_SERVICE = "pixelforge-store-cookie";

// Same gate as build.sh: these are what got past versions disabled.
const FORBIDDEN = /loadstring|InsertService|LoadAsset|CreateEditableMesh|CreateMeshPart|getfenv|setfenv|LinkedSource|CreateAssetAsync|PromptCreateAsset/;

function fail(msg) {
	console.error("✗ " + msg);
	process.exit(1);
}

function readCookie() {
	let raw = process.env.PIXELFORGE_ROBLOSECURITY || "";
	if (!raw && process.platform === "darwin") {
		try {
			raw = execFileSync("security", ["find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"], {
				encoding: "utf8",
				stdio: ["ignore", "pipe", "ignore"],
			});
		} catch {
			raw = "";
		}
	}
	raw = raw.trim();
	if (!raw) {
		fail(
			`No cookie found. Copy your .ROBLOSECURITY value, then store it once in the Keychain:\n  security add-generic-password -U -a "$USER" -s ${KEYCHAIN_SERVICE} -w "$(pbpaste)"\n  pbcopy </dev/null\n` +
				"(or set PIXELFORGE_ROBLOSECURITY in this shell only)."
		);
	}
	return raw.startsWith(".ROBLOSECURITY=") ? raw : ".ROBLOSECURITY=" + raw;
}

class ApiError extends Error {
	constructor(status, csrf, detail) {
		super(`Roblox returned HTTP ${status}${detail ? ": " + detail : ""}`);
		this.status = status;
		this.csrf = csrf;
	}
}

// Error bodies can echo account data; keep only Roblox's short message fields.
function safeDetail(text) {
	try {
		const j = JSON.parse(text);
		const m = j.message || j.errors?.[0]?.message || j.error?.message;
		return typeof m === "string" ? m.slice(0, 200) : "";
	} catch {
		return "";
	}
}

async function api(url, cookie, { method = "GET", body, contentType, csrf } = {}) {
	if (!url.startsWith("https://apis.roblox.com/")) throw new Error("refusing to send the cookie off apis.roblox.com");
	const headers = { Cookie: cookie, Accept: "application/json" };
	if (contentType) headers["Content-Type"] = contentType;
	if (csrf) headers["x-csrf-token"] = csrf;
	const res = await fetch(url, { method, headers, body, redirect: "manual" });
	const text = await res.text();
	if (!res.ok) throw new ApiError(res.status, res.headers.get("x-csrf-token"), safeDetail(text));
	return text ? JSON.parse(text) : {};
}

// The first write answers 403 + a CSRF token without doing anything; retry once with it.
async function write(url, cookie, opts) {
	try {
		return await api(url, cookie, opts);
	} catch (e) {
		if (e instanceof ApiError && e.status === 403 && e.csrf) return api(url, cookie, { ...opts, csrf: e.csrf });
		throw e;
	}
}

function latestVersion(versions) {
	const list = versions.assetVersions || versions.data || [];
	let best = null;
	for (const v of list) {
		const n = Number(v.versionNumber ?? String(v.path || "").split("/").pop());
		if (Number.isFinite(n) && (best === null || n > best)) best = n;
	}
	return best;
}

async function inspect(cookie) {
	const meta = await api(`${BASE}/assets/${ASSET_ID}`, cookie);
	if (String(meta.assetId) !== ASSET_ID) fail("Roblox answered for a different asset id.");
	if (meta.assetType !== "Plugin" && meta.assetType !== "ASSET_TYPE_PLUGIN") {
		fail(`Asset ${ASSET_ID} is a ${meta.assetType}, not a Plugin. Wrong id?`);
	}
	let version = null;
	try {
		version = latestVersion(await api(`${BASE}/assets/${ASSET_ID}/versions`, cookie));
	} catch {
		// Version listing is a nice-to-have; publishing re-checks after the upload.
	}
	return { meta, version };
}

function creatorOf(meta) {
	const c = meta.creationContext?.creator || {};
	if (c.groupId) return { groupId: String(c.groupId) };
	if (c.userId) return { userId: String(c.userId) };
	fail("Could not read the asset's owner from Roblox.");
}

function loadBuild(file) {
	if (!existsSync(file)) fail(`${path.relative(ROOT, file)} not found. Run ./build.sh first (the store build, not itch).`);
	const data = readFileSync(file);
	const text = data.toString("utf8");
	const bad = text.match(FORBIDDEN);
	if (bad) fail(`Store safety: "${bad[0]}" is in this file. That's the itch edition or a forbidden API; rebuild with ./build.sh.`);
	const urls = (text.match(/https?:\/\/[^"< ]+/g) || []).filter(
		(u) => !u.startsWith("http://localhost") && !u.startsWith("https://www.flaticon.com")
	);
	if (urls.length) fail(`Store safety: non-localhost URL in the build (${urls[0]}).`);
	const changelog = readFileSync(path.join(ROOT, "src/Changelog.luau"), "utf8");
	const version = changelog.match(/Changelog\.VERSION\s*=\s*"([^"]+)"/)?.[1];
	if (!version || !text.includes(`Changelog.VERSION = "${version}"`)) {
		fail(`The build doesn't carry Changelog.VERSION ${version}. Rebuild with ./build.sh.`);
	}
	return { data, version };
}

function multipart(request, filename, data) {
	const boundary = "----PixelForgeStore" + randomBytes(12).toString("hex");
	const head =
		`--${boundary}\r\nContent-Disposition: form-data; name="request"\r\nContent-Type: application/json\r\n\r\n` +
		`${JSON.stringify(request)}\r\n` +
		`--${boundary}\r\nContent-Disposition: form-data; name="fileContent"; filename="${filename}"\r\nContent-Type: model/x-rbxm\r\n\r\n`;
	return {
		contentType: "multipart/form-data; boundary=" + boundary,
		body: Buffer.concat([Buffer.from(head), data, Buffer.from(`\r\n--${boundary}--\r\n`)]),
	};
}

async function confirm(question) {
	if (process.argv.includes("--yes")) return true;
	if (!process.stdin.isTTY) fail("Not a terminal: pass --yes to publish without the prompt.");
	const rl = createInterface({ input: process.stdin, output: process.stdout });
	const answer = (await rl.question(question)).trim().toLowerCase();
	rl.close();
	return answer === "y" || answer === "yes";
}

async function publish(cookie, file) {
	const { data, version } = loadBuild(file);
	const { meta, version: before } = await inspect(cookie);
	const name = meta.displayName || meta.name || "(no name)";
	console.log(`Asset:   ${ASSET_ID}  "${name}"  (current version ${before ?? "?"})`);
	console.log(`Upload:  ${path.relative(ROOT, file)}  PixelForge ${version}  ${(data.length / 1024).toFixed(0)} KiB`);
	if (!(await confirm("Publish this as a new store version? [y/N] "))) return console.log("Cancelled.");

	const request = { assetType: meta.assetType, assetId: ASSET_ID, creationContext: { creator: creatorOf(meta) } };
	const { contentType, body } = multipart(request, path.basename(file), data);
	// Never auto-retry past this point: a lost response may still have created a version.
	const result = await write(`${BASE}/assets/${ASSET_ID}`, cookie, { method: "PATCH", body, contentType });
	const opId = String(result.operationId || result.path || "").split("/").pop();
	if (!opId) fail("Roblox accepted the upload but returned no operation. Check the asset's versions before retrying.");
	console.log(`Accepted (operation ${opId}). Waiting for Roblox to process it...`);

	const deadline = Date.now() + 180_000;
	while (Date.now() < deadline) {
		const op = await api(`${BASE}/operations/${opId}`, cookie);
		if (op.error) fail(`Roblox rejected the version: ${safeDetail(JSON.stringify(op.error)) || "see Creator Hub"}`);
		if (op.done || op.response) {
			const after = (await inspect(cookie)).version;
			if (before !== null && after !== null && after > before) {
				console.log(`✓ Published PixelForge ${version}: store version ${before} → ${after}.`);
			} else {
				console.log(`✓ Operation finished. Couldn't confirm the version number (${before ?? "?"} → ${after ?? "?"}); check Creator Hub, don't resubmit.`);
			}
			return;
		}
		await new Promise((r) => setTimeout(r, 2000));
	}
	fail(`Still processing after 3 minutes (operation ${opId}). Check Creator Hub before retrying.`);
}

const [cmd, fileArg] = process.argv.slice(2).filter((a) => a !== "--yes");
try {
	if (cmd === "check") {
		const { meta, version } = await inspect(readCookie());
		console.log(`✓ Cookie works. ${ASSET_ID} is the plugin "${meta.displayName || meta.name}", version ${version ?? "?"}.`);
	} else if (cmd === "publish") {
		await publish(readCookie(), path.resolve(ROOT, fileArg || "PixelForge.rbxmx"));
	} else {
		console.log("Usage: node tools/publish-store.mjs check | publish [file] [--yes]");
		process.exit(cmd ? 1 : 0);
	}
} catch (e) {
	if (e instanceof ApiError && (e.status === 401 || e.status === 403)) {
		fail(`${e.message}. The cookie is expired or lacks access: grab a fresh one and update the Keychain item.`);
	}
	fail(e.message);
}
