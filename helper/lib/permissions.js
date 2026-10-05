"use strict";
// What AI agents may do, per category. The user's choice is stored in
// config.json (`agent.permissions`) and enforced by the bridge before any
// command reaches Studio. Studio, the dashboard and the docs all read this list.

const MODES = ["allow", "ask", "block"];

const CATEGORIES = [
	{ id: "look", label: "Look around", detail: "Explorer, presets, library, previews", default: "allow" },
	{ id: "capture", label: "Capture & edit icons", detail: "Moves the camera, captures temporary copies, applies effects", default: "allow" },
	{ id: "save", label: "Save PNGs", detail: "Writes files to your save folder", default: "allow" },
	{ id: "presets", label: "Change presets & workflows", detail: "Saves or deletes your presets, saved views and Capture Workflows", default: "ask" },
	{ id: "library", label: "Organize the Library", detail: "Renames, moves or removes Library entries (uploaded images stay on Roblox)", default: "ask" },
	{ id: "upload", label: "Upload to Roblox", detail: "Creates assets on your account", default: "ask" },
];

const BY_ID = Object.fromEntries(CATEGORIES.map((c) => [c.id, c]));

function defaults() {
	return Object.fromEntries(CATEGORIES.map((c) => [c.id, c.default]));
}

// Untrusted config -> a complete, valid permission map.
function sanitize(raw) {
	const out = defaults();
	if (raw && typeof raw === "object") {
		for (const c of CATEGORIES) {
			if (MODES.includes(raw[c.id])) out[c.id] = raw[c.id];
		}
	}
	return out;
}

// The strictest mode across the categories one request needs. Categories the
// user granted "for this session" count as allowed.
function resolve(permissions, categories, grants) {
	let result = "allow";
	for (const id of categories) {
		let mode = permissions[id] || (BY_ID[id] ? BY_ID[id].default : "ask");
		if (mode === "ask" && grants && grants.has(id)) mode = "allow";
		if (mode === "block") return "block";
		if (mode === "ask") result = "ask";
	}
	return result;
}

function label(id) {
	return BY_ID[id] ? BY_ID[id].label : id;
}

function nextMode(mode) {
	return MODES[(MODES.indexOf(mode) + 1) % MODES.length];
}

module.exports = { MODES, CATEGORIES, defaults, sanitize, resolve, label, nextMode };
