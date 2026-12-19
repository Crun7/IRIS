#!/usr/bin/env python3
"""Check both clean Release builds and the actual app before an in-place update."""
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import hashlib

FIELD_FIXTURES={
    "Field1847.jpg":"fcb200606f166129c2c235db03253a64c514bca6995e42a1ff48c59d5ec93348",
    "Field2907.jpg":"2b6c25edb6b043b3a2e24d85ff0fcbc91ac3507a97acaade337a9e8cf95f0e2c"
}

def expected_release():
    config=(Path(__file__).resolve().parents[1]/"Config/Base.xcconfig").read_text()
    return (re.search(r"(?m)^MARKETING_VERSION\s*=\s*([0-9.]+)$",config)[1],
            re.search(r"(?m)^CURRENT_PROJECT_VERSION\s*=\s*([0-9]+)$",config)[1])

def validate_field_fixtures(app):
    if (not (app/"Field-Credits.txt").is_file() or
            any(not (app/name).is_file() or hashlib.sha256((app/name).read_bytes()).hexdigest()!=sha
                for name,sha in FIELD_FIXTURES.items())):
        raise SystemExit("两张公开测试图或署名不匹配，已停止。")

ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/".local/Derived/Build/Products/Release-iphoneos/Iris.app"

def require(test,msg):
    if not test:
        raise SystemExit("产物检查未通过 · "+msg)

def verify_languages(app):
    """Read the compiled tables. XcodeGen can flatten a lone language into the bundle root."""
    def read(lang,table):
        path=app/(lang+".lproj")/(table+".strings")
        require(path.is_file(),f"缺少 {lang} {table}")
        return plistlib.loads(path.read_bytes())
    require(plistlib.loads((app/"Info.plist").read_bytes())["CFBundleDevelopmentRegion"]=="en","英文回退配置异常")
    en=read("en","InfoPlist")
    zh=read("zh-Hans","InfoPlist")
    keys={"NSLocationWhenInUseUsageDescription","NSBluetoothAlwaysUsageDescription",
          "NSBluetoothPeripheralUsageDescription","NSMicrophoneUsageDescription",
          "NSSpeechRecognitionUsageDescription","NSCameraUsageDescription","NSLocalNetworkUsageDescription"}
    require(keys<=en.keys() and keys<=zh.keys() and all(en[k] and zh[k] and en[k]!=zh[k] for k in keys),
            "权限说明未覆盖中英文")
    shortcuts=read("en","AppShortcuts")
    chinese=read("zh-Hans","AppShortcuts")
    require(len(shortcuts)>=1 and shortcuts.keys()==chinese.keys() and
            all(v.count("$"+"{applicationName}")==1 for v in [*shortcuts.values(),*chinese.values()]),"Siri 口令未匹配")
    require(read("en","Localizable").get("Call %@")=="Call %@","缺少英文通话入口")
    table=read("zh-Hans","Localizable")
    require(table.get("Ask Dot")=="交给 Dot" and table.get("Settings")=="设置","缺少中文入口")
    require(table.get("App language")=="界面语言" and table.get("Follow system")=="跟随系统","界面语言选项缺失")
    fields=re.compile(r"%(?:\d+\$)?(?:\.\d+)?(?:lld|d|f|@)")
    for key,value in table.items():
        require(value and fields.findall(key)==fields.findall(value),"翻译占位符不一致 · "+key)
    for root in [ROOT/"App", ROOT/"Sources"/"IrisCore"]:
        for path in root.rglob("*.swift"):
            for key in re.findall(r'String\((?:iris|localized):\s*"([^"]+)"',path.read_text()):
                require(key in table,"缺少中文文案 · "+key)
    actions=(app/"Metadata.appintents"/"extract.actionsdata").read_bytes()
    require(b"BringTextToIris" in actions and b"StartIris" in actions,"找不到带回文字或开启对话的快捷指令动作")
    require(not (app/"metro.jpg").exists() and not (app/"clock.jpg").exists(),"本地文字识别测试图片进入应用")
    print("双语资源核验通过 ·",len(table),"条中文文案",len(keys),"项权限",len(shortcuts),"条 Siri 口令 · 2 项快捷指令动作")

def verify(mode,app=APP):
    require(mode in ("phone","wifi"),"需要指定 phone 或 wifi")
    info=plistlib.loads((app/"Info.plist").read_bytes())
    require(info["CFBundleDisplayName"]=="Iris","名称错误")
    require(info["CFBundleIdentifier"]!="com.example.iris.sandbox","测试标识")
    require(info["CFBundleShortVersionString"]==re.search(r"(?m)^MARKETING_VERSION\s*=\s*([0-9.]+)$",(ROOT/"Config/Base.xcconfig").read_text())[1],"版本错误")
    require(info["CFBundleVersion"]==expected_release()[1],"构建号错误")
    validate_field_fixtures(app)
    verify_languages(app)
    require(info["UIAppFonts"]==["IrisSerif.ttf"] and (app/"IrisSerif.ttf").stat().st_size>50000 and
            (app/"NotoSerifSC-OFL.txt").exists(),"字体或授权缺失")
    require((app/"OpenPlanCore-LICENSE.txt").is_file(),"OpenPlanCore 使用声明缺失")
    require(info["MWDAT"]["Analytics"]["OptOut"] is True,"SDK 分析未关闭")
    require(info["MWDAT"]["AppLinkURLScheme"]=="iris-dat://" and
            "iris-dat" in info["CFBundleURLTypes"][0]["CFBundleURLSchemes"],"眼镜授权回调不一致")
    require((app/"default.metallib").is_file() and (app/"default.metallib").stat().st_size>200000 and
            (app/"Vocello-LICENSE.txt").exists() and (app/"Serena-NOTICE.txt").exists(),
            "本机声音引擎、着色器或许可缺失")
    require((app/"Whisper-NOTICES.txt").is_file() and not list(app.rglob("ggml-*.bin")),"Whisper 许可或语音模型隔离异常")
    require((app/"CoreML-NOTICES.txt").is_file() and not list(app.rglob("*.mlmodelc")) and
            not list(app.rglob("*.mlpackage")),"Core ML 许可或按需下载隔离异常")
    require(not list(app.rglob("*.safetensors")) and not list(app.rglob("*.metal")),"不应将原始模型或着色器源码带入应用")
    require(info["UIUserInterfaceStyle"]=="Light","外观错误")
    require(info.get("NSMicrophoneUsageDescription") and info.get("NSSpeechRecognitionUsageDescription") and
            info.get("NSBluetoothAlwaysUsageDescription") and info.get("NSCameraUsageDescription"),"缺少权限说明")
    require("audio" in info["UIBackgroundModes"],"缺少通话模式")
    require(info.get("NSLocationWhenInUseUsageDescription") and
            "location" not in info["UIBackgroundModes"] and
            "NSLocationAlwaysAndWhenInUseUsageDescription" not in info and
            "NSLocationAlwaysUsageDescription" not in info,"定位必须限于使用期间")
    if mode=="phone":
        require(info.get("UISupportedExternalAccessoryProtocols")==["com.meta.ar.wearable"] and
                "external-accessory" in info["UIBackgroundModes"],"蓝牙传输配置错误")
    else:
        require("UISupportedExternalAccessoryProtocols" not in info and "external-accessory" not in info["UIBackgroundModes"]
                and info.get("NSLocalNetworkUsageDescription") and info.get("NSBonjourServices"),"Wi-Fi 传输配置错误")
        ent=plistlib.loads((ROOT/"Config/WiFi.entitlements").read_bytes())
        require(ent.get("com.apple.developer.networking.wifi-info") and
                ent.get("com.apple.developer.networking.HotspotConfiguration"),"Wi-Fi 构建缺少网络权限声明")
        require(info.get("WiFiAwareServices")=={"_meta-datax._tcp":{"Subscribable":{}}} and
                info.get("NSAccessorySetupKitSupports")==["WiFi"] and
                ent.get("com.apple.developer.wifi-aware")==["Subscribe"],"缺少 Wi-Fi Aware 接收声明")
    frameworks={x.name for x in (app/"Frameworks").glob("*.framework")}
    require(frameworks=={"MWDATCore.framework","MWDATCamera.framework","whisper.framework","WebRTC.framework"},"App 包含未预期的依赖")
    require((app/"WebRTC-LICENSE.txt").is_file() and (app/"minih264-LICENSE.txt").is_file(),"WebRTC 或 minih264 许可缺失")
    require(not list(app.rglob("*.mp4")) and not list(app.rglob("*.xctest")),"不应嵌入测试资源")
    binary=app/info["CFBundleExecutable"]
    data=binary.read_bytes()
    for text in (b"simulator-fixture",b"--local-ui-fixture",b"PreviewTransport",b"MWDATMockDevice",b"gpt-sim",b"--serena-settings",b"--pairing-fixture",b"--framing-phone",b"--framing-glasses",b"--field-check"):
        require(text not in data,"应用含仅用于模拟器的应答或依赖")
    require("arm64" in subprocess.check_output(["lipo","-archs",str(binary)],text=True).split(),"缺少 arm64")
    pin=json.loads((ROOT/"Iris.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"]
    require(any(p["identity"]=="meta-wearables-dat-ios" and p["state"]["version"]=="1.2.0" and p["state"]["revision"]=="e632f79513909cfd4e250f050fbccf0bf6392ea1" for p in pin),"SDK 版本不符")
    require(any(p["identity"]=="fluidaudio" and p["state"]["version"]=="0.18.7" and
                p["state"]["revision"]=="a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb" for p in pin),"FluidAudio 版本不符")
    print("已检查",mode,"· Release arm64 · 0.3.0 · SDK、传输、权限、文字资源和测试隔离通过")

if __name__=="__main__":
    verify(sys.argv[1])
