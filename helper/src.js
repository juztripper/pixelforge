// PixelForge Uploader - local helper.
//
// Why this exists: a Creator-Store plugin cannot upload an asset itself. It
// can't call CreateAssetAsync (blocked for store installs) and HttpService
// can't reach apis.roblox.com (blocked for all plugins). Routing uploads
// through a REMOTE proxy gets the plugin disabled for "Misusing Roblox
// Systems". But HttpService CAN talk to localhost (this is exactly how the
// Rojo plugin reaches `rojo serve`). So the plugin sends the finished PNG to
// this small local server, and THIS process does the Open Cloud upload from
// the user's own machine (residential IP, so no datacenter blocking either).
//
// Zero dependencies: plain Node `http`/`https`, hand-built multipart. Runs
// with `node src.js` or as a packaged single binary (see package.json).
//
// Transport from the plugin (kept deliberately simple so the plugin only ever
// talks to localhost):
//   POST http://127.0.0.1:<PORT>/upload
//     headers: x-pf-api-key, x-pf-creator-type ("user"|"group"),
//              x-pf-creator-id, x-pf-name, x-pf-description (the last two are
//              URL-encoded), Content-Type: image/png
//     body:    the raw PNG bytes
//   -> 200 { "imageId": "123" } on success, or { "error": "..." } otherwise.
//   GET /ping -> { "ok": true, "app": "PixelForge Uploader", "version": "1" }

const http = require("http");
const https = require("https");

const PORT = Number(process.env.PIXELFORGE_PORT || process.argv[2] || 34890);
const HOST = "127.0.0.1";

const ASSETS_URL = "https://apis.roblox.com/assets/v1/assets";
const OPERATION_URL = "https://apis.roblox.com/assets/v1/operations/";
const POLL_INTERVAL_MS = 1500;
const POLL_MAX_ATTEMPTS = 30; // ~45s

function jsonResponse(res, status, obj) {
	const body = JSON.stringify(obj);
	res.writeHead(status, {
		"Content-Type": "application/json",
		"Content-Length": Buffer.byteLength(body),
		"Access-Control-Allow-Origin": "*",
	});
	res.end(body);
}

// POST/GET an apis.roblox.com URL and resolve { status, json, raw }.
function robloxRequest(method, url, headers, bodyBuffer) {
	return new Promise((resolve, reject) => {
		const u = new URL(url);
		const req = https.request(
			{ method, hostname: u.hostname, path: u.pathname + u.search, headers },
			(resp) => {
				const chunks = [];
				resp.on("data", (c) => chunks.push(c));
				resp.on("end", () => {
					const raw = Buffer.concat(chunks).toString("utf8");
					let json = null;
					try { json = JSON.parse(raw); } catch (_) {}
					resolve({ status: resp.statusCode, json, raw });
				});
			}
		);
		req.on("error", reject);
		if (bodyBuffer) req.write(bodyBuffer);
		req.end();
	});
}

function buildMultipart(metaJson, pngBuffer) {
	const boundary = "----PixelForgeUploader" + Date.now().toString(16) + Math.floor(Math.random() * 0xffffffff).toString(16);
	const CRLF = "\r\n";
	const pre = Buffer.from(
		`--${boundary}${CRLF}` +
		`Content-Disposition: form-data; name="request"${CRLF}` +
		`Content-Type: application/json${CRLF}${CRLF}` +
		`${metaJson}${CRLF}` +
		`--${boundary}${CRLF}` +
		`Content-Disposition: form-data; name="fileContent"; filename="icon.png"${CRLF}` +
		`Content-Type: image/png${CRLF}${CRLF}`,
		"utf8"
	);
	const post = Buffer.from(`${CRLF}--${boundary}--${CRLF}`, "utf8");
	return { body: Buffer.concat([pre, pngBuffer, post]), boundary };
}

function operationId(op) {
	if (!op || typeof op.path !== "string") return null;
	const m = op.path.match(/operations\/(.+)$/);
	return m ? m[1] : null;
}

function assetIdFromOperation(op) {
	if (!op || op.done !== true) return { pending: true };
	if (op.error && typeof op.error.message === "string") return { error: op.error.message };
	if (op.response && op.response.assetId != null) return { assetId: String(op.response.assetId) };
	return { pending: true };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Uploads the PNG as an Image asset and returns the Image id. We use
// assetType "Image" (not "Decal") so the id Open Cloud returns is the one the
// user pastes straight into ImageLabel.Image - no Decal wrapper to resolve.
async function uploadImage({ apiKey, creatorType, creatorId, name, description, png }) {
	const creator = creatorType === "group" ? { groupId: Number(creatorId) } : { userId: Number(creatorId) };
	const meta = JSON.stringify({
		assetType: "Image",
		displayName: name || "Icon",
		description: description || "",
		creationContext: { creator },
	});
	const { body, boundary } = buildMultipart(meta, png);

	const post = await robloxRequest("POST", ASSETS_URL, {
		"x-api-key": apiKey,
		"Content-Type": "multipart/form-data; boundary=" + boundary,
		"Content-Length": body.length,
	}, body);

	if (post.status === 401 || post.status === 403) {
		throw new Error("API key rejected (HTTP " + post.status + "). Check it has asset:write permission and matches the creator.");
	}
	if (post.status !== 200 || !post.json) {
		const detail = (post.json && (post.json.message || (post.json.error && post.json.error.message))) || post.raw.slice(0, 200);
		throw new Error("Upload failed (HTTP " + post.status + "): " + detail);
	}

	// Initial response may already be done; otherwise poll the operation.
	let result = assetIdFromOperation(post.json);
	if (result.assetId) return result.assetId;
	if (result.error) throw new Error("Asset rejected: " + result.error);

	const opId = operationId(post.json);
	if (!opId) throw new Error("Upload accepted but no operation id was returned.");

	for (let i = 0; i < POLL_MAX_ATTEMPTS; i++) {
		await sleep(POLL_INTERVAL_MS);
		const poll = await robloxRequest("GET", OPERATION_URL + opId, { "x-api-key": apiKey });
		if (poll.status !== 200 || !poll.json) continue;
		result = assetIdFromOperation(poll.json);
		if (result.assetId) return result.assetId;
		if (result.error) throw new Error("Asset rejected: " + result.error);
	}
	throw new Error("Timed out waiting for Roblox to finish processing the asset.");
}

function readBody(req) {
	return new Promise((resolve, reject) => {
		const chunks = [];
		req.on("data", (c) => chunks.push(c));
		req.on("end", () => resolve(Buffer.concat(chunks)));
		req.on("error", reject);
	});
}

function decodeHeader(v) {
	if (!v) return "";
	try { return decodeURIComponent(v); } catch (_) { return String(v); }
}

const server = http.createServer(async (req, res) => {
	if (req.method === "OPTIONS") {
		res.writeHead(204, {
			"Access-Control-Allow-Origin": "*",
			"Access-Control-Allow-Methods": "GET, POST, OPTIONS",
			"Access-Control-Allow-Headers": "*",
		});
		res.end();
		return;
	}

	if (req.method === "GET" && req.url === "/ping") {
		jsonResponse(res, 200, { ok: true, app: "PixelForge Uploader", version: "1" });
		return;
	}

	if (req.method === "POST" && req.url.startsWith("/upload")) {
		try {
			const apiKey = req.headers["x-pf-api-key"];
			const creatorType = req.headers["x-pf-creator-type"] === "group" ? "group" : "user";
			const creatorId = req.headers["x-pf-creator-id"];
			const name = decodeHeader(req.headers["x-pf-name"]);
			const description = decodeHeader(req.headers["x-pf-description"]);
			const png = await readBody(req);

			if (!apiKey) return jsonResponse(res, 400, { error: "Missing API key." });
			if (!creatorId || !/^\d+$/.test(String(creatorId))) return jsonResponse(res, 400, { error: "Missing or non-numeric creator id." });
			if (!png || png.length === 0) return jsonResponse(res, 400, { error: "No image data received." });

			console.log(`[upload] ${name || "Icon"} (${png.length} bytes) -> ${creatorType} ${creatorId}`);
			const imageId = await uploadImage({ apiKey, creatorType, creatorId, name, description, png });
			console.log(`[upload] done -> Image id ${imageId}`);
			jsonResponse(res, 200, { imageId });
		} catch (err) {
			console.error("[upload] " + (err && err.message ? err.message : err));
			jsonResponse(res, 502, { error: err && err.message ? err.message : String(err) });
		}
		return;
	}

	jsonResponse(res, 404, { error: "Not found" });
});

server.listen(PORT, HOST, () => {
	console.log("=================================================");
	console.log("  PixelForge Uploader is running.");
	console.log("  Listening on http://localhost:" + PORT);
	console.log("  Leave this window open while you upload icons.");
	console.log("=================================================");
});

server.on("error", (err) => {
	if (err && err.code === "EADDRINUSE") {
		console.error("Port " + PORT + " is already in use. Another copy may be running, " +
			"or set a different port with PIXELFORGE_PORT and update it in the plugin.");
	} else {
		console.error("Server error:", err);
	}
	process.exit(1);
});
