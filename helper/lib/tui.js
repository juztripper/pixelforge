"use strict";
// The terminal dashboard. One interaction pattern everywhere, the one every
// terminal app teaches: each view is a vertical list, ↑/↓ moves a highlighted
// selection bar, Enter (or a click anywhere on the row) picks it. Choices open
// in a centered box with clearly listed options (approvals, permission modes,
// setting up an AI tool). Text always wraps to the window, long views scroll
// to keep the selection visible, and the selected row's explanation shows in
// the footer instead of being squeezed into the row.
//
// Rendering is declarative: every paint rebuilds the screen from state and
// records which screen row belongs to which option, so clicks and keys run the
// same code. Repaints are coalesced; anything that changes what is shown just
// emits runtime "change". Alternate screen, so quitting leaves the terminal as
// it was. Zero dependencies.

const readline = require("readline");
const os = require("os");
const path = require("path");
const C = require("./constants");
const runtime = require("./runtime");
const permissions = require("./permissions");
const files = require("./files");
const roblox = require("./roblox");
const clients = require("./clients");
const { listen } = require("./server");
const client = require("./client");
const { useColor, SGR, paint, col, bold, visibleLength, pad, fit, middle, wrap, link } = require("./term");

const TABS = [
	{ id: "home", label: "Home" },
	{ id: "agent", label: "AI agents" },
	{ id: "settings", label: "Settings" },
];
const KIND_COLOR = { ok: "green", error: "red", warn: "yellow", agent: "orange", info: null };
const MODE_COLOR = { allow: "green", ask: "yellow", block: "red" };
const MODE_LABEL = { allow: "Allow", ask: "Ask", block: "Block" };
const MARGIN = "  ";
const LABEL_W = 13;
// Ignore Enter this long after an approval box pops up, so a keypress meant
// for something else can never approve an upload by accident.
const APPROVAL_GUARD_MS = 700;

const ui = {
	tab: "home",
	mode: "menu", // "menu" | "prompt" | "busy"
	focus: { home: 0, agent: 0, settings: 0 },
	scroll: { home: 0, agent: 0, settings: 0 },
	modal: null, // { title, body: [text], options: [{ label, hint?, tone?, run? }], focus, closable }
	approvalFocus: {},
	approvalShownAt: 0,
	approvalId: null,
	flash: null,
	mouse: true,
	hover: null, // { x, y, key } where the mouse last moved (key = row:x1 of the region under it)
	server: null,
	regions: [],
	activate: null, // runs the selected option (set every paint)
	move: null,
	toolStatus: null,
	renderTimer: null,
};

// ---------- small helpers ----------

const creatorPhrase = (cfg) => (!cfg || !cfg.creatorId ? "not set up" : (cfg.creatorType === "group" ? "group " : "your account ") + cfg.creatorId);
const maskKey = (k) => (!k ? "none yet" : String(k).length <= 4 ? "••••" : "••••••••" + String(k).slice(-4));
const ago = (t) => {
	const s = Math.max(0, Math.round((Date.now() - t) / 1000));
	return s < 60 ? "just now" : s < 3600 ? Math.round(s / 60) + " min ago" : Math.round(s / 3600) + " h ago";
};
const clock = (t) => new Date(t).toTimeString().slice(0, 5);

function flash(text, kind) {
	ui.flash = { text, kind: kind || "info", until: Date.now() + 5000 };
	runtime.changed();
	setTimeout(() => runtime.changed(), 5100).unref();
}

function openModal(modal) {
	ui.modal = Object.assign({ focus: 0, closable: true }, modal);
	runtime.changed();
}

function closeModal() {
	ui.modal = null;
	runtime.changed();
}

// ---------- views: each returns a list of blocks ----------
// { kv: label, value }          info row (value wraps under itself)
// { text, color? }              paragraph (wraps)
// { heading }                   section title
// { gap: true }
// { action: label, value?, valueColor?, hint?, tone?, run }   selectable row

function bridgeState() {
	return runtime.bridge ? runtime.bridge.snapshot() : { approvals: [], permissions: runtime.agentPermissions(), connected: false, running: [], clients: [], activity: [], grants: [] };
}

function studioText(state) {
	return state.connected
		? col("green", "● Connected") + ": AI agents can use PixelForge"
		: col("gray", "○ Not connected. In Studio: PixelForge toolbar > Agent > turn it on.");
}

function homeView(state) {
	const st = runtime.stats;
	const avg = st.uploads ? " (avg " + (st.uploadMs / st.uploads / 1000).toFixed(1) + "s)" : "";
	const blocks = [
		{ kv: "Status", value: col("green", "● Running") + col("gray", " on localhost:" + C.PORT) },
		{ kv: "Uploads", value: runtime.canUpload() ? "To " + creatorPhrase(runtime.cfg) : col("yellow", "Off") + ": saving PNGs only" },
		{ kv: "Save to", value: runtime.saveDir() },
		{ kv: "Studio", value: studioText(state) },
		{ kv: "This session", value: st.uploads + " uploaded" + avg + ", " + st.saves + " saved" },
	];
	for (const job of state.running || []) {
		blocks.push({ kv: "Agent", value: col("orange", job.client) + ": " + job.summary + (job.progress ? col("gray", " (" + job.progress + ")") : "") });
	}
	const b = runtime.batch;
	if (b) {
		const parts = [b.done + " of " + b.total + " steps"];
		if (b.failed) parts.push(col("red", b.failed + " failed"));
		if (b.done > 0 && b.done < b.total) parts.push(col("gray", "about " + Math.ceil((Date.now() - b.t0) / 1000 / b.done * (b.total - b.done)) + "s left"));
		blocks.push({ kv: "Batch Export", value: b.name + ": " + parts.join(", ") }, { bar: b.total > 0 ? b.done / b.total : 0 });
	}
	blocks.push({ heading: "Actions" });
	blocks.push({ action: "Open the save folder", hint: "Opens " + runtime.saveDir() + " in your file browser.", run: openSaveFolder });
	if (runtime.canUpload()) {
		blocks.push({ action: "Test my API key", hint: "Asks Roblox whether your key works. Nothing is uploaded.", run: testKey });
	} else {
		blocks.push({ action: "Set up uploading to Roblox", tone: "primary", hint: "Saving PNGs works without it. Uploading needs a free Open Cloud API key; this walks you through it.", run: setupUploading });
	}
	blocks.push({ heading: "Recent activity" });
	const recent = runtime.logLines.slice(-30);
	if (!recent.length) blocks.push({ text: "Nothing yet. Leave this window open while you work in Studio.", color: "gray" });
	for (const e of recent.reverse()) blocks.push({ log: e });
	return blocks;
}

function agentView(state) {
	const agents = (state.clients || []).slice().sort((a, b) => b.lastSeen - a.lastSeen);
	const blocks = [
		{ kv: "Studio", value: studioText(state) },
		{ kv: "AI tools", value: agents.length ? agents.slice(0, 3).map((c) => col("orange", c.name) + col("gray", " (" + c.calls + " calls, " + ago(c.lastSeen) + ")")).join(", ") : col("gray", "None has used PixelForge yet. Connect one below.") },
	];
	const busy = (state.running || []).length + (state.queued || 0);
	if (busy) blocks.push({ action: "Stop agent work", value: busy + " running", valueColor: "orange", tone: "danger", hint: "Cancels everything queued and stops the current capture after the icon in progress.", run: () => runtime.bridge.stopAll("terminal") });

	blocks.push({ heading: "What agents may do" });
	blocks.push({ text: "Allow: no questions. Ask: you approve each time, here or in Studio. Block: never.", color: "gray" });
	for (const c of permissions.CATEGORIES) {
		const mode = state.permissions[c.id];
		const granted = mode === "ask" && (state.grants || []).includes(c.id);
		blocks.push({
			action: c.label,
			value: MODE_LABEL[mode] + (granted ? " (allowed this session)" : ""),
			valueColor: MODE_COLOR[mode],
			hint: c.detail + ". Select to change.",
			run: () => permissionModal(c, mode),
		});
	}
	blocks.push({ action: "Reset to recommended", hint: "Look around, capture and save PNGs: Allow. Change presets & workflows, organize the Library and upload: Ask.", run: resetPermissions });

	blocks.push({ heading: "Connect an AI tool" });
	blocks.push({ text: "Pick a tool to add PixelForge's tools and its icon-making skill to it. You'll see exactly what changes first.", color: "gray" });
	if (!ui.toolStatus) ui.toolStatus = clients.statusAll({ run: NO_CLI });
	for (const t of ui.toolStatus) {
		blocks.push({
			action: t.name,
			value: t.configured ? "● Connected" : t.found ? "Found, not connected" : "Not found",
			valueColor: t.configured ? "green" : "gray",
			hint: t.configured ? "Already set up. Select to set it up again (safe: nothing is duplicated)." : "Select to see what will change, then confirm.",
			run: () => toolModal(t.id),
		});
	}
	blocks.push({ action: "Another MCP tool", hint: "Shows the settings to add by hand.", run: () => openModal({ title: "Another MCP tool", body: clients.manualText("other").split("\n"), options: [{ label: "Done" }] }) });

	const activity = (state.activity || []).slice(-15).reverse();
	if (activity.length) {
		blocks.push({ heading: "Agent activity" });
		for (const e of activity) blocks.push({ log: { time: e.time, text: e.text, kind: e.kind } });
	}
	return blocks;
}

function settingsView() {
	const cfg = runtime.cfg;
	const blocks = [{ heading: "Uploading" }];
	if (runtime.canUpload()) {
		blocks.push({ action: "Upload to", value: creatorPhrase(cfg), hint: "Your account or a group. Select to change.", run: changeCreator });
		blocks.push({ action: "API key", value: maskKey(cfg && cfg.apiKey), hint: "Your Open Cloud key (needs asset:write). Select to replace it.", run: changeApiKey });
		blocks.push({ action: "Test my API key", hint: "Asks Roblox whether your key works. Nothing is uploaded.", run: testKey });
	} else {
		blocks.push({ action: "Set up uploading to Roblox", value: "Off", valueColor: "yellow", tone: "primary", hint: "Saving PNGs works without it. Uploading needs a free Open Cloud API key; this walks you through it.", run: setupUploading });
	}
	blocks.push({ heading: "Saving" });
	blocks.push({ action: "Save folder", value: runtime.saveDir(), valuePath: true, hint: runtime.saveDir() + ". Select to pick a different folder.", run: changeSaveFolder });
	blocks.push({ action: "Open the save folder", hint: "Opens it in your file browser.", run: openSaveFolder });
	blocks.push({ heading: "This window" });
	blocks.push({ action: "Mouse clicks", value: ui.mouse ? "On" : "Off", hint: "On: rows light up as you point at them and a click picks one. Turn it off to select and copy text in this window with a plain drag.", run: toggleMouse });
	blocks.push({ heading: "About" });
	blocks.push({ kv: "Version", value: C.PACKAGE_VERSION + col("gray", " (protocol " + C.PROTOCOL_VERSION + ")") });
	blocks.push({ kv: "Settings file", value: C.CONFIG_FILE });
	blocks.push({ kv: "Help", value: link("https://www.npmjs.com/package/" + C.PACKAGE_NAME, col("cyan", "Uploader guide")) + col("gray", "  ·  ") + link(C.CREDENTIALS_URL, col("cyan", "Open Cloud API keys")) });
	return blocks;
}

// ---------- modals ----------

function permissionModal(category, current) {
	const options = permissions.MODES.map((mode) => ({
		label: MODE_LABEL[mode] + (mode === current ? "  (current)" : ""),
		tone: mode === "block" ? "danger" : null,
		hint: mode === "allow" ? "Agents do it without asking."
			: mode === "ask" ? "You approve each time, here or in Studio's Agent panel. \"Allow this session\" skips the rest."
			: "Agents can't do it; they're told to ask you.",
		run: () => setMode(category.id, mode),
	}));
	options.push({ label: "Cancel" });
	openModal({ title: category.label, body: [category.detail + "."], options, focus: permissions.MODES.indexOf(current) });
}

function toolModal(id) {
	const tool = clients.TOOLS.find((t) => t.id === id);
	openModal({
		title: "Set up " + tool.name,
		body: ["This will:"].concat(tool.changes.map((c) => "• " + c), ["", "Nothing else on your computer changes, and running it again is safe."]),
		options: [
			{ label: "Set up " + tool.name, tone: "primary", run: () => setupTool(id) },
			{ label: "Show the steps to do it myself", run: () => openModal({ title: tool.name + " by hand", body: clients.manualText(id).split("\n"), options: [{ label: "Done" }] }) },
			{ label: "Cancel" },
		],
	});
}

function approvalModal(state) {
	const a = state.approvals[0];
	if (ui.approvalId !== a.id) {
		ui.approvalId = a.id;
		ui.approvalShownAt = Date.now();
	}
	const more = state.approvals.length - 1;
	return {
		title: a.client + " wants to",
		body: [a.summary].concat(more ? ["", more + " more request" + (more === 1 ? "" : "s") + " waiting after this one."] : []),
		options: [
			{ label: "Allow once", tone: "primary", run: () => decide(a.id, "once") },
			{ label: "Allow for this session", hint: "Also allows this kind of action until you close Studio, turn agents off, or close this window.", run: () => decide(a.id, "session") },
			{ label: "Deny", tone: "danger", hint: "The agent is told you said no.", run: () => decide(a.id, "deny") },
		],
		focus: ui.approvalFocus[a.id] || 0,
		closable: false,
		approval: a.id,
	};
}

// ---------- layout ----------

function size() {
	const cols = process.stdout.columns || 80;
	const rows = process.stdout.rows || 24;
	return { cols, rows, W: Math.max(36, Math.min(cols - 4, 100)) };
}

// Blocks -> lines; each line may belong to an action (index) for focus,
// scrolling and clicks.
function layoutBlocks(blocks, W, focus) {
	const lines = [];
	const actions = [];
	const push = (text, action) => lines.push({ text, action });
	for (const b of blocks) {
		if (b.heading) {
			if (lines.length) push("");
			push(bold(col("orange", b.heading)));
		} else if (b.gap) {
			push("");
		} else if (b.kv !== undefined) {
			const parts = wrap(stripStyles(b.value), W - LABEL_W);
			const styled = parts.length === 1 ? [b.value] : parts;
			styled.forEach((p, i) => push((i === 0 ? col("gray", pad(b.kv, LABEL_W)) : " ".repeat(LABEL_W)) + p));
		} else if (b.text !== undefined) {
			for (const l of wrap(b.text, W)) push(b.color ? col(b.color, l) : l);
		} else if (b.bar !== undefined) {
			const barW = Math.max(10, W - LABEL_W);
			const filled = Math.round(Math.min(1, b.bar) * barW);
			push(" ".repeat(LABEL_W) + col("green", "█".repeat(filled)) + col("gray", "░".repeat(barW - filled)));
		} else if (b.log) {
			const prefix = clock(b.log.time) + "  ";
			wrap(b.log.text, W - prefix.length).forEach((l, i) => push((i === 0 ? col("gray", prefix) : " ".repeat(prefix.length)) + (KIND_COLOR[b.log.kind] ? col(KIND_COLOR[b.log.kind], l) : l)));
		} else if (b.action) {
			const index = actions.length;
			actions.push(b);
			push(actionRow(b, W, index === focus), index);
		}
	}
	return { lines, actions };
}

const stripStyles = (s) => String(s).replace(/\x1b\[[0-9;?<]*[A-Za-z]|\x1b\]8;;[^\x07]*\x07/g, "");

// "❯ Label ............ value" across the full width; the selected row is a
// solid accent bar so it reads as the thing Enter will press; the row under
// the mouse gets a quieter bar.
function actionRow(b, W, focused, hovered) {
	const label = b.action;
	const room = W - 4 - Array.from(label).length - 2;
	let value = b.value ? String(b.value) : "";
	if (value && b.valuePath) value = middle(value, Math.max(8, room));
	else if (value) value = stripStyles(fit(value, Math.max(4, room)));
	const gapW = Math.max(1, W - 4 - Array.from(label).length - Array.from(value).length);
	if (focused) {
		const text = " ❯ " + label + " ".repeat(gapW) + value + " ";
		return useColor ? SGR.focus + SGR.bold + pad(text, W) + SGR.reset : "> " + label + " ".repeat(gapW) + value;
	}
	if (hovered && useColor) return SGR.hover + pad("   " + label + " ".repeat(gapW) + value + " ", W) + SGR.reset;
	const labelColor = b.tone === "danger" ? "red" : b.tone === "primary" ? "orange" : null;
	return "   " + (labelColor ? col(labelColor, label) : label) + " ".repeat(gapW) + (b.valueColor ? col(b.valueColor, value) : col("gray", value)) + " ";
}

// The centered box for choices. Returns { lines, options } with option line
// indexes for clicks.
function layoutModal(modal, W, maxH) {
	const BW = Math.min(W, 78);
	const inner = BW - 4;
	const lines = [];
	const border = (s) => col("orange", s);
	const row = (content) => lines.push({ text: border("│ ") + pad(fit(content, inner), inner) + border(" │") });
	const title = " " + modal.title + " ";
	lines.push({ text: border("╭─") + bold(fit(title, inner)) + border("─".repeat(Math.max(0, inner - visibleLength(fit(title, inner)))) + "─╮") });
	row("");
	const bodyLines = [];
	for (const t of modal.body) for (const l of wrap(t, inner - 1)) bodyLines.push(l);
	// Too tall for the window: the text scrolls (↑↓ in a one-button box).
	const room = Math.max(3, maxH - modal.options.length - 6);
	if (bodyLines.length > room) {
		const maxScroll = bodyLines.length - (room - 1);
		modal.scroll = Math.max(0, Math.min(modal.scroll || 0, maxScroll));
		modal.maxScroll = maxScroll;
		const shown = bodyLines.slice(modal.scroll, modal.scroll + room - 1);
		shown.forEach((l) => row(" " + l));
		row(col("gray", modal.scroll < maxScroll ? " ↓ more (↑↓ to scroll)" : " ↑ (↑↓ to scroll)"));
	} else {
		modal.maxScroll = 0;
		bodyLines.forEach((l) => row(" " + l));
	}
	row("");
	modal.options.forEach((o, i) => {
		const focused = i === modal.focus;
		const label = (focused ? " ❯ " : "   ") + o.label;
		const styled = focused
			? (useColor ? SGR.focus + SGR.bold + pad(label, inner) + SGR.reset : "> " + o.label)
			: (o.tone === "danger" ? col("red", label) : o.tone === "primary" ? col("orange", label) : label);
		const hoverText = !focused && useColor ? border("│ ") + paint(SGR.hover, pad(label, inner)) + border(" │") : null;
		lines.push({ text: border("│ ") + pad(styled, inner) + border(" │"), option: i, hoverText });
	});
	row("");
	lines.push({ text: border("╰" + "─".repeat(BW - 2) + "╯") });
	return { lines, indent: Math.max(0, Math.floor((W - BW) / 2)) };
}

// ---------- paint ----------

function render() {
	ui.renderTimer = null;
	if (!runtime.interactive || ui.mode === "prompt") return;
	const { cols, rows, W } = size();
	const state = bridgeState();
	const out = [];
	const regions = [];
	const hov = ui.hover;
	const hovering = (row, x1, x2) => !!hov && hov.y === row && hov.x >= x1 && hov.x <= x2;

	// Header: name + version, then the view tabs.
	const title = MARGIN + col("orange", "◆ ") + bold("PixelForge Uploader");
	const version = col("gray", "v" + C.PACKAGE_VERSION);
	out.push(title + " ".repeat(Math.max(1, W + 2 - visibleLength(title) - visibleLength(version))) + version);
	let tabsLine = MARGIN;
	for (const t of TABS) {
		let label = " " + t.label + (t.id === "agent" && state.approvals.length ? " (" + state.approvals.length + ")" : "") + " ";
		const x1 = visibleLength(tabsLine) + 1;
		const x2 = x1 + Array.from(label).length - 1;
		const look = t.id === ui.tab ? SGR.tab : hovering(out.length + 1, x1, x2) ? SGR.hover : SGR.gray;
		tabsLine += paint(look, label) + " ";
		regions.push({ row: out.length + 1, x1, x2, run: () => setTab(t.id) });
	}
	out.push(tabsLine);
	out.push(MARGIN + col("gray", "─".repeat(W)));

	// Footer (built first so the body knows its height).
	const modal = state.approvals.length ? approvalModal(state) : ui.modal;
	const blocks = modal ? [] : ui.tab === "home" ? homeView(state) : ui.tab === "agent" ? agentView(state) : settingsView();
	// While a box is open the list isn't built: keep its selection as it was.
	const focus = modal ? ui.focus[ui.tab] : Math.max(0, Math.min(ui.focus[ui.tab], blocks.filter((b) => b.action).length - 1));
	ui.focus[ui.tab] = focus;
	const laid = modal ? null : layoutBlocks(blocks, W, focus);
	const selected = modal ? modal.options[modal.focus] : laid.actions[focus];
	// Two fixed hint lines, filled in after the body is laid out so the row
	// under the mouse can explain itself (and the list never jumps when hints
	// change length).
	const footer = ["", "", ""];
	if (ui.flash && ui.flash.until > Date.now()) footer.push(MARGIN + fit(KIND_COLOR[ui.flash.kind] ? col(KIND_COLOR[ui.flash.kind], ui.flash.text) : ui.flash.text, W));
	const legend = modal
		? (modal.options.length === 1 ? "↑↓ scroll · Enter close" : "↑↓ choose · Enter confirm") + (modal.closable && modal.options.length > 1 ? " · Esc close" : "")
		: "↑↓ move · Enter select" + (ui.mouse ? " (or click)" : "") + " · ←→ or Tab switch view · q quit";
	for (const l of wrap(legend, W)) footer.push(MARGIN + col("gray", l));
	const bodyH = Math.max(4, rows - out.length - footer.length - 1);

	if (modal) {
		const box = layoutModal(modal, W, bodyH);
		out.push("");
		for (const l of box.lines) {
			const prefix = MARGIN + " ".repeat(box.indent);
			if (l.option !== undefined) {
				const i = l.option;
				const x1 = prefix.length + 1;
				const x2 = prefix.length + Math.min(W, 78);
				regions.push({ row: out.length + 1, x1, x2, hint: modal.options[i].hint, run: () => chooseModal(i) });
				if (l.hoverText && hovering(out.length + 1, x1, x2)) {
					out.push(prefix + l.hoverText);
					continue;
				}
			}
			out.push(prefix + l.text);
		}
	} else {
		// Scroll so the selected row is always visible.
		const lines = laid.lines;
		const focusLine = lines.findIndex((l) => l.action === focus);
		let top = ui.scroll[ui.tab];
		if (focusLine >= 0) {
			if (focusLine < top + 1) top = Math.max(0, focusLine - 2);
			if (focusLine > top + bodyH - 2) top = focusLine - bodyH + 2;
		}
		top = Math.max(0, Math.min(top, Math.max(0, lines.length - bodyH)));
		ui.scroll[ui.tab] = top;
		const visible = lines.slice(top, top + bodyH);
		if (top > 0) visible[0] = { text: col("gray", "↑ more above") };
		if (top + bodyH < lines.length) visible[visible.length - 1] = { text: col("gray", "↓ more below") };
		for (const l of visible) {
			if (l.action !== undefined) {
				const index = l.action;
				const b = laid.actions[index];
				regions.push({ row: out.length + 1, x1: 1, x2: cols, hint: b.hint, run: () => { ui.focus[ui.tab] = index; activateSelected(); } });
				if (index !== focus && hovering(out.length + 1, 1, cols)) {
					out.push(MARGIN + actionRow(b, W, false, true));
					continue;
				}
			}
			out.push(MARGIN + l.text);
		}
	}
	// Pointing at a row explains it before you click; otherwise the selection.
	const pointed = hov && regions.find((r) => hovering(r.row, r.x1, r.x2));
	const hint = (pointed && pointed.hint) || (selected && selected.hint);
	if (hint) wrap(hint, W).slice(0, 2).forEach((l, i) => { footer[1 + i] = MARGIN + col("gray", l); });
	while (out.length < rows - footer.length) out.push("");
	for (const l of footer) out.push(l);

	ui.regions = regions;
	ui.current = { modal, actions: laid ? laid.actions : [] };
	process.stdout.write("\x1b[H\x1b[?25l" + out.slice(0, rows).map((l) => fit(l, cols - 1) + "\x1b[K").join("\n") + "\x1b[J");
}

function scheduleRender() {
	if (ui.renderTimer || !runtime.interactive) return;
	ui.renderTimer = setTimeout(render, 30);
}

// ---------- selection ----------

function moveSelection(delta) {
	const cur = ui.current;
	if (!cur) return;
	if (cur.modal && cur.modal.options.length === 1 && cur.modal.maxScroll) {
		ui.modal.scroll = Math.max(0, Math.min(cur.modal.maxScroll, (ui.modal.scroll || 0) + delta));
	} else if (cur.modal) {
		const n = cur.modal.options.length;
		const next = (cur.modal.focus + delta + n) % n;
		if (cur.modal.approval) ui.approvalFocus[cur.modal.approval] = next;
		else ui.modal.focus = next;
	} else if (cur.actions.length) {
		ui.focus[ui.tab] = Math.max(0, Math.min(cur.actions.length - 1, ui.focus[ui.tab] + delta));
	}
	scheduleRender();
}

function chooseModal(i) {
	const modal = ui.current && ui.current.modal;
	if (!modal) return;
	if (modal.approval && Date.now() - ui.approvalShownAt < APPROVAL_GUARD_MS) return;
	const option = modal.options[i];
	if (!modal.approval) ui.modal = null;
	runAction(option && option.run);
	runtime.changed();
}

function activateSelected() {
	const cur = ui.current;
	if (!cur) return;
	if (cur.modal) return chooseModal(cur.modal.focus);
	const action = cur.actions[ui.focus[ui.tab]];
	if (action) runAction(action.run);
}

function runAction(run) {
	if (!run || ui.mode !== "menu") return;
	Promise.resolve().then(run).catch((err) => flash(String(err && err.message ? err.message : err), "error"));
	scheduleRender();
}

function setTab(id) {
	if (id !== ui.tab) ui.toolStatus = null; // re-check tools when the view opens again
	ui.tab = id;
	scheduleRender();
}

function stepTab(delta) {
	if (ui.current && ui.current.modal) return;
	const i = TABS.findIndex((t) => t.id === ui.tab);
	setTab(TABS[(i + delta + TABS.length) % TABS.length].id);
}

// ---------- actions ----------

function decide(id, decision) {
	if (runtime.bridge) runtime.bridge.decide(id, decision, "terminal");
}

function setMode(category, mode) {
	if (runtime.bridge) runtime.bridge.setPermission(category, mode);
	else runtime.setAgentPermissions(Object.assign(runtime.agentPermissions(), { [category]: mode }));
	flash(permissions.label(category) + ": " + MODE_LABEL[mode] + ".", "ok");
}

function resetPermissions() {
	if (runtime.bridge) runtime.bridge.resetPermissions();
	else runtime.setAgentPermissions(permissions.defaults());
	flash("Agent permissions reset to recommended.", "ok");
}

function toggleMouse() {
	ui.mouse = !ui.mouse;
	ui.hover = null;
	setMouse(ui.mouse);
	runtime.updateConfig({ tui: Object.assign({}, (runtime.cfg && runtime.cfg.tui) || {}, { mouse: ui.mouse }) });
	flash(ui.mouse ? "Mouse clicks are on." : "Mouse clicks are off: drag to select text.", "ok");
}

function setMouse(on) {
	// 1003 = presses plus every move (for hover), 1006 = SGR coordinates (no
	// 223-column limit). Terminals without 1003 just skip the hover.
	process.stdout.write(on ? "\x1b[?1003h\x1b[?1006h" : "\x1b[?1003l\x1b[?1000l\x1b[?1006l");
}

async function openSaveFolder() {
	try {
		await files.openFolder(runtime.saveDir());
		flash("Opened " + runtime.saveDir(), "ok");
	} catch (err) {
		flash("Could not open the save folder: " + (err && err.message ? err.message : err), "error");
	}
}

async function testKey() {
	if (!runtime.canUpload()) return flash("No API key set yet.", "warn");
	flash("Checking your API key with Roblox…", "info");
	const res = await roblox.testKey();
	runtime.log((res.ok ? "✓ " : "✗ ") + res.message, res.ok ? "ok" : "error");
	flash(res.message, res.ok ? "ok" : "error");
}

// Status checks skip the tools' CLIs (spawning one per repaint would stall
// the dashboard); the setup itself uses them.
const NO_CLI = () => ({ error: new Error("skipped"), status: null });

function setupTool(id) {
	const results = clients.install([id]);
	ui.toolStatus = null;
	const r = results[0];
	const ok = r && !r.error && r.mcp !== "manual";
	runtime.log((ok ? "✓ " : "✗ ") + r.tool + (ok ? " is connected to PixelForge" : " needs a hand: see the steps"), ok ? "ok" : "warn");
	openModal({
		title: ok ? r.tool + " is set up" : r.tool + " needs a hand",
		body: clients.describe(results).split("\n").map((l) => l.replace(/^\s+/, (s) => s.slice(0, 2))),
		options: [{ label: "Done" }],
	});
}

// ---------- line prompts (API key, creator, typed folder) ----------

function ask(rl, q) {
	return new Promise((r) => rl.question(q, (a) => r(a.trim())));
}

async function askApiKey(rl) {
	for (;;) {
		const v = await ask(rl, "  Paste your API key (or press Enter to cancel): ");
		if (!v) return null;
		if (v.length >= 10) return v;
		process.stdout.write("  " + col("yellow", "That looks too short. Paste the whole key.") + "\n");
	}
}

async function askCreator(rl) {
	const t = await ask(rl, "  Upload to (1) your account or (2) a group? [1/2]: ");
	if (t === "") return null;
	const creatorType = t === "2" ? "group" : "user";
	for (;;) {
		const id = await ask(rl, "  Enter the " + (creatorType === "group" ? "group" : "account") + " id (numbers only): ");
		if (!id) return null;
		if (/^\d+$/.test(id)) return { creatorType, creatorId: id };
		process.stdout.write("  " + col("yellow", "Please enter digits only (the numeric id).") + "\n");
	}
}

// Pause the dashboard for a few typed answers, then always restore it.
async function lineSession(title, fn) {
	ui.mode = "prompt";
	if (ui.mouse) setMouse(false);
	try { process.stdin.setRawMode(false); } catch (_) {}
	process.stdout.write("\x1b[H\x1b[2J\x1b[?25h\n  " + col("orange", "◆ ") + bold(title) + "\n\n");
	const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
	try {
		return await fn(rl);
	} finally {
		rl.close();
		try { process.stdin.setRawMode(true); } catch (_) {}
		process.stdin.resume();
		if (ui.mouse) setMouse(true);
		ui.hover = null;
		ui.mode = "menu";
		process.stdout.write("\x1b[2J");
		scheduleRender();
	}
}

function changeApiKey() {
	return lineSession("Change API key", async (rl) => {
		process.stdout.write("  " + col("gray", "Create one at " + C.CREDENTIALS_URL + " (asset:write).") + "\n\n");
		const key = await askApiKey(rl);
		if (!key) return flash("Cancelled. API key unchanged.", "warn");
		runtime.updateConfig({ apiKey: key });
		flash("✓ API key updated.", "ok");
	});
}

function changeCreator() {
	return lineSession("Change where icons upload", async (rl) => {
		const cr = await askCreator(rl);
		if (!cr) return flash("Cancelled. Creator unchanged.", "warn");
		runtime.updateConfig(cr);
		flash("✓ Now uploading to " + creatorPhrase(runtime.cfg) + ".", "ok");
	});
}

function setupUploading() {
	return lineSession("Set up uploading to Roblox", async (rl) => {
		process.stdout.write("  1. Create an Open Cloud API key: " + col("cyan", C.CREDENTIALS_URL) + "\n");
		process.stdout.write("     " + col("gray", "Add the \"Assets\" API, tick asset:write, set IP to 0.0.0.0/0.") + "\n\n");
		const key = await askApiKey(rl);
		if (!key) return flash("Cancelled. Still saving PNGs only.", "warn");
		process.stdout.write("\n  2. Where should icons be uploaded?\n");
		const cr = await askCreator(rl);
		if (!cr) return flash("Cancelled. Still saving PNGs only.", "warn");
		runtime.updateConfig(Object.assign({ apiKey: key }, cr));
		flash("✓ Uploading is on. Sending to " + creatorPhrase(runtime.cfg) + ".", "ok");
	});
}

async function changeSaveFolder() {
	ui.mode = "busy";
	flash("Opening a folder chooser… (a window should appear)", "info");
	const res = await files.pickFolderNative(runtime.saveDir(), "Choose where PixelForge saves PNGs");
	ui.mode = "menu";
	if (res.path) return applySaveDir(res.path);
	if (res.unavailable) {
		return lineSession("Change save folder", async (rl) => {
			process.stdout.write("  " + col("gray", "Current: " + runtime.saveDir()) + "\n\n");
			const v = await ask(rl, "  New folder (absolute path, or Enter to cancel): ");
			if (!v) return flash("Cancelled. Save folder unchanged.", "warn");
			const dir = v.replace(/^~(?=$|[\/\\])/, os.homedir());
			if (!path.isAbsolute(dir)) return flash("Please enter an absolute path.", "warn");
			applySaveDir(dir);
		});
	}
	flash("Cancelled. Save folder unchanged.", "warn");
}

function applySaveDir(dir) {
	dir = dir.replace(/[\/\\]+$/, "") || dir;
	runtime.updateConfig({ saveDir: dir });
	flash("✓ Saving PNGs to " + dir, "ok");
}

// ---------- input ----------

const KEYS = [
	[/^\x1b\[<(\d+);(\d+);(\d+)([Mm])/, (m) => onMouse(Number(m[1]), Number(m[2]), Number(m[3]), m[4] === "m")],
	[/^\x1b(?:\[|O)A/, () => moveSelection(-1)],
	[/^\x1b(?:\[|O)B/, () => moveSelection(1)],
	[/^\x1b(?:\[|O)C/, () => stepTab(1)],
	[/^\x1b(?:\[|O)D/, () => stepTab(-1)],
	[/^\x1b\[Z/, () => stepTab(-1)],
	[/^\x1b\[[0-9;]*[A-Za-z~]/, () => {}], // other keys: ignore
	[/^\x1b$/, () => { if (ui.current && ui.current.modal && ui.current.modal.closable) closeModal(); }],
];

function onMouse(button, x, y, release) {
	if (button & 32) return onHover(x, y);
	if (release) return;
	if (button === 64) return moveSelection(-1); // wheel
	if (button === 65) return moveSelection(1);
	if ((button & 3) !== 0) return; // left button only
	const hit = ui.regions.find((r) => r.row === y && x >= r.x1 && x <= r.x2);
	if (hit) hit.run();
}

// Repaint only when the pointer crosses onto a different row/button, not on
// every cell it moves through.
function onHover(x, y) {
	if (ui.mode !== "menu") return;
	const hit = ui.regions.find((r) => r.row === y && x >= r.x1 && x <= r.x2);
	const key = hit ? hit.row + ":" + hit.x1 : null;
	const was = ui.hover ? ui.hover.key : null;
	ui.hover = { x, y, key };
	if (key !== was) scheduleRender();
}

function onData(data) {
	if (ui.mode === "prompt") return;
	let s = String(data);
	// Typing takes over from the mouse: drop the hover so its bar and hint
	// don't sit on top of the keyboard selection.
	if (ui.hover && !s.startsWith("\x1b[<")) {
		ui.hover = null;
		scheduleRender();
	}
	while (s.length) {
		let consumed = 0;
		for (const [re, handler] of KEYS) {
			const m = re.exec(s);
			if (m) {
				handler(m);
				consumed = m[0].length;
				break;
			}
		}
		if (!consumed) {
			const ch = s[0];
			consumed = 1;
			const inModal = ui.current && ui.current.modal;
			if (ch === "\x03") return quit();
			if (ui.mode !== "menu") continue;
			if (ch === "\r" || ch === "\n" || ch === " ") activateSelected();
			else if (ch === "\t") stepTab(1);
			else if (ch === "k") moveSelection(-1);
			else if (ch === "j") moveSelection(1);
			else if (ch === "q") {
				if (!inModal) return quit();
				if (inModal.closable) closeModal();
			}
		}
		s = s.slice(consumed);
	}
}

function restoreTerminal() {
	try { process.stdin.setRawMode(false); } catch (_) {}
	setMouse(false);
	process.stdout.write("\x1b[?25h" + SGR.reset + "\x1b[?1049l");
}

function quit() {
	if (runtime.interactive) restoreTerminal();
	console.log("\n  " + col("orange", "PixelForge Uploader closed.") + " See you next time.\n");
	if (ui.server) { try { ui.server.close(); } catch (_) {} }
	process.exit(0);
}

// ---------- first-run setup ----------

async function runSetup() {
	const W = size().W;
	process.stdout.write("\x1b[H\x1b[2J\n  " + col("orange", "◆ ") + bold("Welcome to the PixelForge Uploader") + "\n");
	process.stdout.write("  " + col("gray", "─".repeat(W)) + "\n\n");
	for (const l of wrap("This small app takes the icons you capture in Studio and saves them as PNG files on your computer or uploads them to Roblox. It also lets AI tools (Claude Code, Cursor, Codex) use PixelForge for you.", W)) process.stdout.write("  " + l + "\n");
	process.stdout.write("\n  " + col("gray", "Saving works right away. Uploading needs a free Open Cloud key.") + "\n\n");
	const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
	try {
		const want = (await ask(rl, "  Set up uploading to Roblox now? You can skip and just save PNGs. [Y/n]: ")).toLowerCase();
		if (want === "n" || want === "no") return {};
		process.stdout.write("\n  " + bold("1.") + " Create an Open Cloud API key here:\n");
		process.stdout.write("     " + col("cyan", link(C.CREDENTIALS_URL)) + "\n");
		process.stdout.write("     " + col("gray", "Add the \"Assets\" API, tick asset:write, set IP to 0.0.0.0/0.") + "\n\n");
		const key = await askApiKey(rl);
		if (!key) return {};
		process.stdout.write("\n  " + bold("2.") + " Where should your icons be uploaded?\n");
		let cr = null;
		while (!cr) cr = await askCreator(rl);
		return Object.assign({ apiKey: key }, cr);
	} finally {
		rl.close();
	}
}

// ---------- entry ----------

async function run(opts) {
	opts = opts || {};
	runtime.interactive = !!(process.stdin.isTTY && process.stdout.isTTY);
	runtime.cfg = opts.reconfigure ? null : runtime.loadConfig();
	if (!runtime.cfg) {
		if (runtime.interactive) {
			runtime.saveConfig(Object.assign(runtime.loadConfig() || {}, await runSetup()));
		} else {
			console.log("Uploading isn't set up (no API key): running in save-only mode.");
			console.log("To enable uploading, run this in a terminal, or set PIXELFORGE_API_KEY and PIXELFORGE_CREATOR_ID.");
			runtime.cfg = {};
		}
	}
	try {
		ui.server = await listen();
	} catch (err) {
		if (err && err.code === "EADDRINUSE") {
			const info = await client.ping();
			console.error("\n  " + (info
				? (info.mode === "headless"
					? "PixelForge is already running in the background (your AI tool started it), so Studio and agents are connected."
					: "The PixelForge Uploader is already running in another window.")
				: "Port " + C.PORT + " is already in use by another program.") + "\n");
		} else {
			console.error("\n  Server error:", err);
		}
		process.exit(1);
	}
	process.on("SIGINT", quit);
	process.on("SIGTERM", quit);
	if (!runtime.interactive) {
		console.log("PixelForge Uploader running on http://localhost:" + C.PORT);
		console.log(runtime.canUpload()
			? "Uploading to " + creatorPhrase(runtime.cfg) + ". Leave this window open."
			: "Save-only mode (uploading not set up). Saving PNGs to " + runtime.saveDir() + ". Leave this window open.");
		return;
	}
	ui.mouse = !process.env.PIXELFORGE_NO_MOUSE && !(runtime.cfg.tui && runtime.cfg.tui.mouse === false);
	process.stdout.write("\x1b[?1049h\x1b[2J");
	if (ui.mouse) setMouse(true);
	process.on("exit", () => { try { setMouse(false); process.stdout.write("\x1b[?25h\x1b[?1049l"); } catch (_) {} });
	try { process.stdin.setRawMode(true); } catch (_) {}
	process.stdin.setEncoding("utf8");
	process.stdin.resume();
	process.stdin.on("data", onData);
	process.stdout.on("resize", () => { process.stdout.write("\x1b[2J"); scheduleRender(); });
	runtime.on("change", scheduleRender);
	runtime.on("approval", () => process.stdout.write("\x07"));
	// Keep "x min ago" labels fresh.
	setInterval(scheduleRender, 15000).unref();
	render();
}

module.exports = { run, layoutBlocks, actionRow, layoutModal };
