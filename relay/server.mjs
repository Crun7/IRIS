// Minimal Node 18+ relay with no dependencies. Put it behind HTTPS (a reverse
// proxy or a tunnel); the app only talks to https relays.
//   OPENAI_API_KEY=sk-... RELAY_TOKEN=$(openssl rand -hex 24) node server.mjs
import { createServer } from "node:http";
import { handle } from "./core.mjs";

const port = Number(process.env.PORT || 8787);
createServer(async (req, res) => {
  try {
    if (req.url !== "/session") { res.writeHead(404).end("Not found"); return; }
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > 80000) { res.writeHead(413).end(); return; }
      chunks.push(chunk);
    }
    const request = new Request(`http://localhost${req.url}`, {
      method: req.method, headers: req.headers,
      body: req.method === "POST" ? Buffer.concat(chunks) : undefined,
    });
    const response = await handle(request, process.env);
    res.writeHead(response.status, Object.fromEntries(response.headers));
    res.end(await response.text());
  } catch {
    res.writeHead(502, { "Content-Type": "application/json" }).end('{"error":{"message":"relay error"}}');
  }
}).listen(port, () => console.log(`Iris relay on :${port}/session`));
