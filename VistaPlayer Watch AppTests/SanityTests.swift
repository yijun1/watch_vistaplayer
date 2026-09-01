//
//  SanityTests.swift
//  VistaPlayer Watch AppTests
//
//  基建验证：确认测试 target 能编译、能托管进 App 进程、能 @testable import。
//

import XCTest
@testable import VistaPlayer_Watch_App

final class SanityTests: XCTestCase {
    func testSanity() {
        XCTAssertTrue(true)
    }

    /// 确认能访问 App 模块的内部类型
    func testCanReachAppModule() {
        let line = WatchLyricLine(time: 1.5, text: "hello")
        XCTAssertEqual(line.time, 1.5)
        XCTAssertEqual(line.text, "hello")
    }
}
