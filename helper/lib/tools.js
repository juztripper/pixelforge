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
	"- centerPart: a part inside the target to orbit around (e.g. \"Head\"); Manual framing then zooms around it, Auto still fits the whole model.",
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

const CHANGES_HELP = [
	"Changes (variants of the model itself, applied only to the temporary copy):",
	"- { part, property, value }: part is a path inside the target (\"Body\", \"Head/Eye\"; \"\" = the target itself). Absolute paths from `find` work too.",
	"- { part: \"*\", className?, name?, property, value }: EVERY object inside the target that can take the property, optionally only that class (\"SurfaceGui\", \"Decal\", \"BasePart\", \"ParticleEmitter\") or name. Works across models whose insides differ, and a model without any just skips it.",
	"- Hide things (faces, name tags, effects): { part: \"*\", className: \"SurfaceGui\", property: \"Enabled\", value: false } (BillboardGui likewise); decals: className \"Decal\", Transparency 1; particles: className \"ParticleEmitter\", Enabled false; a part: Transparency 1.",
	"- Allowed properties: parts Color, Material, Transparency (MeshPart also TextureID); Decal/Texture Texture, Color3, Transparency; ParticleEmitter/Beam/Trail Texture, Color, Transparency, Enabled (+ Rate); Highlight Enabled, FillColor, FillTransparency, OutlineColor, OutlineTransparency; SurfaceGui/BillboardGui Enabled; ImageLabel/ImageButton Image, ImageColor3, ImageTransparency, Visible.",
	"- Values are text typed against the property: \"#ffcc00\" or [255, 204, 0] for colors, \"Neon\"/\"Foil\"/\"Glass\" for Material, \"0.5\", \"true\", \"rbxassetid://123\".",
	"- Example golden variant: { label: \"Gold\", changes: [{ part: \"*\", className: \"BasePart\", property: \"Color\", value: \"#ffc83d\" }, { part: \"*\", className: \"BasePart\", property: \"Material\", value: \"Foil\" }] }. To see what is inside a model: `find` with under = the model and className (\"BasePart\", \"SurfaceGui\", \"Decal\").",
	"- Unknown settings are not silently used: results list them under `ignored`.",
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
const entries = (n) => (n === 1 ? "1 entry" : n + " entries");

const TOOLS = [
	{
		name: "status",
		title: "PixelForge status",
		description: "Start here. Reports whether Studio is connected, what the user has selected, saved presets, views and workflows, shots in memory and in the user's PixelForge Studio filmstrip, whether uploading is set up, and which actions need the user's approval.",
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
			"Explore first: capture ONE representative model with several `variants` (angles, FOV, padding, light, style, or `changes` such as colors and materials), compare the sheet, then capture every model with the winner. Captures stay in memory until published or discarded (about 200 shots).",
			"`workflow` runs one of the user's saved Capture Workflows on the targets instead of variants: the same steps, filters, changes and output names Batch Export would use (see `workflows`).",
			"Long runs return {pending, job}: call `wait` with that job.",
			SETTINGS_HELP,
			CHANGES_HELP,
		].join("\n\n"),
		inputSchema: obj({
			targets: { type: "array", items: { type: "string" }, minItems: 1, maxItems: 60, description: "Model or Part paths from `find`." },
			preset: { type: "string", description: "Start from this saved PixelForge preset." },
			settings: { type: "object", description: "Settings for every shot (see description).", additionalProperties: true },
			changes: { type: "array", items: { type: "object", additionalProperties: true }, description: "Changes for every shot (see description)." },
			variants: {
				type: "array",
				maxItems: 16,
				description: "Capture each target once per variant, each layered over `settings` and `changes`. targets x variants must be at most 60.",
				items: obj({
					label: { type: "string" },
					settings: { type: "object", additionalProperties: true },
					changes: { type: "array", items: { type: "object", additionalProperties: true } },
				}),
			},
			workflow: { type: "string", description: "Run this saved Capture Workflow (by name) on the targets instead of variants." },
			background: BACKGROUND,
		}, ["targets"]),
		categories: () => ["capture"],
		summary: (a) => {
			if (a.workflow) return "Run workflow \"" + a.workflow + "\" on " + plural((a.targets || []).length, "model");
			const n = (a.targets || []).length * Math.max(1, (a.variants || []).length);
			return "Capture " + plural(n, "icon");
		},
	},
	{
		name: "capture_view",
		title: "Capture the scene (Whole view)",
		description: [
			"Capture the live scene as Studio renders it, opaque, with nothing isolated: game thumbnails, map or lobby shots, a model in its environment. The user's camera is restored afterwards.",
			"Camera (pick one; the first given wins): `camera` {position, lookAt} in studs; `around` a Model/Part in Workspace, framed with the capture settings (orbitYaw, orbitPitch, fov, fitPadding; Auto fit by default); `view` a saved view (camera, size and effects; see presets kind \"scene\"); nothing = the user's current Studio view.",
			"Settings: iconWidth/iconHeight (e.g. 1920 x 1080 for a thumbnail, up to 4096), fov, and any effect key (color grade and style work; outline/glow need transparency, so they skip here). Variants compare cameras or settings in one call.",
			"Studio's View Selector gizmo (top corner of the viewport) can show up in the shot; if it does, ask the user to turn it off under View > View Selector.",
		].join("\n\n"),
		inputSchema: obj({
			camera: obj({
				position: { type: "array", items: { type: "number" }, minItems: 3, maxItems: 3 },
				lookAt: { type: "array", items: { type: "number" }, minItems: 3, maxItems: 3 },
			}, ["position", "lookAt"]),
			around: { type: "string", description: "Frame this Model/Part (in Workspace) inside its scene." },
			view: { type: "string", description: "A saved view (scene preset) by name." },
			settings: { type: "object", description: "Size, fov, orbit (for `around`) and effects for every shot.", additionalProperties: true },
			variants: {
				type: "array",
				maxItems: 16,
				items: obj({
					label: { type: "string" },
					camera: obj({
						position: { type: "array", items: { type: "number" }, minItems: 3, maxItems: 3 },
						lookAt: { type: "array", items: { type: "number" }, minItems: 3, maxItems: 3 },
					}, ["position", "lookAt"]),
					settings: { type: "object", additionalProperties: true },
				}),
			},
			name: { type: "string", description: "Base name for the shots (default: the view or model name, else \"View\")." },
			background: BACKGROUND,
		}),
		categories: () => ["capture"],
		summary: (a) => "Capture " + plural(Math.max(1, (a.variants || []).length), "scene view"),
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
		description: "List or read the user's saved PixelForge presets, or save one (from a shot's exact setup, or from settings) so the user can reuse it in Studio and Batch Export. kind \"scene\" works on saved views instead (Whole view cameras: save one from a capture_view shot, reuse it with capture_view {view}). Saving and deleting change the user's data.",
		inputSchema: obj({
			action: { type: "string", enum: ["list", "get", "save", "delete"] },
			kind: { type: "string", enum: ["model", "scene"], description: "\"model\" (default) presets, or \"scene\" saved views." },
			name: { type: "string" },
			fromShot: { type: "string", description: "save: copy the camera, size, light and effects that produced this shot." },
			settings: { type: "object", additionalProperties: true, description: "save: settings + effects layered over fromShot (or the current setup)." },
			overwrite: { type: "boolean", description: "save: replace an existing preset with this name." },
		}, ["action"]),
		categories: (a) => (a.action === "save" || a.action === "delete" ? ["presets"] : ["look"]),
		summary: (a) => {
			const what = a.kind === "scene" ? "view" : "preset";
			if (a.action === "save") return "Save " + what + " \"" + (a.name || "") + "\"";
			if (a.action === "delete") return "Delete " + what + " \"" + (a.name || "") + "\"";
			return "Read " + what + "s";
		},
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
		description: "The PixelForge Library of icons the user uploaded. search (default) finds entries by name or image id (e.g. to reuse an id instead of uploading again). create_folder, rename (one entry, or a folder with `folder` + `name`), move (entries into `folder`, created if needed; empty folder = top level), remove (entries) and delete_folder (a folder and its entries) organize it. Only Library records change: uploaded images always stay on Roblox.",
		inputSchema: obj({
			action: { type: "string", enum: ["search", "create_folder", "rename", "move", "remove", "delete_folder"] },
			search: { type: "string" },
			folder: { type: "string" },
			name: { type: "string", description: "create_folder / rename: the (new) name." },
			items: { type: "array", items: { type: "string" }, description: "Entries by Library id from search (\"12\") or image id (\"rbxassetid://123\")." },
			limit: { type: "integer", minimum: 1, maximum: 500 },
		}),
		categories: (a) => (!a.action || a.action === "search" ? ["look"] : ["library"]),
		summary: (a) => {
			const n = Array.isArray(a.items) ? a.items.length : 0;
			if (a.action === "create_folder") return "Library: create folder \"" + (a.name || a.folder || "") + "\"";
			if (a.action === "rename") return a.items ? "Library: rename an entry to \"" + (a.name || "") + "\"" : "Library: rename folder \"" + (a.folder || "") + "\" to \"" + (a.name || "") + "\"";
			if (a.action === "move") return "Library: move " + entries(n) + " to " + (a.folder ? "\"" + a.folder + "\"" : "the top level");
			if (a.action === "remove") return "Library: remove " + entries(n) + " (images stay on Roblox)";
			if (a.action === "delete_folder") return "Library: delete folder \"" + (a.folder || "") + "\" and its entries";
			return "Search the Library";
		},
	},
	{
		name: "filmstrip",
		title: "PixelForge Studio filmstrip",
		description: "Work together with the user's PixelForge Studio window. list shows the shots they captured by hand this session; import copies some into your shots (ids like s7) so view, edit, preview_ui and publish work on them; send puts your shots into their filmstrip and opens PixelForge Studio on them, so they can fine-tune by hand (an imported shot is updated in place). Import again to pick up their changes.",
		inputSchema: obj({
			action: { type: "string", enum: ["list", "import", "send"] },
			ids: { type: "array", items: { type: "string" }, description: "import: filmstrip ids from list (\"3\"), or [\"all\"]." },
			shots: SHOT_LIST,
		}),
		categories: (a) => (a.action === "send" ? ["capture"] : ["look"]),
		summary: (a) => (a.action === "send" ? "Send " + plural(count(a.shots), "shot") + " to PixelForge Studio" : a.action === "import" ? "Copy shots from PixelForge Studio" : "List PixelForge Studio shots"),
	},
	{
		name: "workflows",
		title: "Capture Workflows",
		description: [
			"The user's saved Capture Workflows: repeatable recipes Batch Export runs (one icon per model, plus variants such as colors or materials, with filters and output names). list, get (agent-friendly shape), preview (dry run on targets: names, skips, problems), save, delete. Run one with capture {targets, workflow}.",
			"save takes workflow: { name, filter?, steps: [{ name, kind: \"capture\" | \"variants\", preset?, nameTemplate?, when?, changes?: [{ part, className?, name?, property, value }], rows?: [{ label, value?, values? }], columns? }] }. Those are the only fields (anything else is refused). Everything a step does to the model itself (hide, recolor, swap a texture) is a change. A change on a named part needs `sample`, a model that has it (recorded as a path, so every model needs that path); part \"*\" + className/name needs no sample and finds the objects in each model. Name tokens: {name} {parent} {index} {group} {variant} {date} and row value keys; change values may use them too, e.g. value \"{value}\".",
			"Example, every pet with and without its face: { name: \"Pets + no face\", steps: [{ name: \"Normal\", kind: \"capture\", preset: \"Pets\" }, { name: \"No face\", kind: \"capture\", preset: \"Pets\", nameTemplate: \"{name}_NoFace\", changes: [{ part: \"*\", className: \"SurfaceGui\", property: \"Enabled\", value: false }] }] }.",
			"Example: { name: \"Pet colors\", steps: [{ name: \"Original\", kind: \"capture\" }, { name: \"Colors\", kind: \"variants\", nameTemplate: \"{name}_{variant}\", changes: [{ part: \"Body\", property: \"Color\", value: \"{value}\" }], rows: [{ label: \"Red\", value: \"#e53935\" }, { label: \"Gold\", value: \"#ffc83d\" }] }] }.",
			"Filters (filter for whole models, when per step): { mode: \"all\" | \"any\", rules: [{ kind: tag | name | class | attribute | descendant | property, key?, operator?, value?, part?, property?, negate? }] }; operators: equals, notEquals, contains, startsWith, endsWith, greaterThan, greaterOrEqual, lessThan, lessOrEqual, exists, has.",
			CHANGES_HELP,
		].join("\n\n"),
		inputSchema: obj({
			action: { type: "string", enum: ["list", "get", "preview", "save", "delete"] },
			name: { type: "string", description: "get / preview / delete: the workflow's name." },
			targets: { type: "array", items: { type: "string" }, description: "preview: model paths to try it on." },
			workflow: { type: "object", additionalProperties: true, description: "save: the workflow (see description)." },
			sample: { type: "string", description: "save: a model path that has the parts the changes and filters name." },
			overwrite: { type: "boolean", description: "save: replace the workflow with this name." },
		}),
		categories: (a) => (a.action === "save" || a.action === "delete" ? ["presets"] : ["look"]),
		summary: (a) => {
			const name = a.action === "save" ? (a.workflow && a.workflow.name) || "" : a.name || "";
			if (a.action === "save") return "Save workflow \"" + name + "\"";
			if (a.action === "delete") return "Delete workflow \"" + name + "\"";
			if (a.action === "preview") return "Preview workflow \"" + name + "\"";
			return "Read workflows";
		},
	},
	{
		name: "preview_ui",
		title: "Preview in the game UI",
		description: "Show shots inside the game's own UI in Studio (ImageLabels/ImageButtons, or a frame/grid containing them, filled in screen reading order) so the user can judge them in context. A hidden frame or disabled ScreenGui holding them is shown for the preview. Temporary: the original images (and hidden state) come back on stop, when agent access is turned off, or when PixelForge closes.",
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
// skill/SKILL.md, installed by `setup` or printed by `skill`).
const INSTRUCTIONS = [
	"PixelForge captures Roblox models as transparent PNG icons inside Roblox Studio, edits them, and saves or uploads them.",
	"Workflow: status -> find the models (ask the user where they are if unclear) -> capture ONE model with several variants and compare the contact sheet -> refine with edit -> capture every model with the winning settings -> check every sheet, recapture or edit the weak ones -> optionally presets save -> publish -> wire the returned ids into the game (project files or Roblox Studio's MCP).",
	"Also: color/material versions of a model via capture `changes` or a saved Capture Workflow (workflows, capture {workflow}); scene shots and thumbnails via capture_view; hand shots to the user's PixelForge Studio for fine-tuning (filmstrip send) or pick up theirs (filmstrip import); organize the Library (library actions).",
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
