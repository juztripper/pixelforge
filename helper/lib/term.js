"use strict";
// Terminal text helpers for the dashboard: colors that respect NO_COLOR,
// ANSI-aware width, word wrapping, and fitting text to a width without ever
// overflowing a line (a wrapped line would break the click map).

const useColor = !!process.stdout.isTTY && !process.env.NO_COLOR;

const SGR = {
	reset: "\x1b[0m", bold: "\x1b[1m", dim: "\x1b[2m", underline: "\x1b[4m",
	green: "\x1b[32m", red: "\x1b[31m", yellow: "\x1b[33m", cyan: "\x1b[36m",
	gray: "\x1b[90m", orange: "\x1b[38;5;214m", white: "\x1b[97m",
	// The selection bar: dark text on the accent color, unmistakably "this one".
	focus: "\x1b[48;5;214m\x1b[38;5;16m",
	tab: "\x1b[48;5;238m\x1b[97m\x1b[1m",
	// Under the mouse: a quiet bar with its own text color, so it reads on
	// light and dark terminals and never competes with the focus bar.
	hover: "\x1b[48;5;237m\x1b[97m",
};

const paint = (codes, s) => (useColor && codes ? codes + s + SGR.reset : String(s));
const col = (name, s) => paint(SGR[name], s);
const bold = (s) => paint(SGR.bold, s);

const ANSI_RE = /\x1b\[[0-9;?<]*[A-Za-z]|\x1b\]8;;[^\x07]*\x07/g;
const strip = (s) => String(s).replace(ANSI_RE, "");
const visibleLength = (s) => Array.from(strip(s)).length;

const pad = (s, n) => s + " ".repeat(Math.max(0, n - visibleLength(s)));

// Cut a (possibly styled) string to `width` visible characters, ending in "…".
function fit(s, width) {
	s = String(s);
	if (visibleLength(s) <= width) return s;
	let out = "";
	let seen = 0;
	let i = 0;
	while (i < s.length && seen < width - 1) {
		const rest = s.slice(i);
		const m = /^(\x1b\[[0-9;?<]*[A-Za-z]|\x1b\]8;;[^\x07]*\x07)/.exec(rest);
		if (m) {
			out += m[0];
			i += m[0].length;
			continue;
		}
		const ch = String.fromCodePoint(s.codePointAt(i));
		out += ch;
		i += ch.length;
		seen++;
	}
	return out + "…" + (useColor ? SGR.reset : "");
}

// Keep both ends of a long path: "/Users/me/…/PixelForge".
function middle(text, width) {
	const chars = Array.from(String(text));
	if (chars.length <= width) return String(text);
	const head = Math.ceil((width - 1) / 2);
	return chars.slice(0, head).join("") + "…" + chars.slice(chars.length - (width - 1 - head)).join("");
}

// Word-wrap plain text to `width`; words longer than a line are split.
function wrap(text, width) {
	width = Math.max(8, width);
	const lines = [];
	for (const paragraph of String(text).split("\n")) {
		let line = "";
		for (const word of paragraph.split(/ +/)) {
			let w = word;
			while (Array.from(w).length > width) {
				if (line) { lines.push(line); line = ""; }
				lines.push(Array.from(w).slice(0, width).join(""));
				w = Array.from(w).slice(width).join("");
			}
			if (!line) line = w;
			else if (Array.from(line).length + 1 + Array.from(w).length <= width) line += " " + w;
			else { lines.push(line); line = w; }
		}
		lines.push(line);
	}
	return lines;
}

const link = (url, text) => (useColor ? "\x1b]8;;" + url + "\x07" + (text || url) + "\x1b]8;;\x07" : text || url);

module.exports = { useColor, SGR, paint, col, bold, strip, visibleLength, pad, fit, middle, wrap, link };
