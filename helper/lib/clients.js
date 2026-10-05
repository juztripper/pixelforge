"use strict";
// Connecting AI tools. One source for `setup`, `skill`, the dashboard's Agent
// tab and the docs, so the commands can never drift from the package name.
// The playbook agents follow ships in this package (skill/SKILL.md) because
// it must reach buyers without repository access.
//
// `setup` installs for every tool it detects (Claude Code, Cursor, Codex):
// the skill goes to the tool's personal skills folder and the MCP server is
// registered through the tool's own CLI when it has one, else by a careful
// edit of its config file (existing entries and other servers are kept).

const fs = require("fs");
const os = require("os");
const path = require("path");
const cp = require("child_process");
const C = require("./constants");

const [CMD, ...ARGS] = C.MCP_COMMAND;
const MCP_LINE = C.MCP_COMMAND.join(" ");
const SKILL_FILE = path.join(__dirname, "..", "skill", "SKILL.md");
const SKILL_NAME = "pixelforge-icons";
const SERVER = "pixelforge";

const CODEX_TOML = [
	"[mcp_servers." + SERVER + "]",
	"command = \"" + CMD + "\"",
	"args = [" + ARGS.map((a) => "\"" + a + "\"").join(", ") + "]",
	"tool_timeout_sec = 120",
];

// Manual instructions, for tools we can't detect and for `setup --print`.
const MANUAL = [
	{ name: "Claude Code", lines: ["claude mcp add --scope user " + SERVER + " -- " + MCP_LINE] },
	{
		name: "Cursor (~/.cursor/mcp.json)",
		lines: ["{ \"mcpServers\": { \"" + SERVER + "\": { \"command\": \"" + CMD + "\", \"args\": " + JSON.stringify(ARGS).replace(/,/g, ", ") + " } } }"],
	},
	{ name: "Codex (~/.codex/config.toml)", lines: CODEX_TOML },
	{ name: "Any other MCP client", lines: ["a stdio server named \"" + SERVER + "\" running: " + MCP_LINE] },
];

function setupText() {
	const out = [];
	for (const m of MANUAL) {
		out.push(m.name);
		for (const l of m.lines) out.push("    " + l);
		out.push("");
	}
	out.push("The icon-making playbook: " + C.RUN_COMMAND + " skill (save it as <tool>/skills/" + SKILL_NAME + "/SKILL.md,");
	out.push("or append it to AGENTS.md). Then in Roblox Studio: PixelForge toolbar > Agent > turn it on.");
	return out.join("\n");
}

// The playbook: the SKILL.md file, plain Markdown for AGENTS.md, or a Cursor rule.
function skillText(format) {
	const raw = fs.readFileSync(SKILL_FILE, "utf8");
	if (format === "skill") return raw;
	const match = /^---\n([\s\S]*?)\n---\n+/.exec(raw);
	const body = match ? raw.slice(match[0].length) : raw;
	if (format === "cursor") {
		const description = match && /description: (.*)/.exec(match[1]);
		return "---\ndescription: " + (description ? description[1] : "PixelForge icons") + "\nalwaysApply: false\n---\n\n" + body;
	}
	return body;
}

// ---------- helpers ----------

const errText = (err) => (err && err.message ? err.message : String(err));

// Run a tool's CLI. Returns null when it isn't installed.
function runCli(cmd, args, run) {
	const res = (run || cp.spawnSync)(cmd, args, {
		encoding: "utf8",
		shell: process.platform === "win32", // npm-installed CLIs are .cmd shims there
		timeout: 30000,
	});
	if (res.error || res.status === null) return null;
	// cmd.exe reports a missing command as exit 1 + "is not recognized".
	if (process.platform === "win32" && /is not recognized/i.test(String(res.stderr))) return null;
	return { status: res.status, text: String(res.stdout || "") + String(res.stderr || "") };
}

function writeSkill(skillsDir) {
	const dir = path.join(skillsDir, SKILL_NAME);
	fs.mkdirSync(dir, { recursive: true });
	const file = path.join(dir, "SKILL.md");
	fs.writeFileSync(file, skillText("skill"));
	return file;
}

// Register through the tool's CLI; "already" when it says the name exists.
function cliAdd(cmd, args, run) {
	const res = runCli(cmd, args, run);
	if (!res) return null;
	if (res.status === 0) return "added";
	if (/already exists/i.test(res.text)) return "already";
	throw new Error(cmd + " mcp add failed: " + res.text.trim().split("\n").pop());
}

// ~/.cursor/mcp.json: add our server, keep everything else. A file we can't
// parse is never overwritten.
function addToCursorConfig(file) {
	let config = {};
	if (fs.existsSync(file)) {
		const text = fs.readFileSync(file, "utf8");
		if (text.trim()) {
			try {
				config = JSON.parse(text);
			} catch (_) {
				throw new Error(file + " isn't valid JSON, so it was left alone");
			}
		}
	}
	if (!config || typeof config !== "object" || Array.isArray(config)) throw new Error(file + " has an unexpected shape, so it was left alone");
	const servers = config.mcpServers && typeof config.mcpServers === "object" ? config.mcpServers : {};
	const wanted = { command: CMD, args: ARGS };
	if (JSON.stringify(servers[SERVER]) === JSON.stringify(wanted)) return "already";
	config.mcpServers = Object.assign({}, servers, { [SERVER]: wanted });
	fs.mkdirSync(path.dirname(file), { recursive: true });
	fs.writeFileSync(file, JSON.stringify(config, null, 2) + "\n");
	return "added";
}

// ~/.codex/config.toml without a TOML parser: only ever APPEND a whole table
// we know is absent, or insert one key right under an existing [features]
// header, so a hand-written config can never be broken.
function editCodexConfig(file, { server, skillsFlag }) {
	let text = fs.existsSync(file) ? fs.readFileSync(file, "utf8") : "";
	let changed = false;
	const hasTable = (name) => new RegExp("^\\s*\\[" + name.replace(/\./g, "\\.") + "\\]\\s*$", "m").test(text);
	const append = (lines) => {
		text = text.replace(/\s*$/, "") + (text.trim() ? "\n\n" : "") + lines.join("\n") + "\n";
		changed = true;
	};
	let mcp = "already";
	if (server && !hasTable("mcp_servers." + SERVER)) {
		append(CODEX_TOML);
		mcp = "added";
	}
	if (skillsFlag) {
		if (!hasTable("features")) {
			append(["[features]", "skills = true"]);
		} else {
			const lines = text.split("\n");
			const start = lines.findIndex((l) => /^\s*\[features\]\s*$/.test(l));
			let end = lines.findIndex((l, i) => i > start && /^\s*\[/.test(l));
			if (end < 0) end = lines.length;
			if (!lines.slice(start + 1, end).some((l) => /^\s*skills\s*=/.test(l))) {
				lines.splice(start + 1, 0, "skills = true");
				text = lines.join("\n");
				changed = true;
			}
		}
	}
	if (changed) {
		fs.mkdirSync(path.dirname(file), { recursive: true });
		fs.writeFileSync(file, text);
	}
	return mcp;
}

// ---------- per-tool installers ----------
// Each returns { tool, skill?, mcp: "added" | "already" | "manual", error?, manual? }.

const TOOLS = [
	{
		id: "claude",
		name: "Claude Code",
		detect: (home, run) => fs.existsSync(path.join(home, ".claude")) || !!runCli("claude", ["--version"], run),
		install(home, run) {
			const out = { tool: this.name, skill: writeSkill(path.join(home, ".claude", "skills")) };
			out.mcp = cliAdd("claude", ["mcp", "add", "--scope", "user", SERVER, "--", ...C.MCP_COMMAND], run) || "manual";
			if (out.mcp === "manual") out.manual = MANUAL[0].lines[0];
			return out;
		},
	},
	{
		id: "cursor",
		name: "Cursor",
		detect: (home) => fs.existsSync(path.join(home, ".cursor")),
		install(home) {
			return {
				tool: this.name,
				skill: writeSkill(path.join(home, ".cursor", "skills")),
				mcp: addToCursorConfig(path.join(home, ".cursor", "mcp.json")),
			};
		},
	},
	{
		id: "codex",
		name: "Codex",
		detect: (home, run) => fs.existsSync(path.join(home, ".codex")) || !!runCli("codex", ["--version"], run),
		install(home, run) {
			const file = path.join(home, ".codex", "config.toml");
			const out = { tool: this.name, skill: writeSkill(path.join(home, ".codex", "skills")) };
			const configured = fs.existsSync(file) && /^\s*\[mcp_servers\.pixelforge\]\s*$/m.test(fs.readFileSync(file, "utf8"));
			out.mcp = configured ? "already" : cliAdd("codex", ["mcp", "add", SERVER, "--", ...C.MCP_COMMAND], run);
			// No CLI: write the table ourselves (with the longer tool timeout).
			const fallback = editCodexConfig(file, { server: !out.mcp, skillsFlag: true });
			if (!out.mcp) out.mcp = fallback;
			return out;
		},
	},
];

// Install for one tool (by id) or for every tool found on this machine.
// opts: { home, run } are test seams. Never throws.
function install(only, opts) {
	opts = opts || {};
	const home = opts.home || os.homedir();
	const picked = TOOLS.filter((t) => (only ? t.id === only : t.detect(home, opts.run)));
	return picked.map((t) => {
		try {
			return t.install(home, opts.run);
		} catch (err) {
			return { tool: t.name, mcp: "manual", error: errText(err) };
		}
	});
}

function describe(results) {
	if (!results.length) {
		return "No Claude Code, Cursor or Codex install was found on this computer. Set your tool up by hand:\n\n" + setupText();
	}
	const lines = [];
	for (const r of results) {
		if (r.error) {
			lines.push("✗ " + r.tool + ": " + r.error);
			continue;
		}
		const mcp = r.mcp === "added" ? "PixelForge tools added" : r.mcp === "already" ? "PixelForge tools were already set up" : "add the tools by hand: " + r.manual;
		lines.push("✓ " + r.tool + ": " + mcp + "; icon skill in " + r.skill);
	}
	lines.push("Restart those tools, then in Roblox Studio: PixelForge toolbar > Agent > turn it on.");
	return lines.join("\n");
}

module.exports = { TOOLS, MCP_LINE, setupText, skillText, install, describe, addToCursorConfig, editCodexConfig };
