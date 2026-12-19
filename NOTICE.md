# Third-party notices

The MIT license in [LICENSE](LICENSE) covers the original IRIS code. The components below keep their own licenses. Files marked *bundled* ship inside the app; the rest are fetched by Swift Package Manager or downloaded by the user at run time.

| Component | Use | License |
|---|---|---|
| [Meta Wearables Device Access Toolkit](https://github.com/meta/meta-wearables-dat-ios) 1.2.0 | Glasses connection and camera stream (fetched) | [Meta Wearables Developer Terms](https://wearables.developer.meta.com/terms). Experimental features cannot be published to the App Store yet. |
| [WebRTC](https://webrtc.org) M159 via [stasel/WebRTC](https://github.com/stasel/WebRTC) 159.0.0 | Live audio, video and data channel (fetched, bundled framework) | BSD-3-Clause, with BSD/ISC-style licenses of its bundled libraries. [Resources/WebRTC-LICENSE.txt](Resources/WebRTC-LICENSE.txt) |
| [minih264](https://github.com/lieff/minih264) | Software H.264 encoder for the lock screen (vendored in `Vendor/IrisH264`) | CC0-1.0. [Resources/minih264-LICENSE.txt](Resources/minih264-LICENSE.txt) |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.7 | Optional on-device recognizers (fetched) | Apache-2.0. [Resources/CoreML-NOTICES.txt](Resources/CoreML-NOTICES.txt) |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) b5907 | Optional Whisper recognizer (fetched) | MIT. [Resources/Whisper-NOTICES.txt](Resources/Whisper-NOTICES.txt) |
| VocelloMetal4Core | Optional on-device Mandarin voice runtime (vendored) | MIT. [Resources/Vocello-LICENSE.txt](Resources/Vocello-LICENSE.txt) |
| Qwen3-TTS 12Hz 1.7B CustomVoice | Optional voice weights, downloaded by the user, not in this repository | Apache-2.0. [Resources/Serena-NOTICE.txt](Resources/Serena-NOTICE.txt) |
| OpenPlanCore | Adapted response parsing (in `App/Accounts`) | MIT. [Resources/OpenPlanCore-LICENSE.txt](Resources/OpenPlanCore-LICENSE.txt) |
| Noto Serif SC (subset) | Display type (bundled) | SIL Open Font License 1.1. [Resources/NotoSerifSC-OFL.txt](Resources/NotoSerifSC-OFL.txt) |
| SuperGlasses images 1847, 2907 | Local demo frames (bundled) | CC BY 4.0. [Resources/Field-Credits.txt](Resources/Field-Credits.txt) |
| [Way Out sign at Warren Street](https://commons.wikimedia.org/wiki/File:Way_Out_sign_at_Warren_Street_station_%28532097082%29.jpg) by R/DV/RS; [Big Ben from Parliament Square](https://commons.wikimedia.org/wiki/File:Big_Ben_%28Elizabeth_Tower%29_from_Parliament_Square.jpg) by chris.rycroft | Test fixtures `docs/fixtures/metro.jpg`, `clock.jpg`, resized | CC BY 2.0 |
| ChatGPT mark | “Continue with ChatGPT” button | OpenAI trademark, used as described in OpenAI's Sign in with ChatGPT guidelines. Not covered by the MIT license. |

IRIS is an independent project. It is not affiliated with, endorsed by or sponsored by OpenAI or Meta. ChatGPT, GPT and GPT-Live are trademarks of OpenAI. Ray-Ban is a trademark of Luxottica; Meta is a trademark of Meta Platforms.

Using GPT-Live needs your own OpenAI API account and is billed by OpenAI. Using a ChatGPT plan inside IRIS is subject to OpenAI's terms for Sign in with ChatGPT.
