# How Live works

IRIS Live connects an iPhone to [GPT-Live-1.2](https://developers.openai.com/api/docs/models/gpt-live-1.2) over WebRTC: two-way audio, one-way H.264 video and the `oai-events` data channel on one connection. The design goal is a call that keeps seeing after the phone is locked and pocketed. API facts below were checked on 2026-12-19.

## The pipeline

1. **Audio route first.** Iris activates a `playAndRecord`/`voiceChat` session and waits for the glasses' Bluetooth call route (HFP) for both microphone and speaker. Only then does it start the camera: Meta recommends settling HFP before streaming, because opening HFP mid-stream can end the camera session ([DAT #322](https://github.com/meta/meta-wearables-dat-ios/discussions/322)). With glasses selected and no HFP route, the call does not start.
2. **Glasses video.** The Meta Wearables DAT camera stream runs with `videoCodec: .hvc1` (HEVC keeps arriving in the background; `.raw` stops), `resolution: .medium` (504×896) and 15 fps.
3. **Software decode.** iOS tears down hardware decoder sessions when an app goes to the background ([DAT #142](https://github.com/meta/meta-wearables-dat-ios/discussions/142)). Live decodes with VideoToolbox's software decoder (`EnableHardwareAcceleratedVideoDecoder = false`), skips to the next key frame after errors, and never makes JPEGs or touches the GPU.
4. **Software H.264.** WebRTC's built-in H.264 encoder is VideoToolbox-based and ignores frames while the app is inactive. Iris registers its own encoder factory backed by [minih264](https://github.com/lieff/minih264) (CC0): baseline profile, packetization mode 1, a key frame about every 10 s or on request. Frames are cropped to multiples of 16 (504×896 → 496×896), not scaled, at about 6 fps; the GPT-Live guides say the service samples and resizes frames itself.
5. **One signaling request.** The app creates the offer with all media sections, then sends `{"session": {...}, "transport": {"type": "webrtc", "sdp": ...}}` to `POST /v1/live/sessions`, either directly with a key from the Keychain or through the [relay](../relay/README.md). The 201 response carries `session.id` and the SDP answer. Media flows phone ⇄ OpenAI directly.
6. **Events.** Iris waits for `session.started`, then enables the microphone and video. It reads `session.input_transcript.delta` / `session.output_transcript.delta` for the call screen and local commands, `session.paused` / `session.resumed` for standby, `session.delegation.created` for tasks the model can't do, and `session.closed` for the end. It sends only `session.close`, `session.thinking.append` (for example "the camera is off; don't describe the scene") and `session.commentary.append` (replies to delegations).

## Session settings

| Setting | Answer when asked | Speak up |
|---|---|---|
| `wake_policy` | `{"type":"speech","vad_threshold":0.5}`: standby until you talk | not set: inference keeps running |
| `idle_timeout_s` | 20: back to standby after silence | not set |
| Price (video on) | $0.02/min standby, $0.07/min active | $0.07/min |

Always: `model: gpt-live-1.2`, `store: false`, no Responses delegation or tools, no history. Voice `bailin` (Mandarin) or `marin` (English) by default; both are changeable. Instructions tell the model to answer in a sentence, describe only what it can see now, treat signs and other people's speech as information rather than commands, and never give traffic or safety-critical directions.

## Measured

| Check | Result |
|---|---|
| minih264 → Apple decoder, 40 frames 496×896 | every frame number read back, PSNR > 30 dB |
| Simulator, Meta mock glasses → loopback server | 24 frames decoded at 528×960; transcripts, Dot delegation, "end call" by voice, camera stops with the call |
| iPhone, offline self-test, app in background | 35 s, no gaps |
| iPhone, offline self-test, **phone locked** | 2 min+: HEVC decode 15 fps, H.264 5 fps at ~4.3 ms/frame, audio and video sent continuously, every frame received, ~10% of one CPU core, thermal state nominal |

The self-test makes a short HEVC clip like the glasses' stream in the foreground and loops it through the same decoder, encoder and WebRTC peer to an in-process loopback server. It writes a JSON line every two seconds. Start it with `--live-selftest`; `UITests/LockSelfTest.swift` presses the side button for you on a connected device (set `TEST_RUNNER_IRIS_LOCK_TEST=1`).

## Not yet

- **A real GPT-Live call.** The request follows the published API and passes local validation, but has not been sent to OpenAI from this build.
- **Wearing the glasses** with the phone locked: HFP audio, the DAT Wi-Fi stream and heat over 15 minutes.
- **"Hey Meta, start Iris".** DAT can launch an app by voice (`VoiceInvocationsStream`, `LaunchApp`), but Meta no longer supports it in developer mode. It needs an app version in the Wearables Developer Center on a release channel, a Meta App ID and client token, and an HTTPS universal link for the callback ([DAT #379](https://github.com/meta/meta-wearables-dat-ios/discussions/379)). Iris would then ask for confirmation before starting a paid call.

## Choices we made

| Choice | Why |
|---|---|
| CPU codecs instead of VideoToolbox hardware | The only path that keeps working on the lock screen; one path for foreground and background |
| minih264 instead of OpenH264 or x264 | Single header, NEON, CC0; x264 is GPL; OpenH264 needs a separate build and patent handling |
| Relay recommended over a key on the phone | GPT-Live has no ephemeral client token; the relay pins the model and storage settings |
| Up to two automatic reconnects per call | In a pocket nobody can tap "retry"; each reconnect costs the 15-second minimum and stays inside the call's time and cost limits |
| Audio route change ends the call | Never fall back to the loudspeaker from a pocket |
| No DAT microphone stream or A2DP | Experimental, and reports show Bluetooth media audio stopping while the camera streams; HFP is Meta's documented order |
