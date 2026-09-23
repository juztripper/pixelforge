-- Development only. Run in the supplied empty review place, in edit mode.
local Fixture = {}
function Fixture.build()
	assert(not game:GetService("RunService"):IsRunning(), "Use Studio edit mode")
	assert(not workspace:FindFirstChild("PixelForgeReviewCases"), "Fixture already exists")
	local root=Instance.new("Folder"); root.Name="PixelForgeReviewCases"; root.Parent=workspace
	local function model(name, x)
		local m=Instance.new("Model"); m.Name=name; m.Parent=root
		return m,Vector3.new(x,12,0)
	end
	local function part(parent,name,size,position,color,material,transparency)
		local p=Instance.new("Part");p.Name=name;p.Anchored=true;p.Size=size;p.Position=position;p.Color=color
		p.Material=material or Enum.Material.SmoothPlastic;p.Transparency=transparency or 0;p.Parent=parent
		return p
	end
	local box,p=model("Package",0)
	part(box,"Matte box",Vector3.new(5,4,4),p,Color3.fromRGB(160,110,64))
	part(box,"Ribbon",Vector3.new(0.6,4.1,4.1),p,Color3.fromRGB(220,55,55))
	local pet,q=model("Neon with holes",18)
	for _,o in {Vector3.new(-2,0,0),Vector3.new(2,0,0),Vector3.new(0,2,0),Vector3.new(0,-2,0)} do
		part(pet,"Neon",if o.X==0 then Vector3.new(5,1,2) else Vector3.new(1,3,2),q+o,Color3.fromRGB(70,210,255),Enum.Material.Neon)
	end
	local glass,r=model("Translucent and detached VFX",36)
	local core=part(glass,"Translucent",Vector3.new(4,4,4),r,Color3.fromRGB(170,100,235),Enum.Material.SmoothPlastic,0.45)
	local attachment=Instance.new("Attachment");attachment.Position=Vector3.new(3,0,0);attachment.Parent=core
	local emitter=Instance.new("ParticleEmitter");emitter.Texture="rbxasset://textures/particles/sparkles_main.dds";emitter.Color=ColorSequence.new(Color3.fromRGB(255,100,80));emitter.Rate=40;emitter.Lifetime=NumberRange.new(3);emitter.Speed=NumberRange.new(0);emitter.Size=NumberSequence.new(0.8);emitter.LightEmission=1;emitter.Parent=attachment
	part(root,"Single textured part",Vector3.new(5,4,3),Vector3.new(54,12,0),Color3.fromRGB(100,180,100),Enum.Material.Brick)
	local light=game:GetService("Lighting")
	local bloom=Instance.new("BloomEffect");bloom.Name="ReviewBloom";bloom.Intensity=1.2;bloom.Size=32;bloom.Threshold=0.8;bloom.Parent=light
	local atmosphere=Instance.new("Atmosphere");atmosphere.Name="ReviewAtmosphere";atmosphere.Density=0.25;atmosphere.Parent=light
	local gui=Instance.new("ScreenGui");gui.Name="PixelForgeReviewUI";gui.Parent=game:GetService("StarterGui")
	local frame=Instance.new("Frame");frame.Name="Shop";frame.Size=UDim2.fromOffset(380,180);frame.Position=UDim2.fromOffset(20,20);frame.BackgroundColor3=Color3.fromRGB(30,32,38);frame.Parent=gui
	for index,kind in {"ImageLabel","ImageButton"} do
		local slot=Instance.new(kind);slot.Name=kind.."Slot";slot.Size=UDim2.fromOffset(64,64);slot.Position=UDim2.fromOffset(20+(index-1)*160,20);slot.BackgroundTransparency=1;slot.ScaleType=Enum.ScaleType.Fit;slot.Parent=frame
		local stroke=Instance.new("UIStroke");stroke.Thickness=2;stroke.Parent=slot
		local label=Instance.new("TextLabel");label.Text="Example item "..index;label.Size=UDim2.fromOffset(140,24);label.Position=UDim2.fromOffset(20+(index-1)*160,100);label.TextColor3=Color3.new(1,1,1);label.BackgroundTransparency=1;label.Parent=frame
	end
	local scale=Instance.new("UIScale");scale.Scale=1.25;scale.Parent=frame
	game:GetService("Selection"):Set({box})
	workspace.CurrentCamera.CFrame=CFrame.lookAt(Vector3.new(10,20,18),p)
	print("PixelForge fixture ready. Select each case, enable Auto Fit, then capture in edit mode.")
	return root
end
return Fixture
