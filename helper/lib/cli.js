"use strict";
// Command-line entry. With no command it opens the dashboard (what Studio
// users have always run); the rest serve AI agents and scripts:
//   serve            run without the dashboard (background / CI)
//   mcp              MCP server over stdio (what AI tools launch)
//   setup [tool]     connect Claude Code, Cursor and Codex (every one found,
//                    or just `claude` | `cursor` | `codex`; `--print` = by hand)
//   skill [--cursor] print the agent playbook (for AGENTS.md / Cursor rules)
//   tools [name]     list the agent tools, or show one in full
//   call <tool> [json|@file]   call a tool; images are written as PNG files
//   status | wait <job>        shortcuts for `call status` / `call wait`
//   reconfigure      re-run the upload setup

const fs = require("fs");
const os = require("os");
const path = require("path");
const C = require("./constants");
const runtime = require("./runtime");
const tools = require("./tools");
const client = require("./client");
const clients = require("./clients");

const HELP = `PixelForge Uploader ${C.PACKAGE_VERSION}

Usage: ${C.RUN_COMMAND} [command]

  (no command)        Open the dashboard: Studio saves/uploads go through it
  serve               Run without the dashboard (logs only)
  reconfigure         Re-run the Roblox upload setup
  mcp                 MCP server for AI tools (they launch this themselves)
  setup [tool]        Connect your AI tools: Claude Code, Cursor and Codex
                      (all found on this computer, or claude | cursor | codex;
                      --print shows the settings to add by hand)
  skill [--cursor]    Print the agent playbook for AGENTS.md / Cursor rules
  tools [name]        List the agent tools, or describe one
  call <tool> [args]  Call a tool; args = JSON or @file.json
                      (--out <dir> for images, --client <name>)
  status              Shortcut for: call status
  wait <job>          Shortcut for: call wait '{"job":"<job>"}'

Environment: PIXELFORGE_PORT, PIXELFORGE_SAVE_DIR, PIXELFORGE_API_KEY,
PIXELFORGE_CREATOR_ID, PIXELFORGE_CREATOR_TYPE (user|group), PIXELFORGE_NO_MOUSE.`;

function option(argv, name) {
	const i = argv.indexOf(name);
	if (i < 0) return null;
	const value = argv[i + 1];
	argv.splice(i, 2);
	return value;
}

function detectClient() {
	if (process.env.PIXELFORGE_CLIENT) return process.env.PIXELFORGE_CLIENT;
	if (process.env.CLAUDECODE) return "claude-code";
	if (process.env.CURSOR_TRACE_ID) return "cursor";
	return "cli";
}

function parseArgs(raw) {
	if (!raw) return {};
	const text = raw.startsWith("@") ? fs.readFileSync(raw.slice(1), "utf8") : raw;
	const parsed = JSON.parse(text);
	if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("Arguments must be a JSON object.");
	return parsed;
}

// Images become PNG files so shell-based agents can open them.
function writeImages(res, outDir) {
	if (!res.images || !res.images.length) return [];
	fs.mkdirSync(outDir, { recursive: true });
	return res.images.map((img, i) => {
		const file = path.join(outDir, (res.job || "pixelforge") + "-" + (i + 1) + ".png");
		fs.writeFileSync(file, Buffer.from(img.data, "base64"));
		return { path: file, labels: img.labels || [] };
	});
}

async function callCommand(tool, rawArgs, argv) {
	const outDir = option(argv, "--out") || path.join(os.tmpdir(), "pixelforge-agent");
	const clientName = option(argv, "--client") || detectClient();
	if (!(await client.ping())) {
		console.error("The PixelForge Uploader isn't running. Start it with `" + C.RUN_COMMAND + "` (or `" + C.RUN_COMMAND + " serve` in the background).");
		return 1;
	}
	let args;
	try {
		args = parseArgs(rawArgs);
	} catch (err) {
		console.error("Bad arguments: " + err.message);
		return 2;
	}
	const res = await client.callTool(tool, args, { client: clientName });
	if (!res.ok) {
		console.error(res.error || "PixelForge reported an error.");
		return 1;
	}
	const out = res.pending ? res : { job: res.job, result: res.result };
	const images = writeImages(res, outDir);
	if (images.length) out.images = images;
	console.log(JSON.stringify(out, null, 2));
	return 0;
}

function describeTool(name) {
	const t = tools.get(name);
	if (!t) return "Unknown tool: " + name;
	return t.name + " — " + t.title + "\n\n" + t.description + "\n\nArguments (JSON schema):\n" + JSON.stringify(t.inputSchema, null, 2);
}

async function main(argv) {
	const cmd = argv[0];
	switch (cmd) {
		case undefined:
		case "start":
			return require("./tui").run();
		case "reconfigure":
			return require("./tui").run({ reconfigure: true });
		case "serve": {
			runtime.cfg = runtime.loadConfig() || {};
			const server = await require("./server").listen().catch((err) => {
				console.error(err && err.code === "EADDRINUSE" ? "Port " + C.PORT + " is already in use (is the Uploader already running?)." : String(err));
				process.exit(1);
			});
			console.log("PixelForge Uploader " + C.PACKAGE_VERSION + " serving on http://localhost:" + C.PORT + (runtime.canUpload() ? "" : " (save-only)"));
			const stop = () => { server.close(); process.exit(0); };
			process.on("SIGINT", stop);
			process.on("SIGTERM", stop);
			return undefined;
		}
		case "mcp":
			return require("./mcp").run();
		case "setup": {
			if (argv[1] === "--print") {
				console.log(clients.setupText());
				return 0;
			}
			if (argv[1] && !clients.TOOLS.some((t) => t.id === argv[1])) {
				console.error("Unknown tool: " + argv[1] + " (use claude, cursor or codex, or --print).");
				return 2;
			}
			const results = clients.install(argv[1]);
			console.log(clients.describe(results));
			return results.some((r) => r.error) ? 1 : 0;
		}
		case "skill":
			process.stdout.write(clients.skillText(argv[1] === "--cursor" ? "cursor" : "plain"));
			return 0;
		case "tools":
			console.log(argv[1] ? describeTool(argv[1]) : tools.TOOLS.map((t) => t.name.padEnd(12) + t.title).join("\n"));
			return 0;
		case "call":
			if (!argv[1]) { console.error("Usage: call <tool> [json|@file]"); return 2; }
			return callCommand(argv[1], argv[2], argv.slice(3));
		case "status":
			return callCommand("status", null, argv.slice(1));
		case "wait":
			if (!argv[1]) { console.error("Usage: wait <job>"); return 2; }
			return callCommand("wait", JSON.stringify({ job: argv[1] }), argv.slice(2));
		case "help":
		case "--help":
		case "-h":
			console.log(HELP);
			return 0;
		case "--version":
		case "-v":
			console.log(C.PACKAGE_VERSION);
			return 0;
		default:
			console.error("Unknown command: " + cmd + "\n\n" + HELP);
			return 2;
	}
}

module.exports = { main, HELP };
