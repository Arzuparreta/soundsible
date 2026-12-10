import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class RemoteTransportCommandTests: XCTestCase {
    func testRemoteCommandsSetValuesAndRejectInvalidInput() {
        XCTAssertEqual(RemoteTransportCommand(DeviceCommand(name: "transport.pause")), .pause)
        XCTAssertEqual(RemoteTransportCommand(DeviceCommand(name: "transport.set_shuffle", args: ["on": .bool(false)])),
                       .shuffle(false))
        XCTAssertEqual(RemoteTransportCommand(DeviceCommand(name: "transport.set_repeat", args: ["mode": .string("one")])),
                       .repeatMode(.one))
        XCTAssertEqual(RemoteTransportCommand(DeviceCommand(name: "transport.seek", args: ["position_sec": .number(10)])),
                       .seek(10))
        XCTAssertNil(RemoteTransportCommand(DeviceCommand(name: "transport.seek", args: ["position_sec": .number(.infinity)])))
        XCTAssertNil(RemoteTransportCommand(DeviceCommand(name: "transport.set_shuffle", args: ["on": .number(1)])))
        XCTAssertNil(RemoteTransportCommand(DeviceCommand(name: "session.import")))
    }
}
