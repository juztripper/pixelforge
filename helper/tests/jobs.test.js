"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const http = require("node:http");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const zlib = require("node:zlib");
const { once } = require("node:events");
const { createUploadJobs, uploadImage, savePng, safeFileName, safeSubdir, encodePng, robloxRequestRetry } = require("../src.js");
const config = { apiKey: "test-secret-never-exposed", creatorId: "123", creatorType: "user" };
async function fixture(t, options = {}) {
	const jobs = createUploadJobs({ getConfig: () => config, ...options });
	const server = http.createServer(async (req, res) => {
		if (!await jobs.handle(req, res)) { res.writeHead(404); res.end(); }
	});
	server.listen(0, "127.0.0.1"); await once(server, "listening");
	t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
	return "http://127.0.0.1:" + server.address().port;
}
const headers = { "x-pf-width": "2", "x-pf-height": "1", "x-pf-name-b64": Buffer.from("Ícone 🐾").toString("base64") };
async function submit(base, body = Buffer.alloc(8)) {
	const response = await fetch(base + "/upload-jobs", { method: "POST", headers, body });
	return { status: response.status, ...await response.json() };
}
async function read(base, id) { return (await fetch(base + "/upload-jobs/" + id)).json(); }
async function until(base, id, expected) {
	for (let i = 0; i < 100; i++) { const job = await read(base,id); if (job.stage === expected) return job; await new Promise(r=>setTimeout(r,2)); }
	assert.fail("job did not reach " + expected);
}
test("job reports truthful stages, bounded concurrency, completion and expiry", async t => {
	let release, report;
	let clock = Date.now();
	const base = await fixture(t, { maxActive:1, ttlMs:50, now:()=>clock, upload: async (c,name,png,opts) => {
		assert.equal(name,"Ícone 🐾"); assert.equal(png.subarray(1,4).toString(),"PNG");
		report=opts.onStage; report("sending");
		await new Promise(r=>{release=r;});
		opts.metrics.attemptCount=2;
		return "987";
	}});
	const job=await submit(base); assert.equal(job.status,202);
	await until(base,job.jobId,"sending");
	assert.equal((await submit(base)).status,429);
	report("retrying", { waitMs:2000, reason:"rate-limit" });
	const retry=await read(base,job.jobId); assert.equal(retry.stage,"retrying"); assert.equal(retry.waitMs,2000);
	report("processing"); assert.equal((await read(base,job.jobId)).stage,"processing");
	release(); const done=await until(base,job.jobId,"complete");
	assert.equal(done.imageId,"987"); assert.equal(done.metrics.attemptCount,2); assert.ok(done.metrics.encodedBytes>0);
	assert.ok(!JSON.stringify(done).includes(config.apiKey));
	clock+=51; assert.match((await read(base,job.jobId)).error,/expired/);
});
test("save-only, invalid dimensions and interrupted-size receipt never launch uploads", async t => {
	let calls=0;
	const base=await fixture(t,{upload:async()=>{calls++;return "1";}});
	assert.equal((await submit(base,Buffer.alloc(4))).status,400);
	assert.equal((await submit(base,Buffer.alloc(9))).status,413);
	const bad=await fetch(base+"/upload-jobs",{method:"POST",headers:{...headers,"x-pf-width":"4097"},body:Buffer.alloc(8)});
	assert.equal(bad.status,400); assert.equal(calls,0);
	const saveOnly=await fixture(t,{getConfig:()=>({}),upload:async()=>assert.fail()});
	assert.equal((await submit(saveOnly)).status,400);
});
test("failed jobs release capacity and redact credentials",async t=>{
	const base=await fixture(t,{maxActive:1,upload:async()=>{throw new Error("rejected "+config.apiKey);}});
	const first=await submit(base); const failed=await until(base,first.jobId,"failed");
	assert.ok(!JSON.stringify(failed).includes(config.apiKey)); assert.match(failed.error,/redacted/);
	assert.equal((await submit(base)).status,202);
});
test("upload phases include retry/backoff, processing, authentication failure and timeout",async()=>{
	const stages=[]; const waits=[]; const metrics={};
	const responses=[{status:429,headers:{"retry-after":"1"}},{status:200,json:{path:"operations/abc"},headers:{}},{status:200,json:{done:true,response:{assetId:123}},headers:{}}];
	const id=await uploadImage(config,"test",Buffer.alloc(8),{request:async()=>responses.shift(),sleep:async n=>waits.push(n),log:()=>{},metrics,onStage:(s)=>stages.push(s)});
	assert.equal(id,"123"); assert.deepEqual(stages,["sending","retrying","sending","processing","processing"]); assert.deepEqual(waits,[1000,1500]); assert.equal(metrics.attemptCount,2);
	await assert.rejects(uploadImage(config,"test",Buffer.alloc(8),{request:async()=>({status:403}),log:()=>{}}),/key rejected/);
	await assert.rejects(uploadImage(config,"test",Buffer.alloc(8),{request:async()=>{throw new Error("Roblox request timed out");}}),/timed out/);
	await assert.rejects(uploadImage(config,"test",Buffer.alloc(8),{deadline:Date.now()-1}),/timed out/);
});
test("HTTP-date Retry-After and transient service retries remain bounded",async()=>{
	const waits=[]; let n=0;
	await robloxRequestRetry("GET","https://example.invalid",{},null,{request:async()=>({status:++n===1?429:200,headers:{"retry-after":new Date(Date.now()+60000).toUTCString()}}),sleep:async ms=>waits.push(ms),log:()=>{}});
	assert.ok(waits[0]>58000 && waits[0]<=60000);
});
test("Unicode folders, reserved names, atomic collisions and linked folders stay inside the base",()=>{
	const base=fs.mkdtempSync(path.join(os.tmpdir(),"pixelforge-save-"));
	const outside=fs.mkdtempSync(path.join(os.tmpdir(),"pixelforge-outside-"));
	try {
		const png=encodePng(Buffer.from([24,60,110,0]),1,1);
		const first=savePng(png,base,"Ícones 🐾","Peça");
		const second=savePng(png,base,"Ícones 🐾","Peça");
		assert.equal(path.basename(second),"Peça (2).png"); assert.deepEqual(fs.readFileSync(first),png);
		assert.equal(safeFileName("NUL.png"),"_NUL.png"); assert.equal(safeSubdir("COM1"),"_COM1");
		assert.ok(Buffer.byteLength(safeFileName("🐾".repeat(100)))<=160);
		fs.symlinkSync(outside,path.join(base,"Linked"));
		assert.throws(()=>savePng(png,base,"Linked","test"),/linked folder/);
		assert.equal(fs.readdirSync(outside).length,0);
		fs.symlinkSync(path.join(outside,"escape"),path.join(base,"test.png"));
		assert.match(savePng(png,base,"","test"),/test \(2\).png$/);
		// PNG encoding must preserve transparent RGB for downstream mipmaps.
		let at=8, chunks=[]; while(at<png.length){const size=png.readUInt32BE(at);if(png.toString("ascii",at+4,at+8)==="IDAT")chunks.push(png.subarray(at+8,at+8+size));at+=12+size;}
		assert.deepEqual(zlib.inflateSync(Buffer.concat(chunks)),Buffer.from([0,24,60,110,0]));
	} finally {fs.rmSync(base,{recursive:true,force:true});fs.rmSync(outside,{recursive:true,force:true});}
});
test("upload receipt is idempotent with uppercase UUIDs and mixed-case polling",async t=>{
	let calls=0;
	const base=await fixture(t,{upload:async()=>{calls++;return "321";}});
	const id="FE6B367D-1234-1234-1234-123456789ABC";
	for (const token of [id,id.toLowerCase()]) {
		const response=await fetch(base+"/upload-jobs",{method:"POST",headers:{...headers,"x-pf-job-id":token},body:Buffer.alloc(8)});
		assert.equal(response.status,202); assert.equal((await response.json()).jobId,id.toLowerCase());
	}
	assert.equal((await until(base,id,"complete")).imageId,"321");assert.equal(calls,1);
});
test("Both preserves independent outcomes and continues a partial batch",async()=>{
	const {exportPng}=require("../src.js");let uploads=0;
	const first=await exportPng(Buffer.alloc(4),"first","both",{save:()=>{throw new Error("disk full");},upload:async()=>{uploads++;return "123";}});
	assert.equal(first.imageId,"123");assert.equal(first.savedPath,null);assert.match(first.saveError,/disk full/);
	const second=await exportPng(Buffer.alloc(4),"second","both",{save:()=>"/icons/second.png",upload:async()=>{uploads++;throw new Error("rate limit");}});
	assert.equal(second.savedPath,"/icons/second.png");assert.equal(second.imageId,null);assert.match(second.uploadError,/rate limit/);assert.equal(uploads,2);
});
