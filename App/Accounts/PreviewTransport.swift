#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Deterministic UI harness. No credential storage, socket or service traffic.
/// Only present in debug simulator builds launched with an explicit XCTest flag.
final class PreviewTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let result: String
        var mime = "text/event-stream"
        if url.path == "/v1/models" {
            mime = "application/json"
            result = #"{"models":[{"slug":"gpt-sim","display_name":"GPT · Demo","visibility":"list","input_modalities":["text","image"]}]}"#
        } else {
            let phrases = [String(iris:"Negative space is the area left deliberately empty. "),String(iris:"It helps us see "),String(iris:"how things relate to one another.")]
            result = phrases.map { "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"" + $0 + "\"}\n\n" }.joined()
              + "event: response.completed\ndata: {\"type\":\"response.completed\"}\n\n"
        }
        guard let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":mime]) else { return }
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
