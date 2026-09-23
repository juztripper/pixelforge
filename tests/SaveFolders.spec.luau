local Folders=require("../src/SaveFolders")
local saved
local plugin={GetSetting=function() return saved end, SetSetting=function(_,_,value) saved=value end}
local store=Folders.create(plugin)
assert(store.get().selected=="")
assert(store.select("Ícones 🐾",true))
assert(Folders.create(plugin).get().selected=="Ícones 🐾")
for _, bad in {"", "../escape", "a/b", "a\\b", "NUL", "COM1.png", "folder.", "...", "a:b"} do assert(not store.select(bad,true),bad) end
assert(store.get().selected=="Ícones 🐾","failures retain destination")
for i=1,9 do assert(store.select("Folder "..i,true)) end
assert(#store.get().recent==6)
assert(store.select("",false) and store.get().selected=="")
print("Save folder validation and persistence passed")
