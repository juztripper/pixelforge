local Client = require("../src/Uploader")
local function fixture(responses)
	local at, resolved, requests, events, ticks = 0, 0, {}, {}, 0
	local service = {}
	function service:JSONDecode(body) return body end
	function service:GenerateGUID() return "ABCDEF12-1234-1234-1234-123456789ABC" end
	function service:RequestAsync(options)
		table.insert(requests, options)
		at += 1
		local response = responses[at]
		if type(response) == "string" then error(response) end
		assert(response, "unexpected request")
		return response
	end
	local client = Client.create({HttpService=service,wait=function(n) ticks+=n end,clock=function() return ticks end})
	local options = {width=1,height=1,name="test",onProgress=function(s) table.insert(events,s) end,onResolved=function() resolved+=1 end}
	return client, options, requests, events, function() return resolved end
end
local function response(code,body) return {Success=code<400,StatusCode=code,Body=body} end
local client, options, requests, events, resolved = fixture({response(202,{jobId="abc-123"}),response(200,{stage="processing"}),response(200,{stage="complete",imageId=42,metrics={}})})
local ok,id=client.upload("1234",options)
assert(ok and id=="42" and resolved()==1)
assert(requests[1].Headers["x-pf-job-id"]=="abcdef12-1234-1234-1234-123456789abc")
assert(events[2]=="Roblox is processing this image")
client, options, requests, events, resolved = fixture({response(404,{error="expired"})})
options.jobId="old-id"
local good,err=client.upload("1234",options)
assert(not good and string.find(err,"Check your Roblox creations",1,true) and resolved()==1)
assert(#requests==1 and requests[1].Method=="GET") -- never silently resubmits
client, options, requests, events, resolved = fixture({"ConnectionRefused"})
options.jobId="active-id"
good,err=client.upload("1234",options)
assert(not good and string.find(err,"Retry reconnects",1,true) and resolved()==0)
client, options, requests, events, resolved = fixture({response(200,{stage="failed",error="API key rejected"})})
options.jobId="failed-id"
good,err=client.upload("1234",options)
assert(not good and err=="API key rejected" and resolved()==1)
client=fixture({response(200,{ok=true,protocolVersion="6",packageVersion="2.5.0"})})
assert(client.getStatus().compatible==false)
client=fixture({response(200,{ok=true,protocolVersion="7",configured=false,saveDir="/icons"})})
assert(client.getStatus().running)
print("Uploader recovery tests passed")
