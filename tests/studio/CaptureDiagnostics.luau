-- Development only; exports intermediate passes to the LOCAL save-only helper.
local Diagnostics={}
function Diagnostics.run(size)
	assert(not game:GetService("RunService"):IsRunning(), "Capture in edit mode")
	local modules=script.Parent.Plugin
	local Math=require(modules.CaptureMath)
	local Uploader=require(modules.Uploader)
	local target=game:GetService("Selection"):Get()[1]
	assert(target and (target:IsA("Model") or target:IsA("BasePart")),"Select a fixture Model or BasePart")
	local capture=require(modules.Capture).create({state={},overlayGui={Enabled=false},CaptureMath=Math,modelBoundingSphere=function(t)
		local cf,extent
		if t:IsA("Model") then cf,extent=t:GetBoundingBox() else cf,extent=t.CFrame,t.Size end
		return cf.Position,extent.Magnitude/2
	end})
	local function save(name,pixels,w,h,mask)
		if mask then
			local rgba=buffer.create(w*h*4)
			for i=0,w*h-1 do local a=buffer.readu8(pixels,i);buffer.writeu32(rgba,i*4,bit32.bor(0xff000000,a,a*256,a*65536)) end
			pixels=rgba
		end
		if math.max(w,h)>4096 then
			local ratio=4096/math.max(w,h)
			local dw,dh=math.max(1,math.floor(w*ratio)),math.max(1,math.floor(h*ratio))
			pixels=Math.resizeAndCrop(pixels,w,h,0,0,w,h,dw,dh);w,h=dw,dh
		end
		local ok,err=Uploader.save(buffer.tostring(pixels),{width=w,height=h,name=target.Name.."-"..name,subdir="Review diagnostics"})
		assert(ok,err)
	end
	local pixels,err,mask=capture.captureTarget(target,{iconWidth=size or 512,iconHeight=size or 512,backgroundMode="Transparent",particleMode="As authored",onDiagnostic=save})
	assert(pixels,err)
	save("final",pixels,size or 512,size or 512,false)
	save("final-shape",mask,size or 512,size or 512,true)
	print("Saved diagnostic passes for "..target.Name)
end
return Diagnostics
