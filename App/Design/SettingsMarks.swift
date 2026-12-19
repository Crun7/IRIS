import SwiftUI

struct SettingDrawing:View {
    let mark:SettingMark
    @ScaledMetric(relativeTo:.body) private var side:CGFloat = 23

    init(_ mark:SettingMark) { self.mark = mark }

    var body:some View {
        Canvas { context, size in
            let unit = min(size.width,size.height)/24
            context.withCGContext { pen in
                pen.saveGState()
                pen.scaleBy(x:unit,y:unit)
                OpticalDrawing(pen:pen).setting(mark)
                pen.restoreGState()
            }
        }
        .frame(width:min(side,30),height:min(side,30))
        .accessibilityHidden(true)
    }
}

private extension InterfaceLanguage {
    var label:String {
        switch self {
        case .system: String(iris:"Follow system")
        case .chinese: "简体中文"
        case .english: "English"
        }
    }
}

struct InterfaceLanguageControl: View {
    @EnvironmentObject private var prefs:Preferences
    @Environment(\.dynamicTypeSize) private var textSize
    var compact:Bool = false

    var body:some View {
        if compact || textSize.isAccessibilitySize {
            picker
        } else {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) {
                    SettingDrawing(.language)
                    ForEach(InterfaceLanguage.allCases,id:\.self) { option in
                        if option != .system { Spacer(minLength:0) }
                        button(option).fixedSize(horizontal:true,vertical:false)
                    }
                }
                picker
            }
        }
    }

    private func button(_ option:InterfaceLanguage) -> some View {
        let selected = prefs.interfaceLanguage == option
        return Button {
            prefs.interfaceLanguage = option
        } label: {
            Text(verbatim:option.label)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.ink : Color.subtleInk)
                .frame(minWidth:44,minHeight:44)
                .contentShape(Rectangle())
                .overlay(alignment:.bottom) { if selected { Hairline(strong:true) } }
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(Text(verbatim:option.label))
        .accessibilityHint("App language")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("uiLanguage-"+option.rawValue)
    }

    private var picker:some View {
        Picker(selection:$prefs.interfaceLanguage) {
            ForEach(InterfaceLanguage.allCases,id:\.self) { option in
                Text(verbatim:option.label).tag(option)
            }
        } label: {
            HStack(spacing:11) {
                if !compact { SettingDrawing(.language) }
                Text("App language")
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("interfaceLanguage")
    }
}
