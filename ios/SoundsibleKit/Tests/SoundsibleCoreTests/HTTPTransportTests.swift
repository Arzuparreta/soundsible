import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class HTTPTransportTests: XCTestCase {
    func testMultipartFormDataContainsFieldsFilesAndTerminator() throws {
        var form = MultipartFormData(boundary: "TESTBOUNDARY")
        form.addField(name: "title", value: "Song A")
        form.addFile(name: "file", filename: "cover.jpg", mimeType: "image/jpeg", data: Data([0xFF, 0xD8]))
        let body = form.finalize()
        let text = String(decoding: body, as: UTF8.self)

        XCTAssertEqual(form.contentType, "multipart/form-data; boundary=TESTBOUNDARY")
        XCTAssertTrue(text.contains("--TESTBOUNDARY\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nSong A\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n"))
        XCTAssertTrue(text.hasSuffix("--TESTBOUNDARY--\r\n"))
    }

    func testThrowIfFailedDistinguishesUnauthorizedAndForbidden() {
        let decoder = JSONDecoder()
        let url = URL(string: "https://station.example/api/users")!

        let r401 = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
        XCTAssertThrowsError(try SoundsibleClient.throwIfFailed(data: Data(), response: r401, decoder: decoder)) { err in
            XCTAssertEqual(err as? SoundsibleError, .unauthorized)
        }

        let r403 = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
        let body = Data(#"{"error":"Admin access required"}"#.utf8)
        XCTAssertThrowsError(try SoundsibleClient.throwIfFailed(data: body, response: r403, decoder: decoder)) { err in
            XCTAssertEqual(err as? SoundsibleError, .forbidden("Admin access required"))
        }
    }
}
