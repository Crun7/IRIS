# IRIS relay

A tiny server that keeps your OpenAI API key off the phone. The app sends it one request per call: the WebRTC offer. The relay checks a shared token, pins the model to `gpt-live-1.2`, forces `store: false`, drops anything that would add paid tools or history, and forwards the offer to `POST https://api.openai.com/v1/live/sessions`. Audio and video never pass through it.

## Cloudflare Workers (free tier is enough)

```sh
cd relay
cp wrangler.toml.example wrangler.toml
npx wrangler deploy
npx wrangler secret put OPENAI_API_KEY     # your OpenAI project key
npx wrangler secret put RELAY_TOKEN        # e.g. the output of: openssl rand -hex 24
```

In Iris, open **Live → Connection → My relay** and enter `https://<your-worker>.workers.dev/session` and the same token.

## Any Node 18+ host

```sh
OPENAI_API_KEY=sk-... RELAY_TOKEN=$(openssl rand -hex 24) node relay/server.mjs
```

Serve it over HTTPS (a reverse proxy or a tunnel). Iris only talks to `https` relays.

## Limits

- Put a monthly budget on the OpenAI project. The relay does not count minutes; Iris stops each call at its own time and cost limits.
- Anyone with the token can start sessions on your key. Use a long random token and rotate it if a phone is lost.
- Tests: `node --test relay/relay.test.mjs`.
