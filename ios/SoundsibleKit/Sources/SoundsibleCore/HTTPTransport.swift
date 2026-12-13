import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The one seam between the client and the network.
///
/// Every test in this package drives a stub transport instead of a server, which
/// is what keeps the suite runnable on a Linux box with no Soundsible around.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let box = DataTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        let nsError = error as NSError
                        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(throwing: SoundsibleError.transport(error.localizedDescription))
                        }
                        return
                    }
                    guard let http = response as? HTTPURLResponse else {
                        continuation.resume(throwing: SoundsibleError.transport("Response was not HTTP"))
                        return
                    }
                    continuation.resume(returning: (data ?? Data(), http))
                }
                if box.store(task) {
                    task.resume()
                } else {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

private final class DataTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func store(_ task: URLSessionDataTask) -> Bool {
        lock.withLock {
            if cancelled { return false }
            self.task = task
            return true
        }
    }

    func cancel() {
        let target: URLSessionDataTask? = lock.withLock {
            cancelled = true
            let current = task
            task = nil
            return current
        }
        target?.cancel()
    }
}

public struct MultipartFormData: Sendable {
    public let boundary: String
    private var buffer = Data()

    public init(boundary: String = "SoundsibleBoundary-\(UUID().uuidString)") {
        self.boundary = boundary
    }

    public var contentType: String {
        "multipart/form-data; boundary=\(boundary)"
    }

    public mutating func addField(name: String, value: String) {
        appendASCII("--\(boundary)\r\n")
        appendASCII("Content-Disposition: form-data; name=\"\(escape(name))\"\r\n\r\n")
        buffer.append(Data(value.utf8))
        appendASCII("\r\n")
    }

    public mutating func addFile(name: String, filename: String, mimeType: String, data: Data) {
        appendASCII("--\(boundary)\r\n")
        appendASCII("Content-Disposition: form-data; name=\"\(escape(name))\"; filename=\"\(escape(filename))\"\r\n")
        appendASCII("Content-Type: \(mimeType)\r\n\r\n")
        buffer.append(data)
        appendASCII("\r\n")
    }

    public func finalize() -> Data {
        var result = buffer
        result.append(Data("--\(boundary)--\r\n".utf8))
        return result
    }

    private mutating func appendASCII(_ value: String) {
        buffer.append(Data(value.utf8))
    }

    private func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }
}

public enum SoundsibleError: Error, Equatable, LocalizedError {
    /// The server answered, and said no.
    case http(status: Int, message: String)
    /// The server never answered, or answered something that was not HTTP.
    case transport(String)
    /// The body arrived but did not match the contract.
    case decoding(String)
    /// No server has been paired yet.
    case notConfigured
    /// The credential was rejected or has been revoked (401).
    case unauthorized
    /// The signed-in credential lacks permission for this action (403).
    case forbidden(String)

    public var errorDescription: String? {
        switch self {
        case let .http(status, message):
            return message.isEmpty ? "The server returned \(status)." : message
        case let .transport(detail):
            return "Could not reach your Soundsible: \(detail)"
        case let .decoding(detail):
            return "Unexpected answer from your Soundsible: \(detail)"
        case .notConfigured:
            return "No Soundsible paired yet."
        case .unauthorized:
            return "This device is no longer paired with your Soundsible."
        case let .forbidden(message):
            return message.isEmpty ? "You do not have permission for this action." : message
        }
    }
}

/// Body the engine sends with a failure, so the message shown is the server's own.
struct ErrorBody: Decodable {
    let error: String?
    let code: String?
}
