"use strict";
// Connecting AI tools. One source for `setup`, `skill`, the dashboard's Agent
// tab and the docs, so the commands can never drift from the package name.
// The playbook agents follow ships in this package (skill/SKILL.md) because
// it must reach buyers without repository access.
//
// The user always picks which tools to connect (`setup` asks; `setup <tool>`
// and the dashboard's per-tool buttons are explicit). For each tool the skill
// goes to its personal skills folder and the MCP server is registered through
// the tool's own CLI when it has one, else by a careful edit of its config
// file (existing entries and other servers are kept). Every tool also carries
// plain next steps and by-hand steps, printed after setup and by `--print`.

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

// ---------- the tools ----------
// status(home, run) -> { found, configured }; install(home, run) ->
// { tool, skill, mcp: "added" | "already" | "manual", manual? }.

const readJson = (file) => {
	try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch (_) { return null; }
};
const hasSkill = (dir) => fs.existsSync(path.join(dir, "skills", SKILL_NAME, "SKILL.md"));
const STUDIO_STEP = "In Roblox Studio: PixelForge toolbar > Agent > turn on \"Let AI agents use PixelForge\".";
const ASK_STEP = "Ask, for example: \"Use PixelForge to make shop icons for every pet in ReplicatedStorage/Pets.\"";

const TOOLS = [
	{
		id: "claude",
		name: "Claude Code",
		changes: [
			"Adds the pixelforge MCP server for all your projects (claude mcp add --scope user).",
			"Adds the icon skill to ~/.claude/skills/" + SKILL_NAME + ".",
		],
		status(home, run) {
			const dir = path.join(home, ".claude");
			const config = readJson(path.join(home, ".claude.json"));
			return {
				found: fs.existsSync(dir) || !!runCli("claude", ["--version"], run),
				configured: !!(config && config.mcpServers && config.mcpServers[SERVER]) && hasSkill(dir),
			};
		},
		install(home, run) {
			const out = { tool: this.name, skill: writeSkill(path.join(home, ".claude", "skills")) };
			out.mcp = cliAdd("claude", ["mcp", "add", "--scope", "user", SERVER, "--", ...C.MCP_COMMAND], run) || "manual";
			if (out.mcp === "manual") out.manual = this.manual[1];
			return out;
		},
		next: [
			"Restart Claude Code (quit and run `claude` again).",
			"Type /mcp: \"pixelforge\" should say connected. Claude uses the pixelforge-icons skill when you ask for icons.",
		],
		manual: [
			"In a terminal, add the MCP server for all your projects:",
			"claude mcp add --scope user " + SERVER + " -- " + MCP_LINE,
			"Add the skill: save the output of `" + C.RUN_COMMAND + " skill --file` as ~/.claude/skills/" + SKILL_NAME + "/SKILL.md",
		],
	},
	{
		id: "cursor",
		name: "Cursor",
		changes: [
			"Adds a pixelforge entry to ~/.cursor/mcp.json (your other servers stay).",
			"Adds the icon skill to ~/.cursor/skills/" + SKILL_NAME + ".",
		],
		status(home) {
			const dir = path.join(home, ".cursor");
			const config = readJson(path.join(dir, "mcp.json"));
			return {
				found: fs.existsSync(dir),
				configured: !!(config && config.mcpServers && config.mcpServers[SERVER]) && hasSkill(dir),
			};
		},
		install(home) {
			return {
				tool: this.name,
				skill: writeSkill(path.join(home, ".cursor", "skills")),
				mcp: addToCursorConfig(path.join(home, ".cursor", "mcp.json")),
			};
		},
		next: [
			"Restart Cursor.",
			"Open Cursor Settings > Tools & MCP (just MCP in older versions): \"pixelforge\" should be listed with a green dot; switch it on if it is off.",
			"Use the Agent chat (not Ask): the pixelforge-icons skill loads when you ask for icons.",
		],
		manual: [
			"Open ~/.cursor/mcp.json (Cursor Settings > Tools & MCP > New MCP server opens it) and add inside \"mcpServers\":",
			"\"" + SERVER + "\": { \"command\": \"" + CMD + "\", \"args\": " + JSON.stringify(ARGS).replace(/,/g, ", ") + " }",
			"Add the skill: save the output of `" + C.RUN_COMMAND + " skill --file` as ~/.cursor/skills/" + SKILL_NAME + "/SKILL.md",
		],
	},
	{
		id: "codex",
		name: "Codex",
		changes: [
			"Adds the pixelforge MCP server (codex mcp add, or a new table in ~/.codex/config.toml).",
			"Adds the icon skill to ~/.codex/skills/" + SKILL_NAME + " and turns on skills in config.toml.",
		],
		status(home, run) {
			const dir = path.join(home, ".codex");
			let toml = "";
			try { toml = fs.readFileSync(path.join(dir, "config.toml"), "utf8"); } catch (_) {}
			return {
				found: fs.existsSync(dir) || !!runCli("codex", ["--version"], run),
				configured: /^\s*\[mcp_servers\.pixelforge\]\s*$/m.test(toml) && hasSkill(dir),
			};
		},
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
		next: [
			"Restart Codex (quit and run `codex` again; in the IDE extension, reload the window).",
			"Type /mcp: \"pixelforge\" should be listed. Skills are switched on in config.toml ([features] skills = true).",
		],
		manual: [
			"Run `codex mcp add " + SERVER + " -- " + MCP_LINE + "`, or add to ~/.codex/config.toml:",
			...CODEX_TOML,
			"Add the skill: save the output of `" + C.RUN_COMMAND + " skill --file` as ~/.codex/skills/" + SKILL_NAME + "/SKILL.md, and add `skills = true` under [features].",
		],
	},
];

// Any other MCP client: by-hand steps only.
const OTHER = {
	id: "other",
	name: "Another MCP tool",
	manual: [
		"Add a stdio MCP server named \"" + SERVER + "\" with command \"" + CMD + "\" and arguments " + JSON.stringify(ARGS) + ".",
		"Give your agent the playbook: `" + C.RUN_COMMAND + " skill` prints it (paste it into AGENTS.md or your tool's rules).",
	],
};

const byId = (id) => TOOLS.find((t) => t.id === id) || (id === OTHER.id ? OTHER : null);

// What the picker and dashboard show: [{ id, name, found, configured }].
function statusAll(opts) {
	opts = opts || {};
	const home = opts.home || os.homedir();
	return TOOLS.map((t) => Object.assign({ id: t.id, name: t.name }, t.status(home, opts.run)));
}

// Install for the tools the user picked (ids). opts: { home, run } are test
// seams. Never throws: failures come back as { tool, error }.
function install(ids, opts) {
	opts = opts || {};
	const home = opts.home || os.homedir();
	return ids.map(byId).filter((t) => t && t.install).map((t) => {
		try {
			return t.install(home, opts.run);
		} catch (err) {
			return { tool: t.name, mcp: "manual", error: errText(err) };
		}
	});
}

// After setup: what happened, then exactly what to do next in each tool.
function describe(results) {
	const lines = [];
	for (const r of results) {
		const tool = TOOLS.find((t) => t.name === r.tool);
		lines.push("");
		if (r.error) {
			lines.push("✗ " + r.tool + ": " + r.error);
			lines.push("  Set it up by hand instead:");
			for (const l of tool.manual) lines.push("    " + l);
			continue;
		}
		lines.push("✓ " + r.tool + (r.mcp === "already" ? ": PixelForge was already connected (skill refreshed)." : ": PixelForge tools added, icon skill installed."));
		if (r.mcp === "manual") {
			lines.push("  " + r.tool + "'s command line wasn't found, so add the tools by hand:");
			lines.push("    " + r.manual);
		}
		lines.push("  Next:");
		tool.next.concat([STUDIO_STEP, ASK_STEP]).forEach((l, i) => lines.push("    " + (i + 1) + ". " + l));
	}
	return lines.join("\n").replace(/^\n/, "");
}

// By-hand steps for one tool or all of them (`setup --print [tool]`).
function manualText(id) {
	const list = id ? [byId(id)].filter(Boolean) : TOOLS.concat([OTHER]);
	const lines = [];
	for (const t of list) {
		lines.push(t.name);
		t.manual.forEach((l) => lines.push("    " + l));
		if (t.next) {
			lines.push("  Then:");
			t.next.forEach((l) => lines.push("    " + l));
		}
		lines.push("");
	}
	lines.push(STUDIO_STEP);
	return lines.join("\n");
}

module.exports = { TOOLS, OTHER, MCP_LINE, byId, statusAll, install, describe, manualText, skillText, addToCursorConfig, editCodexConfig };
