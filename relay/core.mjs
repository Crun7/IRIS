// Iris relay core. Holds the OpenAI key on your side and forwards exactly one
// request: the WebRTC offer for a GPT-Live session. Audio and video never pass
// through here; they flow directly between the phone and OpenAI.
// API: POST https://api.openai.com/v1/live/sessions (checked 2026-12-19).

export const OPENAI_LIVE = "https://api.openai.com/v1/live/sessions";
export const MODEL = "gpt-live-1.2";
const VOICES = new Set(["aabha","alloy","ash","bailin","ballad","beacon","bossa","brise","calandria","cedar","cinder","compas",
  "coral","delta","destello","echo","flitz","gleam","halo","harema","hornero","juni","lino","luciernaga","marin","meridian",
  "nader","nira","noeul","nuri","orkun","pearl","quartz","ripple","sage","sandeul","senda","shida","shimmer","sillage","stone",
  "tanyang","tempo","verse","vesper","willow","yaz","yomna"]);

/** Constant-time comparison of the bearer token. */
export function authorized(header, token) {
  if (!token || token.length < 16 || typeof header !== "string") return false;
  const given = header.startsWith("Bearer ") ? header.slice(7) : "";
  if (given.length !== token.length) return false;
  let diff = 0;
  for (let i = 0; i < token.length; i++) diff |= given.charCodeAt(i) ^ token.charCodeAt(i);
  return diff === 0;
}

/**
 * Accepts the app's request and returns the body to forward, or an error.
 * Only a small, known set of session fields passes; nothing that adds paid
 * tools, stored recordings or a different model.
 */
export function sanitize(input) {
  if (!input || typeof input !== "object") return { error: "body must be JSON" };
  const { session, transport } = input;
  if (!transport || transport.type !== "webrtc" || typeof transport.sdp !== "string") return { error: "webrtc offer required" };
  const sdp = transport.sdp;
  if (!sdp.startsWith("v=0") || sdp.length > 60000 || !sdp.includes("m=audio ")) return { error: "invalid offer" };
  if (!session || typeof session !== "object") return { error: "session required" };
  const out = { model: MODEL, store: false };
  if (typeof session.instructions === "string") out.instructions = session.instructions.slice(0, 12000);
  const voice = session.audio?.output?.voice;
  if (typeof voice === "string" && VOICES.has(voice)) out.audio = { output: { voice } };
  if (["low", "medium", "high"].includes(session.speech_eagerness)) out.speech_eagerness = session.speech_eagerness;
  if (session.wake_policy?.type === "speech") {
    const t = Number(session.wake_policy.vad_threshold);
    out.wake_policy = { type: "speech", vad_threshold: Number.isFinite(t) ? Math.min(1, Math.max(0, t)) : 0.5 };
  }
  if (Number.isInteger(session.idle_timeout_s)) out.idle_timeout_s = Math.min(60, Math.max(5, session.idle_timeout_s));
  if (typeof session.safety_identifier === "string") out.safety_identifier = session.safety_identifier.slice(0, 128);
  // Delegation stays with the app (no paid Responses tools); no input history.
  return { body: { session: out, transport: { type: "webrtc", sdp } } };
}

/** Shared handler for any runtime with fetch, Request and Response. */
export async function handle(request, env, fetcher = fetch) {
  const headers = { "Content-Type": "application/json", "Cache-Control": "private, no-store" };
  const fail = (status, message) => new Response(JSON.stringify({ error: { message } }), { status, headers });
  if (request.method !== "POST") return fail(405, "POST only");
  if (!env.OPENAI_API_KEY || !env.RELAY_TOKEN) return fail(500, "relay is not configured");
  if (!authorized(request.headers.get("authorization"), env.RELAY_TOKEN)) return fail(401, "bad relay token");
  const length = Number(request.headers.get("content-length") || 0);
  if (length > 80000) return fail(413, "too large");
  let input;
  try { input = JSON.parse(await request.text()); } catch { return fail(400, "body must be JSON"); }
  const clean = sanitize(input);
  if (clean.error) return fail(400, clean.error);
  const upstream = await fetcher(OPENAI_LIVE, {
    method: "POST",
    headers: { "Authorization": `Bearer ${env.OPENAI_API_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify(clean.body),
    redirect: "error",
  });
  const text = await upstream.text();
  return new Response(text, { status: upstream.status, headers });
}
