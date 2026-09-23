-- One full-sized composition verifies actual 4K pixel bounds, not just margins.
local Math=require("../src/CaptureMath")
local Pipeline=require("../src/EditPipeline").create(Math)
local size=4096
local rgba=buffer.create(size*size*4);buffer.fill(rgba,0,255)
local mask=buffer.create(size*size);buffer.fill(mask,0,255)
local out,m=Pipeline.render(rgba,size,size,{effectSpace="Auto",outlineFollows="Subject",outlineEnabled=true,outlineThickness=2,outlineOpacity=1,outlineColor={0,0,0},glowEnabled=true,glowRadius=3,glowOpacity=0.8,glowColor={0.2,0.4,1},shadowEnabled=true,shadowBlur=3,shadowOpacity=0.6,shadowOffsetX=-7,shadowOffsetY=7,shadowColor={0,0,0}},mask,1,true)
assert(buffer.len(out)==size*size*4 and not m.limited)
for i=0,size-1 do
	assert(buffer.readu8(out,i*4+3)==0)
	assert(buffer.readu8(out,((size-1)*size+i)*4+3)==0)
	assert(buffer.readu8(out,(i*size)*4+3)==0)
	assert(buffer.readu8(out,(i*size+size-1)*4+3)==0)
end
assert(buffer.readu32(rgba,0)==0xffffffff and buffer.readu8(mask,0)==255,"immutable sources")
print("Full 4096px combined effects and transparent borders passed")
