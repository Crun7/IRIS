import XCTest

@MainActor
final class UserJourney: XCTestCase {
    let app = XCUIApplication()
    func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(zh-Hans,en)", "-AppleLocale", "zh_CN"] + flags
        app.launch()
    }
    func snap(_ name: String) {
        Thread.sleep(forTimeInterval:0.6)
        let pic = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        pic.name = name
        pic.lifetime = .keepAlways
        add(pic)
    }
    func tap(_ id:String) {
        let element = app.buttons[id]
        XCTAssertTrue(element.waitForExistence(timeout:5), "Find " + id)
        element.tap()
    }
    private func launchEnglish(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages","(en,zh-Hans)","-AppleLocale","en_GB"] + flags
        app.launch()
    }

    private func enter(_ value:String, into id:String) {
        let field = app.descendants(matching:.any)[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:5))
        // The composer is auto-focused. A second tap can open the system
        // AutoFill menu over both the field and the attached excerpt.
        if id != "composerField" || !app.keyboards.firstMatch.waitForExistence(timeout:1.2) { field.tap() }
        field.typeText(value)
    }

    private func tool(_ id:String,label:String) {
        tap("wearTools")
        let item = app.descendants(matching:.any)[id].firstMatch
        if item.waitForExistence(timeout:1.8) { item.tap() }
        else { tap(label) }
    }

    func testWearToolsAndSwitchTopicsWhileCameraStaysOn() {
        launchEnglish(["--local-ui-fixture","--framing-glasses","-recentView","NO","-language","en-GB"])
        XCTAssertTrue(app.buttons["pauseCall"].waitForExistence(timeout:7))
        tap("wearTools")
        snap("wearTools")
        if app.buttons["newTopic"].exists { app.buttons["newTopic"].tap() }
        else { tap("New topic") }
        XCTAssertTrue(app.buttons["pauseCall"].waitForExistence(timeout:4))
        XCTAssertFalse(app.staticTexts["Can this fly?"].exists)
        snap("newTopic")
        tool("previousTopic",label:"Previous topic")
        XCTAssertTrue(app.staticTexts["Can this fly?"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["pauseCall"].isHittable)
        snap("previousTopic")
        tool("startLooking",label:"Look for text…")
        let input = app.alerts.firstMatch.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout:4))
        input.tap()
        input.typeText("Exit 7")
        app.alerts.firstMatch.buttons["Start looking"].tap()
        XCTAssertTrue(app.buttons["stopLooking"].waitForExistence(timeout:5))
        snap("looking")
        tap("stopLooking")
        XCTAssertTrue(app.buttons["stopLooking"].waitForNonExistence(timeout:3))
        tap("pauseCall")
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:4))
        XCTAssertFalse(app.images["previewSurface"].exists)
    }
    func testBringReplyBackAndAttachOnce() {
        launchEnglish(["--local-ui-fixture","-language","en-GB"])
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:7))
        tap("openReplies")
        XCTAssertTrue(app.buttons["dotReplyTab"].waitForExistence(timeout:5))
        snap("replies")
        enter("Lift access until 8 pm. Use the side entrance.",into:"incomingText")
        tap("useIncoming")
        XCTAssertTrue(app.buttons["readReply"].waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["stopReading"].exists)
        snap("replyReview")
        tap("attachReply")
        XCTAssertTrue(app.buttons["dropQuote"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["dropQuote"].isHittable)
        snap("quotePending")
        tap("type")
        XCTAssertTrue(app.buttons["dropQuote"].waitForExistence(timeout:5))
        snap("quoteComposer")
        enter("Where should we enter?",into:"composerField")
        tap("sendText")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'left deliberately empty'")).firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["dropQuote"].exists)
        XCTAssertTrue(app.buttons["begin"].isHittable)
        XCTAssertTrue(app.buttons["begin"].label.contains("Speak"))
        snap("afterQuote")
        tap("shareToDot")
        tap("dotReplyTab")
        XCTAssertTrue(app.buttons["forgetReply"].waitForExistence(timeout:5))
        tap("forgetReply")
        app.alerts.firstMatch.buttons["Clear"].tap()
        XCTAssertTrue(app.buttons["useIncoming"].waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["replyText"].exists)
    }
    func testChineseWearToolsAndReply() {
        launch(["--local-ui-fixture","--framing-phone","-recentView","YES","-language","zh-CN"])
        XCTAssertTrue(app.buttons["pauseCall"].waitForExistence(timeout:7))
        tap("wearTools")
        snap("wearToolsCN")
        tap("Dot 回复")
        XCTAssertTrue(app.buttons["useIncoming"].waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["useIncoming"].isEnabled)
        snap("repliesCN")
        tap("closeSheet")
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["pauseCall"].exists)
    }

    private func checkSettings(_ title:String, timeout:TimeInterval = 4) {
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout:timeout),title)
        for id in ["voiceSettings","dialogueSettings","glassesLink","accountLink","dotSettings","dataSettings"] {
            XCTAssertTrue(app.buttons[id].isHittable,id)
        }
    }

    /// Start with Chinese iOS, keep Mandarin speech, switch just the UI and
    /// verify the explicit choice on the next launch before returning to iOS.
    func testInterfaceLanguageRoundTrip() {
        let flags = ["-language","zh-CN"]
        launch(flags)
        tap("privacy")
        if app.buttons["uiLanguage-system"].exists && !app.buttons["uiLanguage-system"].isSelected {
            tap("uiLanguage-system")
        }
        checkSettings("设置")
        for name in ["system","zh-Hans","en"] {
            XCTAssertTrue(app.buttons["uiLanguage-"+name].isHittable,name)
        }
        snap("languageDefaultCN")
        tap("uiLanguage-en")
        snap("languageEnglish")
        checkSettings("Settings")
        XCTAssertTrue(app.buttons["uiLanguage-en"].isSelected)
        XCTAssertTrue(app.buttons["dialogueSettings"].label.contains("Mandarin"))
        XCTAssertTrue(app.buttons["closeSheet"].label.contains("Done"))
        XCTAssertTrue(app.buttons["voiceSettings"].label.contains("Voice"))
        tap("dialogueSettings")
        XCTAssertTrue(app.navigationBars["Conversation"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["interfaceLanguage"].exists)
        XCTAssertTrue(app.buttons["conversationLanguage"].label.contains("Mandarin"))
        snap("languageAndVoice")
        tap("closeSheet")
        XCTAssertTrue(app.buttons["demo"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["demo"].label.contains("demo"))
        XCTAssertEqual(app.buttons["privacy"].label,"Settings")
        snap("languageWelcomeEN")
        app.terminate()
        launch(flags)
        tap("privacy")
        checkSettings("Settings")
        XCTAssertTrue(app.buttons["uiLanguage-en"].isSelected)
        tap("uiLanguage-zh-Hans")
        checkSettings("设置")
        XCTAssertTrue(app.buttons["uiLanguage-zh-Hans"].isSelected)
        XCTAssertTrue(app.buttons["dialogueSettings"].label.contains("普通话"))
        tap("uiLanguage-system")
        XCTAssertTrue(app.buttons["uiLanguage-system"].isSelected)
        tap("closeSheet")
        app.terminate()
        launchEnglish()
        tap("privacy")
        checkSettings("Settings")
        XCTAssertTrue(app.buttons["uiLanguage-system"].isSelected)
        snap("languageDefaultEN")
    }

    func testLanguageKeepsActiveTextAndVoiceChoice() {
        launchEnglish(["--local-ui-fixture","-language","en-GB","-playbackMultiplier","1.50"])
        tap("type")
        enter("Which platform is it?",into:"composerField")
        tap("sendText")
        let text = app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'left deliberately empty'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout:6))
        tap("settings")
        tap("uiLanguage-zh-Hans")
        snap("languageChinese")
        checkSettings("设置")
        XCTAssertTrue(app.buttons["voiceSettings"].label.contains("1.50"))
        XCTAssertTrue(app.buttons["dialogueSettings"].label.contains("英式英语"))
        tap("closeSheet")
        XCTAssertTrue(text.waitForExistence(timeout:4))
        XCTAssertTrue(app.staticTexts["Which platform is it?"].exists)
        XCTAssertEqual(app.buttons["settings"].label,"设置")
        tap("settings")
        tap("dialogueSettings")
        tap("interfaceLanguage")
        tap("跟随系统")
        XCTAssertTrue(app.navigationBars["Conversation"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["conversationLanguage"].label.contains("English"))
        tap("closeSheet")
        XCTAssertTrue(text.waitForExistence(timeout:4))
        XCTAssertEqual(app.buttons["settings"].label,"Settings")
    }

    private func chooseInput(_ id:String,label:String) {
        tap("inputSelector")
        let item = app.descendants(matching:.any)[id].firstMatch
        if item.waitForExistence(timeout:1.2) { item.tap() } else { tap(label) }
    }

    func testHomeAndThreeLocalChecks() {
        launch()
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:6))
        XCTAssertTrue(app.buttons["openDot"].isHittable)
        XCTAssertTrue(app.buttons["shareToDot"].isHittable)
        XCTAssertTrue(app.buttons["openReplies"].isHittable)
        XCTAssertFalse(app.buttons["inputSelector"].exists)
        XCTAssertFalse(app.buttons["source-voice"].exists)
        snap("guestHome")
        tap("testAudio")
        let tabs = ["glasses","phone","voice"].map { app.buttons["testSource-"+$0] }
        XCTAssertTrue(tabs[0].waitForExistence(timeout:6))
        XCTAssertTrue(tabs[0].isSelected)
        XCTAssertLessThan(tabs[0].frame.midX,tabs[1].frame.midX)
        XCTAssertLessThan(tabs[1].frame.midX,tabs[2].frame.midX)
        XCTAssertTrue(app.buttons["connectTestGlasses"].exists)
        snap("testGlasses")
        tabs[1].tap()
        XCTAssertTrue(tabs[1].isSelected)
        XCTAssertTrue(app.buttons["beginTest"].isHittable)
        snap("testPhone")
        tabs[2].tap()
        XCTAssertTrue(tabs[2].isSelected)
        XCTAssertTrue(app.staticTexts["声纹"].exists || app.staticTexts.containing(NSPredicate(format:"label CONTAINS '声纹'")).firstMatch.exists)
        XCTAssertFalse(app.images["previewSurface"].exists)
        snap("testVoice")
        tap("closeSheet")
        tap("shareToDot")
        XCTAssertTrue(app.buttons["shareDot"].waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["shareDot"].isEnabled)
    }

    func testAssistantHomeAndInputMenu() {
        launchEnglish(["--local-ui-fixture","-configuredDotShortcut","YES","-dotShortcut","fixture"])
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:6))
        XCTAssertTrue(app.buttons["openDot"].isHittable)
        XCTAssertTrue(app.buttons["inputSelector"].isHittable)
        XCTAssertEqual(app.buttons["inputSelector"].value as? String,"Voice only")
        snap("agentHomeEN")
        tap("inputSelector")
        snap("inputsEN")
        let glasses = app.buttons["Glasses view"]
        let phone = app.buttons["Phone view"]
        let voice = app.buttons["Voice only"]
        XCTAssertTrue(phone.waitForExistence(timeout:4))
        XCTAssertLessThan(glasses.frame.midY,phone.frame.midY)
        XCTAssertLessThan(phone.frame.midY,voice.frame.midY)
        phone.tap()
        XCTAssertEqual(app.buttons["inputSelector"].value as? String,"Phone view")
        XCTAssertFalse(app.images["previewSurface"].exists)
        XCTAssertFalse(app.buttons["pauseCall"].exists)
        snap("selectedPhone")
        chooseInput("source-voice",label:"Voice only")
        tap("type")
        enter("Which exit?",into:"composerField")
        snap("beforeSending")
        tap("sendText")
        snap("afterSending")
        let answer = app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'left deliberately empty'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout:6))
        tap("agentHome")
        XCTAssertTrue(app.buttons["returnToChat"].waitForExistence(timeout:4))
        snap("agentReturn")
        tap("shareToDot")
        XCTAssertTrue(app.buttons["shareDot"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["shareDot"].isEnabled)
        tap("closeSheet")
        tap("returnToChat")
        XCTAssertTrue(answer.waitForExistence(timeout:4))
        tap("shareToDot")
        XCTAssertTrue(app.buttons["shareDot"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["shareDot"].isEnabled)
    }

    func testSettingsAtLargerTextSize() {
        launch(["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryXXXL"])
        tap("privacy")
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["voiceSettings"].exists)
        XCTAssertTrue(app.buttons["interfaceLanguage"].exists || app.buttons["uiLanguage-en"].exists)
        snap("largeTextSettings")
    }

    func testEnglishFirstRunAndSettings() {
        launchEnglish()
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["demo"].label.contains("demo"))
        snap("englishWelcome")
        tap("testAudio")
        XCTAssertTrue(app.buttons["testSource-glasses"].waitForExistence(timeout:6))
        tap("testSource-voice")
        XCTAssertTrue(app.buttons["testSource-voice"].isSelected)
        XCTAssertTrue(app.buttons["beginTest"].isHittable)
        snap("englishVoice")
        tap("closeSheet")
        tap("openDot")
        XCTAssertTrue(app.buttons["dotCall"].waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format:"label CONTAINS[c] 'mydot'")).firstMatch.exists)
        snap("englishDotSetup")
        tap("dotShareTab")
        XCTAssertTrue(app.buttons["shareDot"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["shareDot"].isEnabled)
        tap("closeSheet")
        tap("privacy")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5))
        for id in ["voiceSettings","dialogueSettings","accountLink","glassesLink","dotSettings","dataSettings"] {
            XCTAssertTrue(app.buttons[id].isHittable,id)
        }
        XCTAssertTrue(app.buttons["dialogueSettings"].label.contains("English"))
        snap("englishSettings")
        tap("dialogueSettings")
        XCTAssertTrue(app.buttons["conversationLanguage"].waitForExistence(timeout:5))
        snap("englishSpeech")
    }

    func testEnglishContextAndEditableTask() {
        launchEnglish(["--local-ui-fixture","-language","en-GB"])
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:8))
        snap("englishHome")
        for question in ["What is negative space?", "Can you give an example?"] {
            tap("type")
            enter(question,into:"composerField")
            tap("sendText")
            XCTAssertTrue(app.buttons["sendText"].waitForNonExistence(timeout:5))
            let current = app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@",question)).firstMatch
            XCTAssertTrue(current.waitForExistence(timeout:6))
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'left deliberately empty'")).firstMatch.waitForExistence(timeout:6))
        }
        let askDot = app.buttons["shareToDot"]
        XCTAssertTrue(askDot.wait(for:\.isHittable,toEqual:true,timeout:5))
        snap("englishChat")
        askDot.tap()
        let quote = app.descendants(matching:.any)["dotQuote"].firstMatch
        XCTAssertTrue(quote.waitForExistence(timeout:5))
        XCTAssertTrue((quote.value as? String)?.contains("an example") == true)
        XCTAssertFalse((quote.value as? String)?.contains("negative space?") == true)
        enter("Check the original source",into:"dotDraft")
        tap("dotContext")
        tap("Up to 3 turns")
        XCTAssertTrue((quote.value as? String)?.contains("negative space?") == true)
        let task = app.descendants(matching:.any)["dotDraft"].firstMatch
        XCTAssertTrue((task.value as? String)?.contains("original source") == true)
        snap("englishDotDraft")
        tap("removeContext")
        XCTAssertTrue(quote.waitForNonExistence(timeout:4))
        XCTAssertTrue((task.value as? String)?.contains("original source") == true)
        XCTAssertTrue(app.buttons["shareDot"].isEnabled)
        // Only present and dismiss Apple's chooser in the test simulator.
        // Never select a recipient, extension or activity.
        tap("shareDot")
        let sheet = app.otherElements["ActivityListView"].firstMatch
        if sheet.waitForExistence(timeout:2) {
            sheet.swipeDown()
        } else {
            let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.35))
            let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.97))
            start.press(forDuration:0.1,thenDragTo:end)
        }
        XCTAssertTrue(task.waitForExistence(timeout:4))
        XCTAssertTrue((task.value as? String)?.contains("original source") == true)
        tap("dotVoiceTab")
        tap("dotShareTab")
        XCTAssertTrue((task.value as? String)?.contains("original source") == true)
        tap("closeSheet")
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:5))
    }

    func testEnglishGlassesAndPrivateFrame() {
        launchEnglish(["--local-ui-fixture","--framing-glasses","-language","en-US"])
        XCTAssertTrue(app.buttons["pauseCall"].waitForExistence(timeout:6))
        snap("englishGlasses")
        tap("shareToDot")
        let include = app.switches["dotPhoto"].firstMatch
        XCTAssertTrue(include.waitForExistence(timeout:6))
        XCTAssertEqual(include.value as? String,"0")
        XCTAssertTrue(app.buttons["shareDot"].isHittable)
        snap("englishDotPhoto")
        tap("dotPreview")
        XCTAssertTrue(app.images["dotFullPhoto"].waitForExistence(timeout:4))
        tap("dotPreview")
        if include.switches.firstMatch.exists { include.switches.firstMatch.tap() } else { include.tap() }
        XCTAssertEqual(include.value as? String,"1")
        tap("removeContext")
        XCTAssertEqual(include.value as? String,"0")
        XCTAssertFalse(app.buttons["shareDot"].isEnabled)
        tap("closeSheet")
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:6))
    }

    func testSilentAvailabilityDoesNotOpenAccountOrCapture() {
        launch(["--check-recognition"])
        for locale in ["zh-CN","zh-HK","en-GB","en-US"] {
            XCTAssertTrue(app.staticTexts[locale].waitForExistence(timeout:12))
        }
        XCTAssertFalse(app.buttons["beginTest"].exists)
        XCTAssertFalse(app.buttons["begin"].exists)
        XCTAssertFalse(app.buttons["privacy"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testSpeechModelsAndLocalTestEntry() {
        launch(["-iris.recognition.mandarin","system","-language","zh-CN"])
        tap("privacy")
        tap("dialogueSettings")
        tap("recognitionSettings")
        let system = app.buttons["recognition-system"]
        XCTAssertTrue(system.waitForExistence(timeout:5))
        XCTAssertTrue(system.isSelected)
        for name in ["senseVoice","paraformer"] {
            XCTAssertTrue(app.buttons["recognition-"+name].isHittable)
        }
        XCTAssertFalse(app.buttons["recognition-parakeet"].exists)
        XCTAssertFalse(app.buttons["recognition-base"].exists)
        snap("whisperCN")
        tap("recognition-senseVoice")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout:5))
        XCTAssertTrue(app.alerts.firstMatch.staticTexts.containing(NSPredicate(format:"label CONTAINS 'Hugging Face'")).firstMatch.exists)
        snap("modelConsent")
        app.alerts.firstMatch.buttons["取消"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout:4))
        XCTAssertTrue(system.isSelected)
        XCTAssertFalse(app.progressIndicators["recognitionDownload"].exists)
        tap("recognitionTest")
        XCTAssertTrue(app.buttons["testSource-voice"].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["testSource-voice"].isSelected)
        XCTAssertTrue(app.buttons["beginTest"].isHittable)
        XCTAssertFalse(app.buttons["takeDotPicture"].exists)
        snap("dictationCheck")
    }

    func testEnglishModelConsentOnlyOnExplicitTap() {
        launchEnglish(["-iris.recognition.english","system","-language","en-GB"])
        tap("privacy")
        tap("dialogueSettings")
        tap("recognitionSettings")
        XCTAssertTrue(app.buttons["recognition-parakeet"].waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["recognition-paraformer"].exists)
        XCTAssertFalse(app.buttons["recognition-senseVoice"].exists)
        XCTAssertTrue(app.buttons["recognition-system"].isSelected)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        snap("whisperEN")
        tap("moreRecognition")
        app.swipeUp()
        snap("multilingual")
        XCTAssertTrue(app.buttons["recognition-small"].waitForExistence(timeout:4))
        if !app.buttons["recognition-base"].isHittable { app.swipeUp() }
        tap("recognition-base")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout:4))
        app.alerts.firstMatch.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["recognition-system"].isSelected)
        XCTAssertFalse(app.buttons["cancelRecognitionDownload"].exists)
    }

    func testCantoneseChoicesIndependentOfInterface() {
        launchEnglish(["-iris.recognition.cantonese","system","-language","zh-HK"])
        tap("privacy")
        tap("dialogueSettings")
        tap("recognitionSettings")
        XCTAssertTrue(app.buttons["recognition-senseVoice"].waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["recognition-paraformer"].exists)
        XCTAssertFalse(app.buttons["recognition-parakeet"].exists)
        XCTAssertTrue(app.buttons["recognition-system"].isSelected)
        XCTAssertTrue(app.buttons["recognition-senseVoice"].label.contains("Cantonese"))
        snap("cantoneseEN")
    }

    func testSpeechSpeedChoices() throws {
        launch()
        tap("privacy")
        tap("voiceSettings")
        let speeds = app.segmentedControls["playbackSpeed"]
        XCTAssertTrue(speeds.waitForExistence(timeout:6))
        if !speeds.isHittable { app.swipeUp() }
        let labels = ["1.00×","1.25×","1.50×","1.75×","2.00×"]
        XCTAssertEqual(speeds.buttons.count,5)
        let original = try XCTUnwrap(labels.first { speeds.buttons[$0].isSelected })
        defer { if speeds.buttons[original].isHittable { speeds.buttons[original].tap() } }
        for name in labels {
            let choice = speeds.buttons[name]
            XCTAssertTrue(choice.isHittable,name)
            choice.tap()
            XCTAssertTrue(choice.isSelected,name)
        }
        snap("fiveSpeeds")
    }
    func testSerenaDefaultsAndLockScreenExplanation() {
        launch(["--serena-settings","-serena","YES","-playbackMultiplier","1.25"])
        tap("privacy")
        tap("voiceSettings")
        let speeds = app.segmentedControls["playbackSpeed"]
        XCTAssertTrue(speeds.waitForExistence(timeout:5))
        XCTAssertTrue(speeds.buttons["1.25×"].isSelected)
        XCTAssertTrue(app.buttons["voiceEngine"].exists)
        snap("serenaSettings")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS '锁屏后暂停'")).firstMatch.waitForExistence(timeout:4))
        XCTAssertFalse(app.switches["锁屏或切换应用后继续"].exists)
    }
    func testOfflineVerificationDoesNotBeginRecordingOrCallGPT() {
        launch(["--check-serena"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS '静音检查'")).firstMatch.waitForExistence(timeout:6))
        XCTAssertTrue(app.buttons["进入 Iris"].waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["continueGPT"].exists)
        app.buttons["进入 Iris"].tap()
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:6))
    }
    func testAwareAndHotspotChoices() {
        launch(["--pairing-fixture"])
        XCTAssertTrue(app.staticTexts["awareCode"].waitForExistence(timeout:6))
        tap("confirmAware")
        XCTAssertTrue(app.staticTexts["等待系统配对…"].waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["confirmAware"].exists)
        tap("stopAware")
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:5))
        launch(["--pairing-fixture","--pairing-sheet"])
        XCTAssertTrue(app.staticTexts["awareCode"].waitForExistence(timeout:6))
        tap("useHotspot")
        XCTAssertTrue(app.staticTexts["正在切换到眼镜热点…"].waitForExistence(timeout:4))
        tap("stopAware")
        // Returning from cancelled pairing keeps the active glasses check.
        // This fixture has no registration. Nothing can start its camera.
        XCTAssertTrue(app.buttons["connectTestGlasses"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["testSource-glasses"].isSelected)
        XCTAssertFalse(app.buttons["beginTest"].exists)
        tap("testSource-voice")
        XCTAssertTrue(app.buttons["beginTest"].waitForExistence(timeout:5))
    }
    func testWidePreviewAndFullFrame() {
        #if targetEnvironment(simulator)
        let hinge=XCUIDevice.shared.hinge
        let old=hinge?.angle
        defer { if let old { hinge?.angle=old } }
        hinge?.angle=0
        for source in ["glasses","phone"] {
            launch(["--local-ui-fixture","--framing-"+source,"-configuredDotShortcut","YES","-dotShortcut","mydot"])
            let button = app.buttons["toggleFraming"]
            XCTAssertTrue(button.waitForExistence(timeout:7))
            let image = app.descendants(matching:.any)["previewSurface"]
            XCTAssertTrue(image.waitForExistence(timeout:5))
            XCTAssertEqual(image.frame.width/image.frame.height,4.0/3,accuracy:0.04)
            snap(source+"Wide")
            XCTAssertTrue(app.buttons["pauseCall"].isHittable)
            let response = app.staticTexts.containing(NSPredicate(format:"label CONTAINS '花园装饰'")).firstMatch
            XCTAssertTrue(response.isHittable)
            button.tap()
            XCTAssertTrue(app.buttons["toggleFraming"].waitForExistence(timeout:3))
            snap(source+"Full")
            XCTAssertEqual(image.frame.width/image.frame.height,9.0/16,accuracy:0.04)
            XCTAssertTrue(app.buttons["pauseCall"].isHittable)
            app.buttons["toggleFraming"].tap()
            snap(source+"Return")
            XCTAssertEqual(image.frame.width/image.frame.height,4.0/3,accuracy:0.04)
            if let hinge, source == "glasses" {
                hinge.angle = .pi
                snap("glassesUnfolded")
                XCTAssertTrue(app.buttons["pauseCall"].isHittable)
                XCTAssertTrue(app.buttons["toggleFraming"].isHittable)
                hinge.angle = 0
            }
        }
        #endif
    }
    func testLocationOptionsDoNotAskForRealLocation() {
        launch(["--local-ui-fixture","-locationMode","automatic"])
        tap("settings")
        tap("dataSettings")
        let picker = app.segmentedControls["locationMode"]
        XCTAssertTrue(picker.waitForExistence(timeout:6))
        XCTAssertEqual(picker.buttons.count,3)
        XCTAssertTrue(picker.buttons["自动"].isSelected)
        for choice in ["始终","关闭","自动"] {
            picker.buttons[choice].tap()
            XCTAssertTrue(picker.buttons[choice].isSelected)
            if choice == "始终" {
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS '每次提问'")).firstMatch.waitForExistence(timeout:3))
                snap("locationAlways")
            }
        }
        tap("closeSheet")
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:5))
    }

    func testShortSettingsAndProvisionedDot() {
        launch(["--local-ui-fixture","--serena-settings","-serena","YES","-playbackMultiplier","1.25",
                "-configuredDotShortcut","YES","-dotShortcut","mydot"])
        tap("settings")
        for id in ["voiceSettings","dialogueSettings","accountLink","glassesLink","dotSettings","dataSettings"] {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout:4))
            XCTAssertTrue(app.buttons[id].isHittable)
        }
        XCTAssertFalse(app.sliders.firstMatch.exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format:"label CONTAINS '钥匙串'")).firstMatch.exists)
        snap("settingsReady")
        tap("dotSettings")
        XCTAssertTrue(app.buttons["dotCall"].waitForExistence(timeout:4))
        XCTAssertTrue(app.switches["voiceDot"].exists)
        snap("dotReady")
        tap("closeSheet")
        XCTAssertTrue(app.buttons["openDot"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["shareToDot"].exists)
        // Simulators never open the Shortcuts app. Verify failed launch recovery.
        tap("openDot")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS '没能打开快捷指令'")).firstMatch.waitForExistence(timeout:5))
    }
    func testFirstRun() {
        launch()
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:8))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format:"label CONTAINS '钥匙串'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Iris"].waitForExistence(timeout:3))
        snap("welcome")
        tap("demo")
        tap("nextDemo")
        XCTAssertTrue(app.staticTexts["看见什么了？"].waitForExistence(timeout:5))
        snap("first")
        tap("nextDemo")
        XCTAssertTrue(app.staticTexts["跟刚才比，哪里变了？"].waitForExistence(timeout:4))
        snap("comparison")
        tap("nextDemo")
        XCTAssertTrue(app.staticTexts["向右。"].waitForExistence(timeout:5))
        tap("nextDemo")
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:6))
        tap("testAudio")
        tap("testSource-voice")
        XCTAssertTrue(app.buttons["beginTest"].waitForExistence(timeout:4))
        snap("diagnostics")
        tap("closeSheet")
        tap("privacy")
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout:5))
        snap("settings")
        tap("glassesLink")
        XCTAssertTrue(app.navigationBars["眼镜"].waitForExistence(timeout:5))
        tap("setupSteps")
        let personal = app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'Team → Members'")).firstMatch
        XCTAssertTrue(personal.waitForExistence(timeout:5))
        snap("glasses")
        app.swipeUp()
        XCTAssertTrue(app.buttons["registerGlasses"].waitForExistence(timeout:5))
        let help = app.buttons.containing(NSPredicate(format:"label CONTAINS '提示无法连接'")).firstMatch
        XCTAssertTrue(help.waitForExistence(timeout:5))
        help.tap()
        app.swipeUp()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'Pending'")).firstMatch.waitForExistence(timeout:5))
        snap("glassesHelp")
    }
    func testDuoHinge() throws {
        #if targetEnvironment(simulator)
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("Requires a Duo simulator") }
        let original = hinge.angle
        defer { hinge.angle = original }
        hinge.angle = 0
        launch()
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:8))
        snap("outside")
        tap("demo")
        tap("nextDemo")
        snap("outsideDemo")
        hinge.angle = .pi
        XCTAssertTrue(app.staticTexts["看见什么了？"].waitForExistence(timeout:8))
        tap("nextDemo")
        snap("insideDemo")
        tap("exitDemo")
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:8))
        snap("inside")
        hinge.angle = .pi / 2
        tap("testAudio")
        snap("foldedTest")
        tap("closeSheet")
        #endif
    }
    func testDotWithoutGPTLogin() throws {
        launch()
        tap("openDot")
        XCTAssertTrue(app.buttons["dotCall"].waitForExistence(timeout:4))
        snap("dotStart")
        tap("dotShareTab")
        XCTAssertTrue(app.buttons["shareDot"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["shareDot"].isEnabled)
        XCTAssertTrue(app.buttons["dotCamera-glasses"].exists)
        XCTAssertTrue(app.buttons["dotCamera-phone"].exists)
        snap("emptyDot")
        tap("dotVoiceTab")
        tap("dotCall")
        XCTAssertTrue(app.textFields["shortcutName"].waitForExistence(timeout:4))
        snap("dotHelp")
        tap("closeSheet")
        XCTAssertTrue(app.buttons["continueGPT"].waitForExistence(timeout:5))
    }
    func testLocalChat() throws {
        #if targetEnvironment(simulator)
        let hinge = XCUIDevice.shared.hinge
        let original = hinge?.angle
        defer { if let original { hinge?.angle = original } }
        hinge?.angle = 0
        launch(["--local-ui-fixture"])
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:10))
        snap("answerHome")
        chooseInput("source-phone",label:"手机视野")
        snap("phoneReady")
        chooseInput("source-voice",label:"仅语音")
        tap("type")
        let text = app.textViews["composerField"].firstMatch
        if text.waitForExistence(timeout:2) {
            text.tap()
            text.typeText("What is negative space?")
        } else {
            let input = app.textFields["composerField"].firstMatch
            XCTAssertTrue(input.waitForExistence(timeout:2))
            input.tap()
            input.typeText("What is negative space?")
        }
        tap("sendText")
        let answer = app.staticTexts.containing(NSPredicate(format:"label CONTAINS '有意留下的空处'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout:10))
        snap("textAnswer")
        tap("settings")
        tap("accountLink")
        tap("signOut")
        XCTAssertTrue(app.buttons["先保存并继续"].waitForExistence(timeout:5))
        snap("leaveAccount")
        tap("取消")
        tap("closeSheet")
        XCTAssertTrue(answer.waitForExistence(timeout:5))
        hinge?.angle = .pi
        tap("history")
        snap("history")
        tap("saveSession")
        tap("保存")
        XCTAssertTrue(app.buttons["loadSession"].firstMatch.waitForExistence(timeout:5))
        snap("saved")
        tap("closeSheet")
        snap("unfolded")
        tap("end")
        tap("结束并清除")
        snap("afterEnd")
        XCTAssertTrue(answer.waitForNonExistence(timeout:4))
        XCTAssertTrue(app.staticTexts["我的助手"].waitForExistence(timeout:4))
        tap("history")
        let row = app.buttons["loadSession"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout:6))
        row.tap()
        XCTAssertTrue(answer.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["begin"].waitForExistence(timeout:5))
        snap("restored")
        tap("shareToDot")
        XCTAssertTrue(app.buttons["shareDot"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["shareDot"].isEnabled)
        snap("dotDraft")
        tap("closeSheet")
        tap("end")
        tap("结束并清除")
        tap("history")
        XCTAssertTrue(row.waitForExistence(timeout:5))
        row.swipeLeft()
        tap("删除")
        let confirm = app.alerts.firstMatch.buttons["删除"]
        XCTAssertTrue(confirm.waitForExistence(timeout:5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["已删除本机副本"].waitForExistence(timeout:5))
        tap("closeSheet")
        #endif
    }
}
