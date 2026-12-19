<h1 align="center">IRIS</h1>

<p align="center">
  <strong>See what I see.</strong><br>
  戴上 Ray-Ban Meta 眼镜，或拿起 iPhone，和 ChatGPT 聊聊眼前的事。
</p>

<p align="center">
  <a href="#先看演示">先看演示</a> · <a href="README.md">English</a>
</p>

一手一杯咖啡，腾不出手掏手机。低头问一句「哪杯是低因的？」再追问「你怎么看出来的？」

<p align="center">
  <img src="docs/screens/zh-home.png" width="34%" alt="Iris 首页，可选 ChatGPT、Dot 和 Live">
  &nbsp;
  <img src="docs/screens/zh-live-call.png" width="34%" alt="分辨两杯咖啡的示例对话">
</p>

中文、英文都能聊。打开 **Live**，边看边问。想交给 **ChatGPT Dot** 跟进的事，Iris 会写成草稿，等你确认再发。

## 先看演示

**不用眼镜、账号或 API 密钥。** 准备一台装有 Xcode 27、iOS 27 模拟器和 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 Mac。

```sh
git clone https://github.com/Crun7/IRIS
cd IRIS
./scripts/preview.sh
```

点首页右下角的「先看演示」。换个角度，看看哪里变了，再试着打断 Iris，让它只说方向。演示使用预设回答，不开麦克风和摄像头。

<details>
<summary><strong>装到自己的 iPhone 上</strong> · iOS 26 及以上</summary>

1. 将 [Config/Local.xcconfig.example](Config/Local.xcconfig.example) 复制为 `Config/Local.xcconfig`，填写自己的开发团队和唯一的 Bundle ID。
2. 运行 `xcodegen generate`，打开 `Iris.xcodeproj`，选 **Iris** 并在 iPhone 上运行。
3. 登录 **ChatGPT**，先试手机摄像头，或按 [Meta 的说明](https://github.com/meta/meta-wearables-dat-ios)连接眼镜。
4. 要用 Live，在 **Live → 连接** 里填入[中转地址和口令](relay/README.md)或 OpenAI API 密钥。

</details>

**Live 为实验功能，单独计费。** 声音和分享的画面会传给 OpenAI。戴眼镜通话还没完整实测。要确保停止分享画面，请直接结束通话。

[Live 说明](docs/live.md) · [MIT 许可](LICENSE) · [第三方声明](NOTICE.md)
