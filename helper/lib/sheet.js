"use strict";
// Contact sheets for agents: several icon thumbnails composed into one
// labelled grid PNG, so a vision model compares a dozen variants in a single
// look (and a single image's worth of tokens). Transparent icons sit on a
// checker so their alpha is visible; labels use a built-in 5x7 bitmap font
// (zero dependencies, nothing to rasterize).

const { encodePng } = require("./png");

// 5x7 glyphs, one 5-bit row per entry (MSB = leftmost pixel).
const FONT = {
	"0": [14, 17, 19, 21, 25, 17, 14], "1": [4, 12, 4, 4, 4, 4, 14], "2": [14, 17, 1, 2, 4, 8, 31],
	"3": [31, 2, 4, 2, 1, 17, 14], "4": [2, 6, 10, 18, 31, 2, 2], "5": [31, 16, 30, 1, 1, 17, 14],
	"6": [6, 8, 16, 30, 17, 17, 14], "7": [31, 1, 2, 4, 8, 8, 8], "8": [14, 17, 17, 14, 17, 17, 14],
	"9": [14, 17, 17, 15, 1, 2, 12],
	A: [14, 17, 17, 31, 17, 17, 17], B: [30, 17, 17, 30, 17, 17, 30], C: [14, 17, 16, 16, 16, 17, 14],
	D: [28, 18, 17, 17, 17, 18, 28], E: [31, 16, 16, 30, 16, 16, 31], F: [31, 16, 16, 30, 16, 16, 16],
	G: [14, 17, 16, 23, 17, 17, 15], H: [17, 17, 17, 31, 17, 17, 17], I: [14, 4, 4, 4, 4, 4, 14],
	J: [7, 2, 2, 2, 2, 18, 12], K: [17, 18, 20, 24, 20, 18, 17], L: [16, 16, 16, 16, 16, 16, 31],
	M: [17, 27, 21, 21, 17, 17, 17], N: [17, 17, 25, 21, 19, 17, 17], O: [14, 17, 17, 17, 17, 17, 14],
	P: [30, 17, 17, 30, 16, 16, 16], Q: [14, 17, 17, 17, 21, 18, 13], R: [30, 17, 17, 30, 20, 18, 17],
	S: [15, 16, 16, 14, 1, 1, 30], T: [31, 4, 4, 4, 4, 4, 4], U: [17, 17, 17, 17, 17, 17, 14],
	V: [17, 17, 17, 17, 17, 10, 4], W: [17, 17, 17, 21, 21, 21, 10], X: [17, 17, 10, 4, 10, 17, 17],
	Y: [17, 17, 17, 10, 4, 4, 4], Z: [31, 1, 2, 4, 8, 16, 31],
	"-": [0, 0, 0, 31, 0, 0, 0], "_": [0, 0, 0, 0, 0, 0, 31], ".": [0, 0, 0, 0, 0, 12, 12],
	":": [0, 12, 12, 0, 12, 12, 0], "#": [10, 10, 31, 10, 31, 10, 10], "/": [0, 1, 2, 4, 8, 16, 0],
	"(": [2, 4, 8, 8, 8, 4, 2], ")": [8, 4, 2, 2, 2, 4, 8], " ": [0, 0, 0, 0, 0, 0, 0],
	"?": [14, 17, 1, 2, 4, 0, 4],
};

const BACKGROUNDS = {
	checker: { a: [204, 204, 204], b: [245, 245, 245] },
	dark: { a: [30, 32, 36], b: [30, 32, 36] },
	light: { a: [240, 240, 240], b: [240, 240, 240] },
};
const SHEET_BG = [24, 25, 28];
const LABEL_FG = [235, 235, 235];
const GAP = 6;
const CHECKER = 8;

function fill(out, outW, x0, y0, w, h, rgb) {
	for (let y = y0; y < y0 + h; y++) {
		let o = (y * outW + x0) * 4;
		for (let x = 0; x < w; x++, o += 4) {
			out[o] = rgb[0]; out[o + 1] = rgb[1]; out[o + 2] = rgb[2]; out[o + 3] = 255;
		}
	}
}

function drawText(out, outW, x0, y0, maxW, text, scale) {
	const advance = 6 * scale;
	const chars = Array.from(String(text).toUpperCase()).slice(0, Math.max(0, Math.floor(maxW / advance)));
	chars.forEach((ch, i) => {
		const rows = FONT[ch] || FONT["?"];
		for (let r = 0; r < 7; r++) {
			for (let c = 0; c < 5; c++) {
				if (!((rows[r] >> (4 - c)) & 1)) continue;
				fill(out, outW, x0 + i * advance + c * scale, y0 + r * scale, scale, scale, LABEL_FG);
			}
		}
	});
}

// Composite one RGBA thumbnail centred in its cell over the cell background.
function drawCell(out, outW, cx, cy, cell, img, bg) {
	for (let y = 0; y < cell; y++) {
		for (let x = 0; x < cell; x++) {
			const odd = ((x / CHECKER) | 0) + ((y / CHECKER) | 0);
			const base = odd % 2 ? bg.a : bg.b;
			const o = ((cy + y) * outW + cx + x) * 4;
			out[o] = base[0]; out[o + 1] = base[1]; out[o + 2] = base[2]; out[o + 3] = 255;
		}
	}
	const ox = cx + ((cell - img.w) >> 1);
	const oy = cy + ((cell - img.h) >> 1);
	for (let y = 0; y < img.h; y++) {
		for (let x = 0; x < img.w; x++) {
			const s = (y * img.w + x) * 4;
			const a = img.rgba[s + 3] / 255;
			if (a === 0) continue;
			const o = ((oy + y) * outW + ox + x) * 4;
			out[o] = img.rgba[s] * a + out[o] * (1 - a);
			out[o + 1] = img.rgba[s + 1] * a + out[o + 1] * (1 - a);
			out[o + 2] = img.rgba[s + 2] * a + out[o + 2] * (1 - a);
		}
	}
}

// images: [{ rgba: Buffer, w, h, label? }]. Returns [{ png, labels }], one
// entry per page of at most `perSheet` images, each at most `maxWidth` wide.
function composeSheets(images, opts) {
	opts = opts || {};
	const bg = BACKGROUNDS[opts.background] || BACKGROUNDS.checker;
	const perSheet = opts.perSheet || 24;
	const maxWidth = opts.maxWidth || 1568;
	const pages = [];
	for (let start = 0; start < images.length; start += perSheet) {
		const page = images.slice(start, start + perSheet);
		const cell = Math.max(...page.map((img) => Math.max(img.w, img.h)));
		const scale = cell >= 160 ? 2 : 1;
		const labelH = page.some((img) => img.label) ? 7 * scale + 8 : 0;
		const fit = Math.max(1, Math.floor((maxWidth - GAP) / (cell + GAP)));
		const cols = Math.min(page.length, fit, Math.ceil(Math.sqrt(page.length * 1.5)));
		const rows = Math.ceil(page.length / cols);
		const outW = GAP + cols * (cell + GAP);
		const outH = GAP + rows * (cell + labelH + GAP);
		const out = Buffer.alloc(outW * outH * 4);
		fill(out, outW, 0, 0, outW, outH, SHEET_BG);
		page.forEach((img, i) => {
			const cx = GAP + (i % cols) * (cell + GAP);
			const cy = GAP + Math.floor(i / cols) * (cell + labelH + GAP);
			drawCell(out, outW, cx, cy, cell, img, bg);
			if (img.label) drawText(out, outW, cx + 2, cy + cell + 4, cell - 4, img.label, scale);
		});
		pages.push({ png: encodePng(out, outW, outH), labels: page.map((img) => img.label || "") });
	}
	return pages;
}

// One image on its own (no grid), still over the chosen background so a
// transparent icon reads correctly.
function composeSingle(img, opts) {
	return composeSheets([Object.assign({}, img, { label: (opts && opts.label) || img.label })], Object.assign({}, opts, { perSheet: 1 }))[0];
}

module.exports = { composeSheets, composeSingle, FONT };
