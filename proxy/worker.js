// PixelForge upload proxy. Forwards apis.roblox.com traffic so the Studio
// plugin can reach the Open Cloud Assets API (plugins can't call Roblox
// domains directly via HttpService; the proxy is the only path).
//
// Deploy on Cloudflare Workers (free tier covers this comfortably):
//
//   1. Sign in / sign up at https://dash.cloudflare.com (free).
//   2. Workers & Pages -> Create Application -> Create Worker.
//   3. Give it a name (e.g. "pixelforge-proxy") and Deploy.
//   4. Click "Edit code", replace the placeholder with the contents of THIS
//      file, then Save and Deploy.
//   5. Copy the worker URL shown at the top of the editor
//      (e.g. https://pixelforge-proxy.<your-subdomain>.workers.dev) into
//      PixelForge's Upload settings dialog ("Proxy URL" field).
//
// Security notes:
//   - The worker accepts requests from anywhere. That is fine because it
//     only forwards to apis.roblox.com, and the Roblox API itself requires
//     the x-api-key header. Whoever hits your worker without a valid key
//     just gets a 401 from Roblox.
//   - The strip list below removes Cloudflare-added headers that Roblox
//     uses to detect and reject proxied traffic (the "HttpService is
//     blocking my proxy" devforum thread). Keep this list in sync if you
//     ever see a 403 from Roblox specifically about proxies.

const TARGET_ORIGIN = "https://apis.roblox.com";

// Headers added by Cloudflare's edge or otherwise irrelevant to upstream.
// Lowercased; comparison is case-insensitive.
const STRIP_HEADERS = new Set([
	"host",
	"cf-connecting-ip",
	"cf-ipcountry",
	"cf-ray",
	"cf-visitor",
	"cf-worker",
	"cf-warp-tag-id",
	"x-forwarded-for",
	"x-forwarded-proto",
	"x-real-ip",
	"x-roblox-edge",
	"x-roblox-region",
	"report-to",
]);

export default {
	async fetch(request) {
		const inUrl = new URL(request.url);
		const targetUrl = TARGET_ORIGIN + inUrl.pathname + inUrl.search;

		const fwdHeaders = new Headers();
		for (const [name, value] of request.headers) {
			if (STRIP_HEADERS.has(name.toLowerCase())) continue;
			fwdHeaders.set(name, value);
		}

		const init = {
			method: request.method,
			headers: fwdHeaders,
			redirect: "follow",
		};
		// GET/HEAD requests must not carry a body. Everything else passes
		// the original body through unchanged so multipart uploads work.
		if (request.method !== "GET" && request.method !== "HEAD") {
			init.body = request.body;
		}

		return fetch(targetUrl, init);
	},
};
