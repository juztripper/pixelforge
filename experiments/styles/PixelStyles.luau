-- Unshipped quality-gate prototypes. No UI/preset fields until visual acceptance.
local Styles={}
function Styles.silhouette(mask,w,h,color)
	local out=buffer.create(w*h*4)
	for i=0,w*h-1 do
		for c=0,2 do buffer.writeu8(out,i*4+c,math.clamp(math.floor(color[c+1]*255+0.5),0,255)) end
		buffer.writeu8(out,i*4+3,buffer.readu8(mask,i))
	end
	return out
end
function Styles.sketch(src,w,h,detail,weight)
	local out=buffer.create(w*h*4)
	local function gray(x,y)
		local p=(math.clamp(y,0,h-1)*w+math.clamp(x,0,w-1))*4
		return (buffer.readu8(src,p)*0.2126+buffer.readu8(src,p+1)*0.7152+buffer.readu8(src,p+2)*0.0722)*buffer.readu8(src,p+3)/255
	end
	for y=0,h-1 do for x=0,w-1 do
		local gx=gray(x+1,y-1)+2*gray(x+1,y)+gray(x+1,y+1)-gray(x-1,y-1)-2*gray(x-1,y)-gray(x-1,y+1)
		local gy=gray(x-1,y+1)+2*gray(x,y+1)+gray(x+1,y+1)-gray(x-1,y-1)-2*gray(x,y-1)-gray(x+1,y-1)
		local ink=math.clamp((math.sqrt(gx*gx+gy*gy)/4-detail)*weight,0,255)
		local p=(y*w+x)*4
		buffer.writeu8(out,p+3,math.floor(ink*buffer.readu8(src,p+3)/255+0.5))
	end end
	return out
end
return Styles
