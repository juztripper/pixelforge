// Review-only localhost server. Never reads the user's upload credentials.
const http = require('node:http');
const path = require('node:path');
const helper = require('../../helper/src.js');
const base = path.resolve(__dirname, '../../dist/review/exports');
const server = http.createServer(async (req, res) => {
	function send(code, data) { res.writeHead(code, {'Content-Type':'application/json'}); res.end(JSON.stringify(data)); }
	if(req.method==='GET' && req.url==='/ping') return send(200,{ok:true,configured:false,protocolVersion:helper.PROTOCOL_VERSION,packageVersion:helper.PACKAGE_VERSION,saveDir:base});
	if(req.method!=='POST' || req.url!=='/save') {req.resume();return send(404,{error:'Review server supports Save PNG only.'});}
	try {
		const width=Number(req.headers['x-pf-width']),height=Number(req.headers['x-pf-height']);
		const error=helper.validateDimensions(width,height);if(error)throw new Error(error);
		const rgba=await helper.readBody(req,width*height*4);if(rgba.length!==width*height*4)throw new Error('Incomplete pixels');
		const name=helper.decodeTextHeader(req.headers,'x-pf-name','Icon');
		const sub=helper.decodeTextHeader(req.headers,'x-pf-subdir','');
		const output=helper.savePng(helper.encodePng(rgba,width,height),base,sub,name);
		console.log('Saved '+output);send(200,{path:output});
	} catch(error) {send(error.statusCode||400,{error:error.message});}
});
server.requestTimeout=30000;server.headersTimeout=30000;
server.listen(34890,'127.0.0.1',()=>console.log('Review Save-only Uploader: '+base));
