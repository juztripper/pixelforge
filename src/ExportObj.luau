--!nocheck
-- Manual "no Uploader" export.
--
-- The only fully in-Studio way to get the captured pixels onto disk: build a
-- flat textured MeshPart from them and drop it in ServerStorage so the user can
-- right-click -> Export Selection -> .obj, which makes Studio bundle the texture
-- as a PNG (the file ending in _diff.png). The plugin itself can't write files,
-- so this is the fallback for users who won't run the local Uploader server.
-- Verified: Export Selection preserves exact colours AND alpha at native size.
--
-- The object lives in ServerStorage/__PIXELFORGE. It is cleared before each
-- export and on session reset / unload so it never lingers (it would otherwise
-- be saved into the user's place).

local AssetService = game:GetService("AssetService")
local ServerStorage = game:GetService("ServerStorage")
local Selection = game:GetService("Selection")

local ExportObj = {}

local FOLDER_NAME = "__PIXELFORGE"

-- Remove any leftover export object. Safe to call when nothing exists.
function ExportObj.clear()
	local f = ServerStorage:FindFirstChild(FOLDER_NAME)
	if f then
		f:Destroy()
	end
end

-- Builds the textured quad, parents it into the folder, and selects it so the
-- user can immediately run Export Selection. Yields (CreateMeshPartAsync) and
-- returns the MeshPart. Raises on failure; the caller pcalls.
function ExportObj.export(rgba: buffer, width: number, height: number, name: string): Instance
	ExportObj.clear()

	local img = AssetService:CreateEditableImage({ Size = Vector2.new(width, height) })
	img:WritePixelsBuffer(Vector2.zero, Vector2.new(width, height), rgba)

	-- Flat quad facing +Z, UVs covering the whole image (top of the quad maps to
	-- v=0). The quad's aspect matches the image so the throwaway 3D preview isn't
	-- squashed; the exported PNG is the texture at native size regardless.
	local hw, hh = 2, 2
	if width >= height then
		hh = 2 * height / width
	else
		hw = 2 * width / height
	end

	local em = AssetService:CreateEditableMesh()
	local p0 = em:AddVertex(Vector3.new(-hw, -hh, 0))
	local p1 = em:AddVertex(Vector3.new(hw, -hh, 0))
	local p2 = em:AddVertex(Vector3.new(hw, hh, 0))
	local p3 = em:AddVertex(Vector3.new(-hw, hh, 0))
	local uv0 = em:AddUV(Vector2.new(0, 1))
	local uv1 = em:AddUV(Vector2.new(1, 1))
	local uv2 = em:AddUV(Vector2.new(1, 0))
	local uv3 = em:AddUV(Vector2.new(0, 0))
	local nrm = em:AddNormal(Vector3.new(0, 0, 1))
	local f1 = em:AddTriangle(p0, p1, p2)
	em:SetFaceUVs(f1, { uv0, uv1, uv2 })
	em:SetFaceNormals(f1, { nrm, nrm, nrm })
	local f2 = em:AddTriangle(p0, p2, p3)
	em:SetFaceUVs(f2, { uv0, uv2, uv3 })
	em:SetFaceNormals(f2, { nrm, nrm, nrm })

	local meshPart = AssetService:CreateMeshPartAsync(
		Content.fromObject(em),
		{ CollisionFidelity = Enum.CollisionFidelity.Box }
	)
	meshPart.TextureContent = Content.fromObject(img)
	meshPart.Anchored = true
	meshPart.Name = name

	local folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	meshPart.Parent = folder
	folder.Parent = ServerStorage

	Selection:Set({ meshPart })
	return meshPart
end

return ExportObj
