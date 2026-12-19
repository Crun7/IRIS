import { test } from "node:test";
import assert from "node:assert/strict";
import { authorized, sanitize, handle, MODEL } from "./core.mjs";

const offer = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nm=application 9 x\r\n";
const env = { OPENAI_API_KEY: "sk-test-not-real", RELAY_TOKEN: "0123456789abcdef0123" };

test("token must match exactly", () => {
  assert.equal(authorized("Bearer 0123456789abcdef0123", env.RELAY_TOKEN), true);
  assert.equal(authorized("Bearer 0123456789abcdef012", env.RELAY_TOKEN), false);
  assert.equal(authorized("0123456789abcdef0123", env.RELAY_TOKEN), false);
  assert.equal(authorized("Bearer short", "short"), false, "tokens under 16 characters are refused");
});

test("only known fields pass and the model is pinned", () => {
  const { body } = sanitize({
    session: { model: "gpt-expensive", instructions: "hi", store: true, audio: { output: { voice: "bailin" } },
               delegation: { type: "responses", responses: { tools: [{ type: "web_search" }] } },
               wake_policy: { type: "speech", vad_threshold: 7 }, idle_timeout_s: 999, input: [{}] },
    transport: { type: "webrtc", sdp: offer },
  });
  assert.equal(body.session.model, MODEL);
  assert.equal(body.session.store, false);
  assert.equal(body.session.delegation, undefined);
  assert.equal(body.session.input, undefined);
  assert.deepEqual(body.session.wake_policy, { type: "speech", vad_threshold: 1 });
  assert.equal(body.session.idle_timeout_s, 60);
  assert.equal(body.session.audio.output.voice, "bailin");
  assert.equal(sanitize({ session: {}, transport: { type: "websocket" } }).error, "webrtc offer required");
  assert.equal(sanitize({ session: { audio: { output: { voice: "nope" } } }, transport: { type: "webrtc", sdp: offer } }).body.session.audio, undefined);
});

test("forwards one request with the server key and no-store", async () => {
  const calls = [];
  const fake = async (url, init) => { calls.push({ url, init }); return new Response('{"session":{"id":"live_1"},"transport":{"type":"webrtc","sdp":"v=0"}}', { status: 201 }); };
  const ok = await handle(new Request("https://relay/session", { method: "POST", headers: { authorization: "Bearer " + env.RELAY_TOKEN },
    body: JSON.stringify({ session: { instructions: "x" }, transport: { type: "webrtc", sdp: offer } }) }), env, fake);
  assert.equal(ok.status, 201);
  assert.equal(ok.headers.get("cache-control"), "private, no-store");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].init.headers.Authorization, "Bearer " + env.OPENAI_API_KEY);
  const denied = await handle(new Request("https://relay/session", { method: "POST", headers: { authorization: "Bearer wrong-token-xxxxxxxx" }, body: "{}" }), env, fake);
  assert.equal(denied.status, 401);
  assert.equal(calls.length, 1, "a bad token never reaches OpenAI");
});
