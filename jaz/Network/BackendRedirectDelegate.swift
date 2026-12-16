import Foundation

nonisolated final class BackendRedirectDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = BackendRedirectDelegate()

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // API requests can contain an auth token or an upload.
        // A login page must never receive a redirected API request.
        completionHandler(nil)
    }
}
