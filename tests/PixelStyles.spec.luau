local Styles=require("../experiments/styles/PixelStyles")
for _,s in {64,128,256,1024} do
	local mask=buffer.create(s*s);local src=buffer.create(s*s*4)
	for y=8,s-9 do for x=8,s-9 do local i=y*s+x;buffer.writeu8(mask,i,128);buffer.writeu32(src,i*4,0x80ffffff) end end
	local solid=Styles.silhouette(mask,s,s,{0.1,0.2,0.3})
	assert(buffer.readu8(solid,(8*s+8)*4+3)==128 and buffer.readu8(solid,3)==0)
	local ink=Styles.sketch(src,s,s,8,2)
	assert(buffer.readu8(ink,3)==0 and buffer.len(ink)==s*s*4)
end
print("Style prototype alpha/dimension checks passed; visual quality gate remains open")
