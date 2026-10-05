"use strict";
// `setup`: detection, skill installs, and config edits that never break or
// drop the user's existing settings. Uses a temp home and a fake CLI runner,
// so no real tool config is touched.

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const clients = require("../lib/clients");

function tempHome() {
	return fs.mkdtempSync(path.join(os.tmpdir(), "pf-setup-"));
}

// Fake spawnSync: `installed` names the CLIs that exist; `reply` shapes them.
function fakeRun(installed, reply) {
	const calls = [];
	const run = (cmd, args) => {
		calls.push([cmd, ...args].join(" "));
		if (!installed.includes(cmd)) return { error: Object.assign(new Error("ENOENT"), { code: "ENOENT" }), status: null };
		return Object.assign({ status: 0, stdout: "", stderr: "" }, reply ? reply(cmd, args) : {});
	};
	run.calls = calls;
	return run;
}

test("setup finds nothing on a clean machine and explains the manual route", () => {
	const home = tempHome();
	try {
		const results = clients.install(null, { home, run: fakeRun([]) });
		assert.deepEqual(results, []);
		assert.match(clients.describe(results), /No Claude Code, Cursor or Codex/);
	} finally {
		fs.rmSync(home, { recursive: true, force: true });
	}
});

test("Claude Code: skill + `claude mcp add`; an existing server counts as done", () => {
	const home = tempHome();
	try {
		const run = fakeRun(["claude"]);
		const [r] = clients.install(null, { home, run });
		assert.equal(r.tool, "Claude Code");
		assert.equal(r.mcp, "added");
		assert.ok(fs.readFileSync(path.join(home, ".claude", "skills", "pixelforge-icons", "SKILL.md"), "utf8").startsWith("---\nname: pixelforge-icons"));
		assert.ok(run.calls.some((c) => c === "claude mcp add --scope user pixelforge -- npx -y @rippersgames/pixelforge-uploader mcp"));
		const again = clients.install("claude", { home, run: fakeRun(["claude"], () => ({ status: 1, stderr: "MCP server pixelforge already exists" })) });
		assert.equal(again[0].mcp, "already");
	} finally {
		fs.rmSync(home, { recursive: true, force: true });
	}
});

test("Cursor: merges into mcp.json, keeps other servers, never overwrites broken JSON", () => {
	const home = tempHome();
	try {
		const file = path.join(home, ".cursor", "mcp.json");
		fs.mkdirSync(path.dirname(file), { recursive: true });
		fs.writeFileSync(file, JSON.stringify({ mcpServers: { other: { command: "x" } }, extra: 1 }));
		const [r] = clients.install(null, { home, run: fakeRun([]) });
		assert.equal(r.tool, "Cursor");
		assert.equal(r.mcp, "added");
		const config = JSON.parse(fs.readFileSync(file, "utf8"));
		assert.deepEqual(config.mcpServers.other, { command: "x" });
		assert.equal(config.extra, 1);
		assert.deepEqual(config.mcpServers.pixelforge.args, ["-y", "@rippersgames/pixelforge-uploader", "mcp"]);
		assert.ok(fs.existsSync(path.join(home, ".cursor", "skills", "pixelforge-icons", "SKILL.md")));
		assert.equal(clients.install("cursor", { home })[0].mcp, "already");

		fs.writeFileSync(file, "{ not json");
		const [broken] = clients.install("cursor", { home });
		assert.match(broken.error, /isn't valid JSON/);
		assert.equal(fs.readFileSync(file, "utf8"), "{ not json");
	} finally {
		fs.rmSync(home, { recursive: true, force: true });
	}
});

test("Codex without its CLI: appends the server table and the skills flag safely", () => {
	const home = tempHome();
	try {
		const file = path.join(home, ".codex", "config.toml");
		fs.mkdirSync(path.dirname(file), { recursive: true });
		fs.writeFileSync(file, 'model = "gpt-5"\n\n[features]\nweb_search = true\n\n[mcp_servers.other]\ncommand = "x"\n');
		const [r] = clients.install(null, { home, run: fakeRun([]) });
		assert.equal(r.tool, "Codex");
		assert.equal(r.mcp, "added");
		const text = fs.readFileSync(file, "utf8");
		assert.match(text, /\[features\]\nskills = true\nweb_search = true/);
		assert.equal(text.match(/\[features\]/g).length, 1, "never a duplicate table");
		assert.match(text, /\[mcp_servers\.other\]\ncommand = "x"/);
		assert.match(text, /\[mcp_servers\.pixelforge\]\ncommand = "npx"\nargs = \["-y", "@rippersgames\/pixelforge-uploader", "mcp"\]/);
		assert.ok(fs.existsSync(path.join(home, ".codex", "skills", "pixelforge-icons", "SKILL.md")));
		// Running again changes nothing.
		assert.equal(clients.install("codex", { home, run: fakeRun([]) })[0].mcp, "already");
		assert.equal(fs.readFileSync(file, "utf8"), text);
	} finally {
		fs.rmSync(home, { recursive: true, force: true });
	}
});

test("Codex with its CLI: registers through `codex mcp add`", () => {
	const home = tempHome();
	try {
		const run = fakeRun(["codex"]);
		const [r] = clients.install("codex", { home, run });
		assert.equal(r.mcp, "added");
		assert.ok(run.calls.includes("codex mcp add pixelforge -- npx -y @rippersgames/pixelforge-uploader mcp"));
		const text = fs.readFileSync(path.join(home, ".codex", "config.toml"), "utf8");
		assert.equal(text, "[features]\nskills = true\n", "only the skills flag is written by hand");
	} finally {
		fs.rmSync(home, { recursive: true, force: true });
	}
});

test("skill text: SKILL.md, plain body, and a Cursor rule", () => {
	assert.match(clients.skillText("skill"), /^---\nname: pixelforge-icons/);
	assert.match(clients.skillText("plain"), /^# Making icons with PixelForge/);
	assert.match(clients.skillText("cursor"), /^---\ndescription: .+\nalwaysApply: false\n---/);
});
