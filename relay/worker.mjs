// Cloudflare Worker entry. Secrets: OPENAI_API_KEY and RELAY_TOKEN
// (wrangler secret put ...). See README.md in this folder.
import { handle } from "./core.mjs";

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== "/session") return new Response("Not found", { status: 404 });
    return handle(request, env);
  },
};
