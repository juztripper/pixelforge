#!/usr/bin/env node
// Generates testlab/testlab.project.json: the "PixelForge Test Lab" place with
// one station per feature that needs manual Studio testing (see TestPlan.lua).
// Rebuild after editing:
//   node testlab/build-testlab.js && rojo build testlab/testlab.project.json -o PixelForge-TestLab.rbxlx
// Zero dependencies on purpose (same rule as helper/).
"use strict";

const fs = require("fs");
const path = require("path");

// ---------- tiny instance DSL ----------

const deg = (d) => (d * Math.PI) / 180;
// Rotation matrix rows for Roblox's CFrame.Angles(x, y, z) (R = Rx * Ry * Rz).
function orientation(rx = 0, ry = 0, rz = 0) {
	const [a, b, c] = [deg(rx), deg(ry), deg(rz)];
	const [ca, sa, cb, sb, cc, sc] = [Math.cos(a), Math.sin(a), Math.cos(b), Math.sin(b), Math.cos(c), Math.sin(c)];
	const round = (v) => Math.round(v * 1e6) / 1e6;
	return [
		[cb * cc, -cb * sc, sb],
		[ca * sc + sa * sb * cc, ca * cc - sa * sb * sc, -sa * cb],
		[sa * sc - ca * sb * cc, sa * cc + ca * sb * sc, ca * cb],
	].map((row) => row.map(round));
}
const cframe = (pos, rot = [0, 0, 0]) => ({ CFrame: { position: pos, orientation: orientation(...rot) } });
const udim2 = (sx, ox, sy, oy) => ({ UDim2: [[sx, ox], [sy, oy]] });
const rgb = (r, g, b) => [r / 255, g / 255, b / 255];

function inst(className, properties, children) {
	const node = { $className: className };
	if (properties && Object.keys(properties).length) node.$properties = properties;
	Object.assign(node, children || {});
	return node;
}

function part(pos, size, color, opts = {}) {
	return inst(opts.className || "Part", {
		Anchored: true,
		Size: size,
		CFrame: cframe(pos, opts.rot),
		Color: color,
		Material: opts.material || "SmoothPlastic",
		...(opts.shape ? { Shape: opts.shape } : {}),
		...(opts.transparency ? { Transparency: opts.transparency } : {}),
		...(opts.extra || {}),
	}, opts.children);
}

// Model from a { name: part } map; offsets are relative to `origin`.
function model(origin, parts, extraChildren) {
	const children = {};
	for (const [name, p] of Object.entries(parts)) {
		const props = p.$properties;
		const pos = props.CFrame.CFrame.position;
		props.CFrame.CFrame.position = [pos[0] + origin[0], pos[1] + origin[1], pos[2] + origin[2]];
		children[name] = p;
	}
	return inst("Model", {}, { ...children, ...(extraChildren || {}) });
}

// A sign beside each station (outside the model, so captures also prove that
// other geometry and SurfaceGuis are hidden).
function sign(pos, title, body) {
	return part(pos, [10, 6, 0.4], rgb(30, 32, 40), {
		rot: [0, 180, 0],
		children: {
			Text: inst("SurfaceGui", { Face: "Front", PixelsPerStud: 50, SizingMode: "PixelsPerStud" }, {
				Title: inst("TextLabel", {
					Size: udim2(1, 0, 0.32, 0), BackgroundTransparency: 1, Text: title,
					TextScaled: true, TextColor3: rgb(255, 210, 90),
				}),
				Body: inst("TextLabel", {
					Position: udim2(0, 0, 0.34, 0), Size: udim2(1, 0, 0.66, 0), BackgroundTransparency: 1, Text: body,
					TextScaled: true, TextWrapped: true, TextColor3: rgb(235, 235, 240),
				}),
			}),
		},
	});
}

// ---------- stations ----------

const WHITE = rgb(245, 245, 245);
const DARK = rgb(35, 37, 48);
const workspace = {};
const STATION_GAP = 40;
const stationX = (i) => (i - 1) * STATION_GAP;
const ground = 0.5; // top of the baseplate

workspace.Baseplate = part([60, -0.5, 0], [400, 1, 200], rgb(91, 154, 76), { material: "Grass" });

// 1 · Bright white model under Bloom (halo report, E-DAWG / X user).
{
	const x = stationX(1);
	workspace["1_WhiteBike_Bloom"] = model([x, ground, 0], {
		Frame: part([0, 3, 0], [6, 1.2, 1.2], WHITE, { rot: [0, 0, 12] }),
		Tank: part([0.8, 4, 0], [2.4, 1.4, 1.6], WHITE),
		Seat: part([-1.8, 4.2, 0], [2.6, 0.5, 1.2], rgb(40, 40, 40)),
		FrontWheel: part([3.2, 1.6, 0], [0.6, 3.2, 3.2], rgb(25, 25, 25), { shape: "Cylinder", rot: [0, 90, 0] }),
		RearWheel: part([-3, 1.6, 0], [0.6, 3.2, 3.2], rgb(25, 25, 25), { shape: "Cylinder", rot: [0, 90, 0] }),
		Fork: part([2.6, 3.4, 0], [0.4, 3.4, 0.4], rgb(200, 200, 205), { material: "Metal", rot: [0, 0, -20] }),
		Decal: part([0.8, 4, 0.81], [1.8, 1, 0.05], rgb(255, 215, 0), { material: "Neon" }),
	})
	workspace["1_Sign"] = sign([x, 4, -8], "1 · Bloom halo", "Capture with Keep glow & bloom OFF: no white halo. Then ON: soft glow only near the bike.");
}

// 2 · Neon pet (outline traced the glow, Zyno).
{
	const x = stationX(2);
	const orange = rgb(255, 120, 20);
	workspace["2_NeonPet"] = model([x, ground, 0], {
		Body: part([0, 3, 0], [4, 3.6, 2.4], DARK, { material: "SmoothPlastic" }),
		Head: part([0, 5.6, 0], [3, 2.4, 2.2], DARK),
		Spike1: part([-1, 7.2, 0], [0.5, 1.6, 0.5], orange, { material: "Neon", rot: [0, 0, 20] }),
		Spike2: part([1, 7.2, 0], [0.5, 1.6, 0.5], orange, { material: "Neon", rot: [0, 0, -20] }),
		Stripe: part([0, 3, 1.25], [3.4, 0.4, 0.1], rgb(255, 200, 40), { material: "Neon" }),
		Eye1: part([-0.6, 5.8, 1.12], [0.5, 0.5, 0.1], rgb(255, 60, 30), { material: "Neon" }),
		Eye2: part([0.6, 5.8, 1.12], [0.5, 0.5, 0.1], rgb(255, 60, 30), { material: "Neon" }),
		Tail: part([0, 2.4, -1.8], [0.5, 0.5, 2], orange, { material: "Neon", rot: [30, 0, 0] }),
	})
	workspace["2_Sign"] = sign([x, 4, -8], "2 · Neon outline", "Add Outline. OFF: crisp edge, outline hugs the body. ON: glow shows, outline still hugs.");
}

// 3 · Matte cardboard box (background grain, Alex).
{
	const x = stationX(3);
	workspace["3_CardboardBox"] = model([x, ground, 0], {
		Box: part([0, 2, 0], [4, 4, 4], rgb(204, 160, 120), { material: "Cardboard" }),
		Tape: part([0, 2, 0], [4.05, 4.05, 0.8], rgb(150, 110, 90), { material: "Fabric" }),
	})
	workspace["3_Sign"] = sign([x, 4, -8], "3 · Grain", "Capture and view on the Dark backdrop: background must be fully clean.");
}

// 4 · Irregular rifle for Silhouette Fit at roll.
{
	const x = stationX(4);
	const body = rgb(170, 180, 200);
	workspace["4_Rifle_SilhouetteFit"] = model([x, ground + 4, 0], {
		Barrel: part([4, 0.4, 0], [5, 0.6, 0.6], rgb(50, 55, 70), { shape: "Cylinder", rot: [0, 0, 0] }),
		Body: part([0, 0, 0], [5, 1.4, 1], body),
		Scope: part([0.4, 1.2, 0], [2.2, 0.7, 0.7], rgb(40, 45, 60), { shape: "Cylinder" }),
		Grip: part([-1, -1.4, 0], [0.9, 2, 0.8], body, { rot: [0, 0, -15] }),
		Magazine: part([0.8, -1.3, 0], [0.8, 1.8, 0.7], rgb(60, 65, 80)),
		Stock: part([-3.4, -0.2, 0], [2.2, 1.2, 0.8], body),
		Core: part([1.2, 0.3, 0.52], [0.7, 0.7, 0.1], rgb(120, 220, 255), { material: "Neon" }),
	})
	workspace["4_Sign"] = sign([x, 4, -8], "4 · Silhouette Fit", "Auto Fit ON, Roll 30–40°. Icon must be centred & tight; viewport snaps to match.");
}

// 5 · Particles + fire (Keep glow, particle modes).
{
	const x = stationX(5);
	workspace["5_Torch_VFX"] = model([x, ground, 0], {
		Stick: part([0, 2.5, 0], [0.6, 5, 0.6], rgb(110, 70, 40), { material: "Wood" }),
		Head: part([0, 5.3, 0], [1.2, 1, 1.2], rgb(255, 140, 30), {
			material: "Neon",
			children: {
				Fire: inst("Fire", { Heat: 6, Size: 4 }),
				Sparks: inst("ParticleEmitter", { Rate: 20, Lifetime: { NumberRange: [0.6, 1.2] }, Speed: { NumberRange: [2, 4] } }),
			},
		}),
	})
	workspace["5_Sign"] = sign([x, 4, -8], "5 · VFX", "Try Particles: As authored / Hidden. Keep glow ON keeps the soft glow.");
}

// 6 · Batch queue: 12 varied items (select the folder, open Batch Export).
{
	const x0 = stationX(6);
	const items = {};
	const colors = [[220, 60, 60], [60, 160, 255], [255, 200, 40], [140, 90, 220], [60, 200, 120], [255, 130, 40]];
	const kinds = ["Crate", "Gem", "Potion", "Sword", "Shield", "Coin", "Mushroom", "Key", "Heart", "Star", "Bomb", "Crown"];
	kinds.forEach((kind, i) => {
		const c = rgb(...colors[i % colors.length]);
		const ox = x0 + (i % 4) * 8;
		const oz = Math.floor(i / 4) * 8 - 8;
		const at = [ox, ground, oz];
		let parts;
		switch (kind) {
			case "Crate": parts = { Box: part([0, 1.5, 0], [3, 3, 3], rgb(150, 100, 55), { material: "WoodPlanks" }) }; break;
			case "Gem": parts = { Gem: part([0, 2, 0], [2, 2, 2], c, { material: "Glass", rot: [45, 0, 45], transparency: 0.2 }) }; break;
			case "Potion": parts = { Flask: part([0, 1.4, 0], [2.4, 2.4, 2.4], c, { shape: "Ball", material: "Glass", transparency: 0.25 }), Neck: part([0, 3, 0], [0.7, 1.2, 0.7], WHITE) }; break;
			case "Sword": parts = { Blade: part([0, 3, 0], [0.4, 4, 0.15], rgb(220, 225, 235), { material: "Metal" }), Guard: part([0, 1, 0], [1.8, 0.3, 0.3], c), Hilt: part([0, 0.4, 0], [0.3, 1, 0.3], rgb(80, 50, 30)) }; break;
			case "Shield": parts = { Plate: part([0, 2, 0], [0.4, 3.4, 3.4], c, { shape: "Cylinder", rot: [0, 90, 0] }), Boss: part([0, 2, 0.3], [1, 1, 1], rgb(230, 200, 80), { shape: "Ball", material: "Metal" }) }; break;
			case "Coin": parts = { Coin: part([0, 1.6, 0], [0.4, 3, 3], rgb(255, 200, 40), { shape: "Cylinder", material: "Foil", rot: [0, 90, 0] }) }; break;
			case "Mushroom": parts = { Stem: part([0, 0.9, 0], [1, 1.8, 1], WHITE), Cap: part([0, 2.2, 0], [2.8, 1.4, 2.8], c, { shape: "Ball" }) }; break;
			case "Key": parts = { Ring: part([0, 3, 0], [0.4, 1.6, 1.6], rgb(230, 190, 60), { shape: "Cylinder", material: "Metal" }), Shaft: part([0, 1.4, 0], [0.3, 2.4, 0.3], rgb(230, 190, 60), { material: "Metal" }), Bit: part([0, 0.5, 0.35], [0.3, 0.5, 0.5], rgb(230, 190, 60), { material: "Metal" }) }; break;
			case "Heart": parts = { Left: part([-0.5, 2, 0], [1.6, 1.6, 1.2], rgb(230, 50, 80), { shape: "Ball" }), Right: part([0.5, 2, 0], [1.6, 1.6, 1.2], rgb(230, 50, 80), { shape: "Ball" }), Tip: part([0, 1.2, 0], [1.4, 1.4, 1], rgb(230, 50, 80), { rot: [0, 0, 45] }) }; break;
			case "Star": parts = { A: part([0, 2, 0], [3, 0.8, 0.6], c, { material: "Neon" }), B: part([0, 2, 0], [3, 0.8, 0.6], c, { material: "Neon", rot: [0, 0, 60] }), C: part([0, 2, 0], [3, 0.8, 0.6], c, { material: "Neon", rot: [0, 0, -60] }) }; break;
			case "Bomb": parts = { Body: part([0, 1.5, 0], [2.6, 2.6, 2.6], rgb(30, 30, 35), { shape: "Ball" }), Fuse: part([0, 3, 0], [0.25, 0.8, 0.25], rgb(255, 160, 40), { material: "Neon" }) }; break;
			default: parts = { Band: part([0, 1, 0], [2.6, 1, 2.6], rgb(240, 200, 60), { shape: "Cylinder", rot: [0, 0, 90], material: "Foil" }), Jewel: part([0, 1.7, 0], [0.6, 0.6, 0.6], c, { material: "Neon" }) };
		}
		items[kind] = model(at, parts);
	});
	workspace["6_BatchQueue"] = inst("Folder", {}, items);
	workspace["6_Sign"] = sign([x0 + 12, 4, -16], "6 · Batch Export", "Select the 6_BatchQueue folder, open Batch Export, preset with Auto Fit + Outline.");
}

// 7 · Edge cases: a very long name (batch chunk must not fail), a tiny part.
{
	const x = stationX(8);
	workspace["7_EdgeCases"] = inst("Folder", {}, {
		["Legendary_Sword_" + "of_the_Ancient_Kingdom_".repeat(10)]: model([x, ground, 0], {
			Blade: part([0, 3, 0], [0.4, 4, 0.15], rgb(150, 220, 255), { material: "Neon" }),
			Hilt: part([0, 0.6, 0], [0.4, 1.4, 0.4], rgb(80, 50, 30)),
		}),
		TinyGem: model([x + 6, ground, 0], { Gem: part([0, 0.3, 0], [0.4, 0.4, 0.4], rgb(255, 80, 200), { material: "Neon", rot: [45, 0, 45] }) }),
	});
	workspace["7_Sign"] = sign([x + 3, 4, -8], "7 · Edge cases", "Batch these two: the very long name must still export; the tiny gem must stay sharp.");
}

// ---------- lighting: the conditions that triggered the reports ----------

const lighting = inst("Lighting", {
	Technology: "Future",
	Brightness: 3,
	ClockTime: 14.5,
	GlobalShadows: true,
	ExposureCompensation: 0.2,
}, {
	Bloom: inst("BloomEffect", { Intensity: 1.2, Size: 28, Threshold: 0.85 }),
	SunRays: inst("SunRaysEffect", { Intensity: 0.06, Spread: 0.6 }),
	ColorCorrection: inst("ColorCorrectionEffect", { Saturation: 0.1, Contrast: 0.05 }),
	Atmosphere: inst("Atmosphere", { Density: 0.3, Haze: 1, Glare: 0.2 }),
});

// ---------- StarterGui: a hotbar + a shop grid for "Preview in my UI" ----------

const PLACEHOLDER = "rbxassetid://109100465125508"; // the PixelForge toolbar icon: obvious when restored

function slot(index) {
	return inst("Frame", {
		Size: udim2(0, 72, 0, 72), BackgroundColor3: rgb(28, 30, 38), LayoutOrder: index,
	}, {
		Corner: inst("UICorner", { CornerRadius: { UDim: [0, 10] } }),
		Stroke: inst("UIStroke", { Color: rgb(255, 200, 60), Thickness: 2 }),
		Icon: inst("ImageLabel", {
			AnchorPoint: [0.5, 0.5], Position: udim2(0.5, 0, 0.5, 0), Size: udim2(0.8, 0, 0.8, 0),
			BackgroundTransparency: 1, Image: PLACEHOLDER, ScaleType: "Fit",
		}),
		Key: inst("TextLabel", {
			Position: udim2(0, 4, 0, 2), Size: udim2(0, 16, 0, 16), BackgroundTransparency: 1,
			Text: String(index), TextColor3: rgb(255, 255, 255), TextScaled: true, ZIndex: 3,
		}),
	});
}

function card(index) {
	return inst("Frame", {
		BackgroundColor3: rgb(40, 44, 58), LayoutOrder: index,
	}, {
		Corner: inst("UICorner", { CornerRadius: { UDim: [0, 8] } }),
		// A background image sibling: binding the whole grid must pick ItemIcon.
		CardBackground: inst("ImageLabel", {
			Size: udim2(1, 0, 1, 0), BackgroundTransparency: 1, Image: PLACEHOLDER, ImageTransparency: 0.85,
		}),
		ItemIcon: inst("ImageLabel", {
			AnchorPoint: [0.5, 0], Position: udim2(0.5, 0, 0, 8), Size: udim2(0, 64, 0, 64),
			BackgroundTransparency: 1, Image: PLACEHOLDER, ScaleType: "Fit", ZIndex: 2,
		}),
		Price: inst("TextLabel", {
			Position: udim2(0, 0, 1, -24), Size: udim2(1, 0, 0, 20), BackgroundTransparency: 1,
			Text: (index * 25) + " coins", TextColor3: rgb(255, 210, 90), TextScaled: true, ZIndex: 2,
		}),
	});
}

const hotbarSlots = { Layout: inst("UIListLayout", { FillDirection: "Horizontal", Padding: { UDim: [0, 8] }, SortOrder: "LayoutOrder", HorizontalAlignment: "Center" }) };
for (let i = 1; i <= 5; i++) hotbarSlots["Slot" + i] = slot(i);

const shopCards = {
	Grid: inst("UIGridLayout", { CellSize: udim2(0, 90, 0, 110), CellPadding: udim2(0, 8, 0, 8), SortOrder: "LayoutOrder" }),
	Padding: inst("UIPadding", { PaddingLeft: { UDim: [0, 8] }, PaddingTop: { UDim: [0, 8] } }),
};
for (let i = 1; i <= 12; i++) shopCards["Card" + String(i).padStart(2, "0")] = card(i);

const starterGui = inst("StarterGui", {}, {
	GameHUD: inst("ScreenGui", { ResetOnSpawn: false, ZIndexBehavior: "Sibling" }, {
		Hotbar: inst("Frame", {
			AnchorPoint: [0.5, 1], Position: udim2(0.5, 0, 1, -16), Size: udim2(0, 400, 0, 72), BackgroundTransparency: 1,
		}, hotbarSlots),
		Shop: inst("Frame", {
			AnchorPoint: [1, 0.5], Position: udim2(1, -16, 0.5, 0), Size: udim2(0, 412, 0, 420),
			BackgroundColor3: rgb(22, 24, 32), BackgroundTransparency: 0.1,
		}, {
			Corner: inst("UICorner", { CornerRadius: { UDim: [0, 12] } }),
			Title: inst("TextLabel", {
				Size: udim2(1, 0, 0, 36), BackgroundTransparency: 1, Text: "SHOP", TextScaled: true, TextColor3: rgb(255, 255, 255),
			}),
			Items: inst("ScrollingFrame", {
				Position: udim2(0, 0, 0, 40), Size: udim2(1, 0, 1, -40), BackgroundTransparency: 1,
				CanvasSize: udim2(0, 0, 0, 0), AutomaticCanvasSize: "Y", ScrollBarThickness: 6,
			}, shopCards),
		}),
	}),
});

// ---------- assemble ----------

const project = {
	name: "PixelForge Test Lab",
	tree: inst("DataModel", {}, {
		Workspace: inst("Workspace", {}, workspace),
		Lighting: lighting,
		StarterGui: starterGui,
		ServerStorage: inst("ServerStorage", {}, {
			// The whole manual test plan, readable inside Studio.
			README_TestPlan: { $path: "TestPlan.lua" },
		}),
	}),
};

const out = path.join(__dirname, "testlab.project.json");
fs.writeFileSync(out, JSON.stringify(project, null, "\t") + "\n");
console.log("Wrote " + out);
