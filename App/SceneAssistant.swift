import Foundation
import MapKit
import CoreLocation
import UIKit

struct SceneAnswer {
    var context:SceneContext?
    var local:String?
    var badge:String?
}

/// A test double can supply an in-memory location without invoking Core Location.
@MainActor protocol SceneLocator:AnyObject {
    var authorizationStatus:CLAuthorizationStatus { get }
    var location:CLLocation? { get }
    var desiredAccuracy:CLLocationAccuracy { get set }
    var distanceFilter:CLLocationDistance { get set }
    func requestWhenInUseAuthorization()
    func requestLocation()
    func startUpdatingLocation()
    func stopUpdatingLocation()
}
extension CLLocationManager: SceneLocator {}

/// Only while the user has an active conversation in the foreground. No
/// location history. Never put precise fixes or MKMapItems into GPT requests.
@MainActor final class SceneAssistant:NSObject, @preconcurrency CLLocationManagerDelegate {
    private let supplied:(any SceneLocator)?
    private let isActive: @MainActor () -> Bool
    init(locator:(any SceneLocator)? = nil,active:@escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }) {
        self.supplied = locator
        self.isActive = active
        super.init()
    }
    private lazy var manager:any SceneLocator = {
        if let supplied { return supplied }
        let value = CLLocationManager()
        value.delegate = self
        return value
    }()
    private var liveRequested = false
    private var withheld = false
    private(set) var following = false
    private var recent:(intent:SceneIntent,time:Date)?
    private var validUntil:Date?
    var mayAttach:Bool {
        guard let validUntil, Date() <= validUntil, foreground, !withheld else { return false }
        return authorized
    }
    func requestPermissionIfNeeded() {
        if foreground && manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }
    func followWhileTalking(_ enabled:Bool) {
        liveRequested = enabled
        updateTracking()
    }
    private func updateTracking() {
        let allowed = liveRequested && !withheld && foreground && authorized
        if allowed && !following {
            if accepting { manager.stopUpdatingLocation() }
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 30
            following = true
            manager.startUpdatingLocation()
        } else if !allowed && following {
            following = false
            manager.stopUpdatingLocation()
            last = nil
            validUntil = nil
        }
    }
    private var last: CLLocation?
    private var currentSearch:MKLocalSearch?
    private var directions:MKDirections?
    private var generation = UUID()
    private var target:MKMapItem?
    private var targetTime:Date?
    private var accepting = false
    private var foreground:Bool { isActive() }
    private var authorized:Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }
    func locationManager(_ manager:CLLocationManager,didUpdateLocations fixes:[CLLocation]) {
        guard accepting || following, !withheld, foreground, authorized else { return }
        last = fixes.max { $0.timestamp < $1.timestamp }
    }
    func locationManager(_ manager:CLLocationManager,didFailWithError error:Error) { accepting = false }
    func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) {
        authorizationChanged()
    }
    func authorizationChanged() {
        // The manager reports its initial .notDetermined state before the
        // permission sheet finishes. It must not cancel that first question.
        if !authorized && (manager.authorizationStatus != .notDetermined || following || accepting || last != nil) {
            cancel()
            last = nil
            target = nil
            targetTime = nil
            recent = nil
        }
        updateTracking()
    }
    func cancel() {
        generation = UUID()
        validUntil = nil
        recent = nil
        if accepting && !following { manager.stopUpdatingLocation() }
        if accepting && following {
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 30
        }
        accepting = false
        currentSearch?.cancel()
        currentSearch = nil
        directions?.cancel()
        directions = nil
    }
    func clear() {
        cancel()
        liveRequested = false
        withheld = false
        updateTracking()
        recent = nil
        last = nil
        target = nil
        targetTime = nil
    }
    func openRoute() {
        guard let target, let targetTime, Date().timeIntervalSince(targetTime)<600, foreground else { return }
        target.openInMaps(launchOptions:[MKLaunchOptionsDirectionsModeKey:MKLaunchOptionsDirectionsModeWalking])
    }
    private func fix(_ position:CLLocation) -> SceneFix {
        SceneFix(latitude:position.coordinate.latitude, longitude:position.coordinate.longitude,
                 accuracy:position.horizontalAccuracy,timestamp:position.timestamp,
                 speed:position.speedAccuracy >= 0 && position.speedAccuracy < 3 ? position.speed : nil,
                 course:position.course,courseAccuracy:position.courseAccuracy,
                 altitude:position.altitude,verticalAccuracy:position.verticalAccuracy)
    }
    private func locate(_ route:Bool,tag:UUID) async throws -> CLLocation? {
        guard foreground else { return nil }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            let until = ProcessInfo.processInfo.systemUptime + 12
            while manager.authorizationStatus == .notDetermined && ProcessInfo.processInfo.systemUptime < until {
                try await Task.sleep(for:.milliseconds(100))
                if generation != tag { return nil }
            }
            for _ in 0..<15 where !foreground { try await Task.sleep(for:.milliseconds(50)) }
        }
        guard generation == tag, foreground, authorized else { return nil }
        let fresh:(CLLocation)->Bool = { pos in
            let details = self.fix(pos)
            return route ? details.walkable(at:Date()) : details.usable(at:Date())
        }
        func latest() -> CLLocation? {
            [last,manager.location].compactMap { $0 }.filter(fresh).max { $0.timestamp < $1.timestamp }
        }
        if let position = latest() { return position }
        accepting = true
        // A one-shot request is ignored when continuous updates are running.
        // Refresh a stale fix, and ask for finer accuracy only for a walk.
        if following { manager.stopUpdatingLocation() }
        manager.desiredAccuracy = route || !following ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyHundredMeters
        manager.distanceFilter = route || !following ? kCLDistanceFilterNone : 30
        if following { manager.startUpdatingLocation() } else { manager.requestLocation() }
        defer {
            if tag == generation {
                accepting = false
                if following {
                    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
                    manager.distanceFilter = 30
                } else { manager.stopUpdatingLocation() }
            }
        }
        for _ in 0..<(route ? 50 : 13) {
            try await Task.sleep(for:.milliseconds(60))
            guard generation == tag, accepting, foreground, authorized else { return nil }
            if let position = latest() { return position }
        }
        return nil
    }
    private func search(_ query:MKLocalSearch,limit:Duration) async -> [MKMapItem] {
        currentSearch = query
        let timeout = Task {
            do { try await Task.sleep(for:limit) } catch { return }
            query.cancel()
        }
        defer { timeout.cancel(); if currentSearch === query { currentSearch = nil } }
        return (try? await query.start().mapItems) ?? []
    }

    func resolve(_ text:String, mode:LocationMode,at date:Date,english:Bool = false) async throws -> SceneAnswer {
        let prior = recent.flatMap { (0...75).contains(date.timeIntervalSince($0.time)) ? $0.intent : nil }
        cancel()
        let tag = generation
        let intent = SceneIntent.classify(text,mode:mode,previous:prior)
        let route:Bool
        switch intent {
        case .route,.routeAgain: route = true
        default: route = false
        }
        // In always mode an ordinary result means the text explicitly
        // vetoes location, is sensitive, or concerns a different scene.
        withheld = mode == .always && intent == .ordinary
        if mode != .always { liveRequested = false }
        updateTracking()
        if withheld {
            last = nil
            target = nil
            targetTime = nil
            return SceneAnswer(badge:String(iris:"Location withheld"))
        }
        if intent == .ordinary { return SceneAnswer() }
        let base = SceneContext.make(intent:intent,at:date,english:english)
        guard mode != .off, intent.needsFix, foreground else {
            return route ? SceneAnswer(local:english ? "Set location to Automatic or Always in Iris, then ask for walking directions with the app open." : "请在 Iris 的位置设置中选自动或始终，在前台说出步行目的地。") : SceneAnswer(context:base)
        }
        if case .route("") = intent { return SceneAnswer(local:english ? "Which place or branch do you mean?" : "你要去的具体地名或分店叫什么？") }
        if case .routeAgain = intent, target == nil { return SceneAnswer(local:english ? "Where would you like to walk to?" : "请说出步行目的地，我再查路线。") }
        let position = try await locate(route,tag:tag)
        try Task.checkCancellation()
        let missing = SceneAnswer(context:base,badge:String(iris:"Location unavailable"))
        guard let position, tag == generation, authorized, foreground else {
            return route ? SceneAnswer(local:english ? "I couldn’t get an accurate location. Check location access for Iris or use Maps for directions." : "没有取得足够准确的当前位置。请确认 Iris 有定位权限，或打开地图查看步行路线。") : missing
        }
        let details = fix(position)
        if route {
            return try await walk(intent,from:position,tag:tag,english:english)
        }
        var names=[String]()
        if intent == .place && details.usable(at:Date(),precision:120) {
            let request = MKLocalPointsOfInterestRequest(center:position.coordinate,radius:420)
            request.pointOfInterestFilter = MKPointOfInterestFilter(including:[.landmark,.museum,.castle,.nationalPark,.publicTransport])
            let found = await search(MKLocalSearch(request:request),limit:.milliseconds(500))
            names = found.prefix(4).compactMap(\.name)
        }
        try Task.checkCancellation()
        guard tag == generation, foreground, authorized, details.usable(at:Date()) else { return missing }
        let extra = SceneContext.make(intent:intent,at:Date(),fix:details,landmarks:names,english:english)
        guard extra?.usedLocation == true else { return missing }
        validUntil = details.timestamp.addingTimeInterval(35)
        if intent.canFollowUp { recent = (intent, date) }
        return SceneAnswer(context:extra,badge:String(iris:"Approximate location · Local time"))
    }

    /// Directions are rendered locally from Apple Maps. Do not ask a model to
    /// improvise street crossings, turn directions or a destination match.
    private func walk(_ intent:SceneIntent,from origin:CLLocation,tag:UUID,english:Bool) async throws -> SceneAnswer {
        guard #available(iOS 26.0,*) else { return SceneAnswer(local:english ? "Please use Maps for walking directions on this version of iOS." : "当前版本请直接在地图里查看步行路线。") }
        let destination:MKMapItem
        var query = ""
        if case .route(let term) = intent {
            target = nil; targetTime = nil
            query = term
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = term
            request.region = MKCoordinateRegion(center:origin.coordinate,latitudinalMeters:12000,longitudinalMeters:12000)
            let found = await search(MKLocalSearch(request:request),limit:.seconds(3))
            try Task.checkCancellation()
            guard generation == tag,foreground,authorized else { throw CancellationError() }
            let near = found.filter { $0.location.distance(from:origin) < 18000 && $0.name != nil }
                .sorted { $0.location.distance(from:origin)<$1.location.distance(from:origin) }
            let exact = near.filter { $0.name?.localizedCaseInsensitiveCompare(term) == .orderedSame }
            let candidates = exact.isEmpty ? near : exact
            guard let item = candidates.first else { return SceneAnswer(local:english ? "I couldn’t find a clear match nearby. Which city, landmark or branch do you mean?" : "附近没有查到明确匹配。请补充城市、地标或分店名。") }
            if candidates.count>1 && !term.contains("最近") && !term.contains("nearest") {
                let names = candidates.prefix(2).compactMap { $0.name }.joined(separator:english ? ", " : "、")
                return SceneAnswer(local:english ? "Maps found several matches including \(names). Which street or branch do you mean?" : "地图找到多个地点，包括\(names)。请补充目的地的街道或分店名。")
            }
            destination = item
        } else if let target, let targetTime, (0...600).contains(Date().timeIntervalSince(targetTime)) {
            destination = target
        } else { return SceneAnswer(local:english ? "Where would you like to walk to?" : "请说出步行目的地，我再查路线。") }
        guard fix(origin).walkable(at:Date()) else { return SceneAnswer(local:english ? "The starting location is uncertain. Stand still and try again." : "起点定位不够准，请停稳后重新问一次。") }
        let r = MKDirections.Request()
        r.source = MKMapItem(location:origin,address:nil)
        r.destination = destination
        r.transportType = .walking
        r.requestsAlternateRoutes = false
        let task = MKDirections(request:r)
        directions = task
        let timeout = Task {
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            task.cancel()
        }
        defer { timeout.cancel(); if directions === task { directions = nil } }
        let route = try? await task.calculate().routes.first
        try Task.checkCancellation()
        guard tag == generation, foreground, authorized else { throw CancellationError() }
        guard let route, fix(origin).walkable(at:Date()), route.distance.isFinite,
              route.expectedTravelTime.isFinite, (0...30000).contains(route.distance),
              (0...86400).contains(route.expectedTravelTime) else {
            return SceneAnswer(local:english ? "I couldn’t get reliable walking directions. Check your location or try again later." : "没有取得可靠的步行路线。请核对定位或稍后再试。")
        }
        target = destination
        targetTime = Date()
        let place = destination.name ?? query
        let minutes = max(1,Int(ceil(route.expectedTravelTime/60)))
        let distance = route.distance<1000 ? "\(Int(route.distance.rounded())) 米" : String(format:"%.1f 公里",route.distance/1000)
        let first = route.steps.first { !$0.instructions.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.distance > 0 }
        if english {
            let length = route.distance < 1000 ? "\(Int(route.distance.rounded())) metres" :
                String(format:"%.1f kilometres",route.distance/1000)
            let timing = minutes == 1 ? "one minute" : "\(minutes) minutes"
            let hint = first.map { " "+String($0.instructions.prefix(90)) } ?? ""
            let answer = "It’s about \(length) to \(place), roughly \(timing) on foot." + hint
            return SceneAnswer(local:answer+" Open Maps below for the route.",badge:String(iris:"Apple Maps · Walking"))
        }
        let hint = first.map { "地图第一段提示，" + String($0.instructions.prefix(90)) + "。" } ?? ""
        let short = "到\(place)步行约 \(distance)，约 \(minutes) 分钟。" + hint
        return SceneAnswer(local:short+"点下方「打开步行路线」查看沿途指引。",badge:String(iris:"Apple Maps · Walking"))
    }
}
