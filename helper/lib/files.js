"use strict";
// Everything that touches the user's disk: safe names, collision-free paths,
// and the OS folder chooser / file browser.

const fs = require("fs");
const path = require("path");
const cp = require("child_process");

const RESERVED = /^(con|prn|aux|nul|com\d|lpt\d)$/i;

function cleanSegment(name) {
	let s = String(name).replace(/[\/\\:*?"<>|\x00-\x1f]/g, "").replace(/^\.+/, "").replace(/[. ]+$/, "").trim();
	// Keep well under the 255-byte filename limit (room for " (12).png").
	if (s.length > 120) s = Array.from(s).slice(0, 120).join("").replace(/[. ]+$/, "").trim();
	// Windows refuses device names like CON.png / NUL.png.
	if (RESERVED.test(s)) s = "_" + s;
	return s;
}

// An icon name as a single safe filename segment: /save can never escape
// the save folder.
function safeFileName(name) {
	return cleanSegment(String(name || "Icon").trim()) || "Icon";
}

// Optional single subfolder segment ("" when unusable: save to the root).
function safeSubdir(name) {
	return name ? cleanSegment(name) : "";
}

// First free "<base>.png", then "<base> (2).png", ... so saves never overwrite.
function uniquePngPath(dir, base) {
	let p = path.join(dir, base + ".png");
	for (let i = 2; fs.existsSync(p); i++) p = path.join(dir, base + " (" + i + ").png");
	return p;
}

// Open a folder in Finder / Explorer / the desktop file browser.
function openFolder(dir) {
	return new Promise((resolve, reject) => {
		try {
			fs.mkdirSync(dir, { recursive: true });
			const cmd = process.platform === "darwin" ? "open" : process.platform === "win32" ? "explorer" : "xdg-open";
			const child = cp.spawn(cmd, [dir], { detached: true, stdio: "ignore" });
			child.once("spawn", () => resolve());
			child.on("error", reject);
			child.unref();
		} catch (err) {
			reject(err);
		}
	});
}

// The OS native folder chooser. Resolves { path } on pick, { cancelled } if
// closed, or { unavailable } where the platform has none (then type a path).
function pickFolderNative(current, prompt) {
	return new Promise((resolve) => {
		let cmd, args;
		if (process.platform === "darwin") {
			const def = fs.existsSync(current) ? ' default location (POSIX file "' + current.replace(/"/g, '\\"') + '")' : "";
			cmd = "osascript";
			args = ["-e", 'POSIX path of (choose folder with prompt "' + prompt + '"' + def + ")"];
		} else if (process.platform === "win32") {
			// Shell.Application COM picker: works without WinForms/STA quirks.
			cmd = "powershell";
			args = ["-NoProfile", "-Command",
				"$s=New-Object -ComObject Shell.Application; $f=$s.BrowseForFolder(0,'" + prompt + "',0); if($f -ne $null){[Console]::Out.Write($f.Self.Path)}"];
		} else {
			cmd = "zenity";
			args = ["--file-selection", "--directory", "--title=" + prompt];
		}
		let out = "";
		let child;
		try {
			child = cp.spawn(cmd, args);
		} catch (_) {
			return resolve({ unavailable: true });
		}
		child.on("error", () => resolve({ unavailable: true }));
		if (child.stdout) child.stdout.on("data", (d) => (out += d));
		child.on("close", () => {
			const picked = out.trim();
			resolve(picked ? { path: picked.replace(/[\/\\]+$/, "") || picked } : { cancelled: true });
		});
	});
}

module.exports = { safeFileName, safeSubdir, uniquePngPath, openFolder, pickFolderNative };
