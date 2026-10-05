"use strict";
// The agent tool catalog: the single description of what an AI agent can ask
// PixelForge to do. MCP (tools/list), the CLI (`tools`, `call`) and the
// bridge's permission checks all read this table. Every tool except `wait`
// runs inside Studio, where the plugin validates the arguments again through
// its own sanitizers (presets, effects, paths): nothing here is executable.

const SETTINGS_HELP = [
	"Capture settings (any subset; unspecified keys come from `preset`, else the user's current PixelForge setup, with framingMode defaulting to \"Auto\"):",
	"- iconWidth, iconHeight: output pixels 16-4096 (256 or 512 suit most UI icons).",
	"- framingMode: \"Auto\" fits the whole model tightly (recommended) | \"Manual\" uses orbitDistance/panX/panY.",
	"- fitPadding: 0-20, percent breathing room per edge in Auto.",
	"- orbitYaw -180..180 (180 = front of a model that faces -Z, the Roblox default; 145 = three-quarter), orbitPitch -89..89 (positive = camera above), orbitRoll -180..180.",
	"- fov: 5-90 (low = flat, near-orthographic; 30-50 suits icons).",
	"- orbitDistance 0.3-4, panX/panY -2..2 (Manual only). centerMode: \"Model\" | \"PrimaryPart\".",
	"- particleMode: \"As authored\" | \"Hidden\" | \"Upright sprites\". keepGlow: true keeps Bloom/Neon glow as soft alpha.",
	"- studioLightEnabled + studioLightAzimuth -180..180, studioLightElevation -80..80, studioLightStrength 0-8, studioFillStrength 0-4, studioLightShadows: a temporary key/fill light.",
	"- pose: { animation: name listed by `find`, at: 0-1 } poses a rig (Humanoid/AnimationController) before the shot.",
	"- Any effect key (see `edit`) to start the shots with that look.",
].join("\n");

const EFFECTS_HELP = [
	"Effects (any subset; colors are [r, g, b] floats 0-1; nothing needs a recapture):",
	"- adjustmentsEnabled + hueShift -180..180, saturation/brightness/contrast -1..1.",
	"- outlineEnabled, outlineThickness (export px), outlineColor, outlineOpacity 0-1.",
	"- glowEnabled, glowRadius, glowColor, glowOpacity. shadowEnabled, shadowOffsetX/Y, shadowBlur, shadowColor, shadowOpacity.",
	"- innerShadowEnabled, innerShadowOffsetX/Y, innerShadowBlur, innerShadowColor, innerShadowOpacity. chromaticEnabled, chromaticAmount.",
	"- styleMode: Original | Silhouette | Sketch | Cel shade | Pixel art | Halftone | Duotone (picking one applies its tuned starting look; then refine styleColorA/B, styleAmount 0-1, styleSize % of the long side, styleBands 2-8, styleDetail 0-1, styleKeepColors).",
	"- reserveEffectSpace (default true): shrink the icon just enough that effects never clip.",
].join("\n");

const BACKGROUND = {
	type: "string",
	enum: ["checker", "dark", "light"],
	description: "Preview background: checker shows transparency; dark/light show how the icon reads on UI.",
};

const SHOT_LIST = {
	type: "array",
	items: { type: "string" },
	description: "Shot ids like \"s3\" (from capture), or [\"all\"].",
};

const obj = (properties, required) => ({ type: "object", properties, required: required || [], additionalProperties: false });

const count = (list) => (Array.isArray(list) && list[0] !== "all" ? list.length : "all");
const plural = (n, word) => (n === 1 ? "1 " + word : n + " " + word + "s");

const TOOLS = [
	{
		name: "status",
		title: "PixelForge status",
		description: "Start here. Reports whether Studio is connected, what the user has selected, saved presets, shots in memory, whether uploading is set up, and which actions need the user's approval.",
		inputSchema: obj({}),
		categories: () => ["look"],
		summary: () => "Check PixelForge status",
		readOnly: true,
	},
	{
		name: "find",
		title: "Find models",
		description: "Search the open place for capturable models (Models and loose Parts) and the folders that hold them, in Workspace, ReplicatedStorage, ServerStorage, StarterPack and friends. Returns paths like \"ReplicatedStorage/Pets/Doggy\", sizes, and the poses each rig can take. If the user did not say where their models are and nothing obvious matches, ask them.",
		inputSchema: obj({
			query: { type: "string", description: "Case-insensitive name fragment, e.g. \"pet\"." },
			className: { type: "string", description: "Only instances of this class (IsA), e.g. \"Model\"." },
			tag: { type: "string", description: "Only instances with this CollectionService tag." },
			under: { type: "string", description: "Only search inside this path, e.g. \"ReplicatedStorage/Pets\"." },
			limit: { type: "integer", minimum: 1, maximum: 200, description: "Max results (default 50)." },
		}),
		categories: () => ["look"],
		summary: (a) => "Search the place" + (a.query ? " for \"" + a.query + "\"" : ""),
		readOnly: true,
	},
	{
		name: "select",
		title: "Select in Explorer",
		description: "Select instances in Studio's Explorer so the user can see what you mean.",
		inputSchema: obj({ paths: { type: "array", items: { type: "string" }, description: "Instance paths from `find`." } }, ["paths"]),
		categories: () => ["look"],
		summary: (a) => "Select " + plural((a.paths || []).length, "instance") + " in Explorer",
	},
	{
		name: "capture",
		title: "Capture icons",
		description: [
			"Capture transparent icons of one or more models. Each target is captured from a temporary copy staged away from the scene (the user's models are never moved or edited), with the same pipeline as PixelForge's Batch Export. Returns shot ids plus a labelled contact sheet so you can judge the results.",
			"Explore first: capture ONE representative model with several `variants` (angles, FOV, padding, light, style), compare the sheet, then capture every model with the winner. Captures stay in memory until published or discarded (about 200 shots).",
			"Long runs return {pending, job}: call `wait` with that job.",
			SETTINGS_HELP,
		].join("\n\n"),
		inputSchema: obj({
			targets: { type: "array", items: { type: "string" }, minItems: 1, maxItems: 60, description: "Model or Part paths from `find`." },
			preset: { type: "string", description: "Start from this saved PixelForge preset." },
			settings: { type: "object", description: "Settings for every shot (see description).", additionalProperties: true },
			variants: {
				type: "array",
				maxItems: 16,
				description: "Capture each target once per variant, each layered over `settings`. targets x variants must be at most 60.",
				items: obj({ label: { type: "string" }, settings: { type: "object", additionalProperties: true } }),
			},
			background: BACKGROUND,
		}, ["targets"]),
		categories: () => ["capture"],
		summary: (a) => {
			const n = (a.targets || []).length * Math.max(1, (a.variants || []).length);
			return "Capture " + plural(n, "icon");
		},
	},
	{
		name: "edit",
		title: "Edit effects",
		description: "Change the effects of captured shots without recapturing (fast). Returns the updated contact sheet.\n\n" + EFFECTS_HELP,
		inputSchema: obj({
			shots: SHOT_LIST,
			effects: { type: "object", description: "Effect values to set (see description).", additionalProperties: true },
			preset: { type: "string", description: "Copy this saved preset's effects first." },
			reset: { type: "boolean", description: "Clear every effect first." },
			background: BACKGROUND,
		}, ["shots"]),
		categories: () => ["capture"],
		summary: (a) => "Edit effects on " + plural(count(a.shots), "shot"),
	},
	{
		name: "view",
		title: "View shots",
		description: "Look at shots again: one shot at up to 1024 px, or several as a contact sheet.",
		inputSchema: obj({
			shots: SHOT_LIST,
			size: { type: "integer", minimum: 64, maximum: 1024, description: "Pixels per image (default: 512 for one shot, smaller for sheets)." },
			background: BACKGROUND,
		}, ["shots"]),
		categories: () => ["look"],
		summary: (a) => "View " + plural(count(a.shots), "shot"),
		readOnly: true,
	},
	{
		name: "shots",
		title: "Manage shots",
		description: "List the shots in memory, rename them (names become file and asset names), or discard ones you no longer need.",
		inputSchema: obj({
			action: { type: "string", enum: ["list", "rename", "discard"] },
			ids: SHOT_LIST,
			names: { type: "object", additionalProperties: { type: "string" }, description: "rename: { \"s3\": \"Doggy\" }." },
		}, ["action"]),
		categories: (a) => (a.action === "list" ? ["look"] : ["capture"]),
		summary: (a) => (a.action === "list" ? "List shots" : a.action === "rename" ? "Rename shots" : "Discard " + plural(count(a.ids), "shot")),
	},
	{
		name: "presets",
		title: "Presets",
		description: "List or read the user's saved PixelForge presets, or save one (from a shot's exact setup, or from settings) so the user can reuse it in Studio and Batch Export. Saving and deleting change the user's data.",
		inputSchema: obj({
			action: { type: "string", enum: ["list", "get", "save", "delete"] },
			name: { type: "string" },
			fromShot: { type: "string", description: "save: copy the camera, size, light and effects that produced this shot." },
			settings: { type: "object", additionalProperties: true, description: "save: settings + effects layered over fromShot (or the current setup)." },
			overwrite: { type: "boolean", description: "save: replace an existing preset with this name." },
		}, ["action"]),
		categories: (a) => (a.action === "save" || a.action === "delete" ? ["presets"] : ["look"]),
		summary: (a) => (a.action === "save" ? "Save preset \"" + (a.name || "") + "\"" : a.action === "delete" ? "Delete preset \"" + (a.name || "") + "\"" : "Read presets"),
	},
	{
		name: "publish",
		title: "Save / upload",
		description: "Export shots at full resolution with their effects: save PNGs to the user's save folder and/or upload them to Roblox as Image assets. Uploads are recorded in the PixelForge Library. Returns each shot's image id (rbxassetid://...) or file path plus a ready-to-paste Luau table { [name] = \"rbxassetid://...\" }. Wire those ids into the game yourself (edit the project's source files, or use Roblox Studio's own MCP tools); PixelForge never writes scripts.",
		inputSchema: obj({
			shots: SHOT_LIST,
			mode: { type: "string", enum: ["save", "upload", "both"] },
			folder: { type: "string", description: "Library folder and save subfolder, e.g. \"Pets\"." },
			names: { type: "object", additionalProperties: { type: "string" }, description: "Optional final names: { \"s3\": \"Doggy\" }." },
		}, ["shots", "mode"]),
		categories: (a) => (a.mode === "save" ? ["save"] : a.mode === "upload" ? ["upload"] : ["save", "upload"]),
		summary: (a) => {
			const n = count(a.shots);
			const what = n === "all" ? "all icons" : plural(n, "icon");
			const where = a.folder ? " (folder \"" + a.folder + "\")" : "";
			if (a.mode === "save") return "Save " + what + " as PNGs" + where;
			if (a.mode === "upload") return "Upload " + what + " to Roblox" + where;
			return "Save and upload " + what + " to Roblox" + where;
		},
	},
	{
		name: "library",
		title: "Library",
		description: "Search icons the user already uploaded with PixelForge (names, image ids, folders), e.g. to reuse an id instead of uploading again.",
		inputSchema: obj({
			search: { type: "string" },
			folder: { type: "string" },
			limit: { type: "integer", minimum: 1, maximum: 500 },
		}),
		categories: () => ["look"],
		summary: () => "Search the Library",
		readOnly: true,
	},
	{
		name: "preview_ui",
		title: "Preview in the game UI",
		description: "Show shots inside the game's own UI in Studio (ImageLabels/ImageButtons, or a frame/grid containing them, filled in screen reading order) so the user can judge them in context. Temporary: the original images come back on stop, when agent access is turned off, or when PixelForge closes.",
		inputSchema: obj({
			shots: SHOT_LIST,
			gui: { type: "array", items: { type: "string" }, description: "Paths like \"StarterGui/Shop/Grid\"." },
			stop: { type: "boolean", description: "Restore the UI's original images." },
		}),
		categories: () => ["capture"],
		summary: (a) => (a.stop ? "Stop the UI preview" : "Preview icons in the game UI"),
	},
	{
		name: "wait",
		title: "Wait for a job",
		description: "Keep waiting for a long-running call that answered {pending: true, job}.",
		inputSchema: obj({
			job: { type: "string" },
			waitSeconds: { type: "integer", minimum: 1, maximum: 120 },
		}, ["job"]),
		categories: () => [],
		summary: (a) => "Wait for " + a.job,
		readOnly: true,
		local: true,
	},
];

const BY_NAME = new Map(TOOLS.map((t) => [t.name, t]));

// Guidance every MCP client receives on connect (the full playbook is
// skill/SKILL.md, installed by `setup claude` or printed by `skill`).
const INSTRUCTIONS = [
	"PixelForge captures Roblox models as transparent PNG icons inside Roblox Studio, edits them, and saves or uploads them.",
	"Workflow: status -> find the models (ask the user where they are if unclear) -> capture ONE model with several variants and compare the contact sheet -> refine with edit -> capture every model with the winning settings -> check every sheet, recapture or edit the weak ones -> optionally presets save -> publish -> wire the returned ids into the game (project files or Roblox Studio's MCP).",
	"Judge icons like a UI artist: the silhouette reads at 64 px, consistent angle/padding/light across a set, no clipped parts, no stray scenery, readable on the UI background.",
	"Some actions may wait for the user's approval in Studio or the Uploader window; if a call is denied, ask the user instead of retrying.",
].join("\n");

function get(name) {
	return BY_NAME.get(name);
}

// MCP / CLI listing shape.
function list() {
	return TOOLS.map((t) => ({
		name: t.name,
		title: t.title,
		description: t.description,
		inputSchema: t.inputSchema,
		annotations: { title: t.title, readOnlyHint: !!t.readOnly, openWorldHint: t.name === "publish" },
	}));
}

module.exports = { TOOLS, INSTRUCTIONS, get, list };
