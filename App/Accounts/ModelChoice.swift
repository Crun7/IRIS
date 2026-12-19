import Foundation

struct InferenceChoice: Codable, Sendable, Equatable, Hashable {
    let model:String
    let effort:String?
    var label:String { model + " · " + (effort ?? String(iris:"Model default")) }
}

enum ModelChoice {
    static let preferred = ["gpt-6.1-terra","gpt-6.2-sol","gpt-6.1-sol","gpt-6-luna","gpt-5.6-luna","gpt-5.4-mini"]
    static func options(for model:ChatModel) -> [String] {
        let allowed = ["none","minimal","low","medium","high","xhigh","max"]
        if let advertised = model.efforts {
            return allowed.filter { advertised.contains($0) && !($0 == "none" && model.slug.contains("-sol")) }
        }
        switch model.slug {
        case "gpt-6.1-terra","gpt-6-luna": return ["none","low","medium","high","xhigh","max"]
        case "gpt-6.2-sol","gpt-6.1-sol","gpt-6.2-astra","gpt-6.3-astra": return ["low","medium","high"]
        case "gpt-5.4-mini","gpt-5.5","gpt-5.6-luna": return ["low","medium","high"]
        default: return []
        }
    }
    static func nominal(_ model:ChatModel) -> InferenceChoice {
        let levels = options(for:model)
        let effort = ["low","minimal","none"].first { levels.contains($0) }
        return InferenceChoice(model:model.slug,effort:effort)
    }
    static func applicable(_ choice:InferenceChoice, to models:[ChatModel], vision:Bool = true) -> Bool {
        guard let model = models.first(where:{$0.slug == choice.model}), !vision || model.canSee else { return false }
        return choice.effort.map { options(for:model).contains($0) } ?? true
    }
    static func best(_ models:[ChatModel], measured:InferenceChoice? = nil) -> InferenceChoice? {
        if let measured, applicable(measured,to:models) { return measured }
        let visual = models.filter { $0.canSee && $0.slug.hasPrefix("gpt-") }
        for name in preferred {
            if let hit = visual.first(where:{$0.slug == name}) { return nominal(hit) }
        }
        return (visual.first(where:{$0.input_modalities?.contains("image")==true}) ?? visual.first ?? models.first).map(nominal)
    }
}
