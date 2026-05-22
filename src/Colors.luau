-- Color utilities: hex parsing/formatting and a small preset palette used by
-- the swatch cycle in color rows. Pure module, no plugin state.

local Colors = {}

Colors.PRESETS = {
	Color3.fromRGB(255, 0, 255),  -- magenta
	Color3.fromRGB(0, 255, 0),    -- green
	Color3.fromRGB(0, 255, 255),  -- cyan
	Color3.fromRGB(255, 255, 0),  -- yellow
	Color3.fromRGB(255, 0, 0),    -- red
	Color3.fromRGB(0, 0, 255),    -- blue
	Color3.fromRGB(255, 255, 255),-- white
	Color3.fromRGB(0, 0, 0),      -- black
}

function Colors.parseHex(s: string): Color3?
	s = s:gsub("[#%s]", "")
	if #s == 3 then
		-- "#FA0" → "FFAA00"
		s = s:sub(1, 1):rep(2) .. s:sub(2, 2):rep(2) .. s:sub(3, 3):rep(2)
	end
	if #s ~= 6 then return nil end
	local r = tonumber(s:sub(1, 2), 16)
	local g = tonumber(s:sub(3, 4), 16)
	local b = tonumber(s:sub(5, 6), 16)
	if not r or not g or not b then return nil end
	return Color3.fromRGB(r, g, b)
end

function Colors.toHex(c: Color3): string
	return string.format("#%02X%02X%02X",
		math.floor(c.R * 255 + 0.5),
		math.floor(c.G * 255 + 0.5),
		math.floor(c.B * 255 + 0.5))
end

return Colors
