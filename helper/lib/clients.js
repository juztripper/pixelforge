"use strict";
// How to connect each AI tool. One source for `setup`, `skill`, the
// dashboard's Agent tab and the docs, so the commands can never drift from
// the package name. The playbook agents follow ships in this package
// (skill/SKILL.md) because it must reach buyers without repository access.

const fs = require("fs");
const os = require("os");
const path = require("path");
const cp = require("child_process");
const C = require("./constants");

const [CMD, ...ARGS] = C.MCP_COMMAND;
const MCP_LINE = C.MCP_COMMAND.join(" ");
const SKILL_FILE = path.join(__dirname, "..", "skill", "SKILL.md");
const SKILL_NAME = "pixelforge-icons";
const CLAUDE_ADD = "claude mcp add --scope user pixelforge -- " + MCP_LINE;

const CLIENTS = [
	{
		id: "claude",
		name: "Claude Code",
		note: "One command adds the MCP server and the PixelForge icon skill:",
		lines: [C.RUN_COMMAND + " setup claude"],
		alt: "Or by hand:",
		altLines: [CLAUDE_ADD, C.RUN_COMMAND + " skill > ~/.claude/skills/" + SKILL_NAME + "/SKILL.md"],
	},
	{
		id: "cursor",
		name: "Cursor",
		note: "Add to ~/.cursor/mcp.json (or .cursor/mcp.json in a project):",
		lines: [
			"{",
			"  \"mcpServers\": {",
			"    \"pixelforge\": { \"command\": \"" + CMD + "\", \"args\": " + JSON.stringify(ARGS).replace(/,/g, ", ") + " }",
			"  }",
			"}",
		],
		alt: "Then add the playbook as a project rule:",
		altLines: [C.RUN_COMMAND + " skill --cursor > .cursor/rules/pixelforge.mdc"],
	},
	{
		id: "codex",
		name: "Codex",
		note: "Add to ~/.codex/config.toml:",
		lines: [
			"[mcp_servers.pixelforge]",
			"command = \"" + CMD + "\"",
			"args = [" + ARGS.map((a) => "\"" + a + "\"").join(", ") + "]",
			"tool_timeout_sec = 120",
		],
		alt: "Then add the playbook to your project's AGENTS.md:",
		altLines: [C.RUN_COMMAND + " skill >> AGENTS.md"],
	},
	{
		id: "other",
		name: "Any other MCP client",
		note: "Add a stdio server named \"pixelforge\" that runs:",
		lines: [MCP_LINE],
		alt: "Give the agent the playbook (" + C.RUN_COMMAND + " skill) as instructions.",
		altLines: [],
	},
];

function setupText(only) {
	const out = [];
	for (const c of CLIENTS) {
		if (only && c.id !== only) continue;
		out.push(c.name, "  " + c.note);
		for (const l of c.lines) out.push("    " + l);
		if (c.alt) {
			out.push("  " + c.alt);
			for (const l of c.altLines) out.push("    " + l);
		}
		out.push("");
	}
	out.push("Then, in Roblox Studio: PixelForge toolbar > Agent > turn on \"Let AI agents use PixelForge\".");
	return out.join("\n");
}

// The playbook: plain Markdown for AGENTS.md, or a Cursor rule (.mdc).
function skillText(format) {
	const raw = fs.readFileSync(SKILL_FILE, "utf8");
	const match = /^---\n([\s\S]*?)\n---\n+/.exec(raw);
	const body = match ? raw.slice(match[0].length) : raw;
	if (format === "skill") return raw;
	if (format === "cursor") {
		const description = match && /description: (.*)/.exec(match[1]);
		return "---\ndescription: " + (description ? description[1] : "PixelForge icons") + "\nalwaysApply: false\n---\n\n" + body;
	}
	return body;
}

// Claude Code: write the skill to ~/.claude/skills and register the MCP
// server with the `claude` CLI when it is installed. Never throws.
function installClaude() {
	const out = { skillPath: null, skillError: null, mcp: "manual", command: CLAUDE_ADD };
	try {
		const dir = path.join(os.homedir(), ".claude", "skills", SKILL_NAME);
		fs.mkdirSync(dir, { recursive: true });
		out.skillPath = path.join(dir, "SKILL.md");
		fs.writeFileSync(out.skillPath, skillText("skill"));
	} catch (err) {
		out.skillError = err && err.message ? err.message : String(err);
	}
	const res = cp.spawnSync("claude", ["mcp", "add", "--scope", "user", "pixelforge", "--", ...C.MCP_COMMAND], {
		encoding: "utf8",
		shell: process.platform === "win32", // claude is a .cmd shim there
		timeout: 30000,
	});
	if (!res.error) {
		const text = String(res.stdout || "") + String(res.stderr || "");
		if (res.status === 0) out.mcp = "added";
		else if (/already exists/i.test(text)) out.mcp = "already";
	}
	return out;
}

function describeInstall(r) {
	const lines = [];
	lines.push(r.skillPath && !r.skillError ? "✓ Skill installed: " + r.skillPath : "✗ Could not write the skill: " + r.skillError);
	if (r.mcp === "added") lines.push("✓ MCP server \"pixelforge\" added to Claude Code (all projects).");
	else if (r.mcp === "already") lines.push("✓ MCP server \"pixelforge\" was already set up in Claude Code.");
	else lines.push("! The claude command wasn't found. Run this once in a terminal:\n    " + r.command);
	lines.push("Restart Claude Code, then turn on agents in Studio: PixelForge toolbar > Agent.");
	return lines.join("\n");
}

module.exports = { CLIENTS, MCP_LINE, CLAUDE_ADD, setupText, skillText, installClaude, describeInstall };
