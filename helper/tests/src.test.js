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
	assert.equal(uploader.PACKAGE_VERSION, "2.6.0");
	assert.equal(uploader.PROTOCOL_VERSION, "7");
});
