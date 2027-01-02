// Copyright 2025–2026 Skip
import XCTest
import OSLog
import Foundation
@testable import SkipBluetooth

let logger: Logger = Logger(subsystem: "SkipBluetooth", category: "Tests")

@available(macOS 13, *)
final class SkipBluetoothTests: XCTestCase {
    func testSkipBluetooth() throws {
        logger.log("running testSkipBluetooth")
        XCTAssertEqual(1 + 2, 3, "basic test")
        
        // load the TestData.json file from the Resources folder and decode it into a struct
        let resourceURL: URL = try XCTUnwrap(Bundle.module.url(forResource: "TestData", withExtension: "json"))
        let testData = try JSONDecoder().decode(TestData.self, from: Data(contentsOf: resourceURL))
        XCTAssertEqual("SkipBluetooth", testData.testModuleName)
    }

    #if SKIP
    func testAutoConnectOption() throws {
        XCTAssertFalse(CBCentralManager.isAutoConnectRequested(nil))
        XCTAssertFalse(CBCentralManager.isAutoConnectRequested([:]))
        XCTAssertFalse(CBCentralManager.isAutoConnectRequested([CBConnectPeripheralOptionEnableAutoReconnect: false]))
        XCTAssertTrue(CBCentralManager.isAutoConnectRequested([CBConnectPeripheralOptionEnableAutoReconnect: true]))
    }
    #endif
}

struct TestData : Codable, Hashable {
    var testModuleName: String
}
