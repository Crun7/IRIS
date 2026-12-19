<h1 align="center">IRIS</h1>

<p align="center">
  <strong>See what I see.</strong><br>
  Talk to ChatGPT about what you see through your Ray-Ban Meta glasses or iPhone.
</p>

<p align="center">
  <a href="#try-the-demo">Try the demo</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

With a coffee in each hand, look down and ask **“Which one’s decaf?”** Then **“How can you tell?”**

<p align="center">
  <img src="docs/screens/en-home.png" width="34%" alt="Iris home with ChatGPT, Dot and Live">
  &nbsp;
  <img src="docs/screens/en-live-call.png" width="34%" alt="Sample conversation about two cups of coffee">
</p>

Ask in English or Chinese. Keep talking as you look around with **Live**, or have Iris draft a task for your **ChatGPT Dot** to follow up on. You decide when to send it.

## Try the demo

**No glasses, sign-in or API key needed.** Use a Mac with Xcode 27, the iOS 27 simulator and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/Crun7/IRIS
cd IRIS
./scripts/preview.sh --english
```

Tap **Try the demo**. Change the view, ask what changed, then interrupt for a shorter answer. The demo uses sample replies and keeps the mic and camera off.

<details>
<summary><strong>Run on your iPhone</strong> · iOS 26+</summary>

1. Copy [Config/Local.xcconfig.example](Config/Local.xcconfig.example) to `Config/Local.xcconfig`. Set your team and a unique bundle ID.
2. Run `xcodegen generate`, open `Iris.xcodeproj` and run **Iris** on your iPhone.
3. Sign in with **ChatGPT** and try the phone camera, or [connect your glasses](https://github.com/meta/meta-wearables-dat-ios).
4. For Live, open **Live → Connection** and add your [relay](relay/README.md) or OpenAI API key.

</details>

**Live is experimental** and uses the paid OpenAI API. Audio and shared video go to OpenAI. Calls with real glasses still need testing. To stop sharing reliably, **end the call**.

[Live notes](docs/live.md) · [MIT](LICENSE) · [Third-party notices](NOTICE.md)
