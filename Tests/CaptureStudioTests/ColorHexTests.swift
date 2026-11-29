import SwiftUI
import Testing
@testable import CaptureStudio

@Suite struct ColorHexTests {
    @Test func roundTripsPrimaries() {
        #expect(Color(hexString: "#FF0000").hexString() == "#FF0000")
        #expect(Color(hexString: "#00FF00").hexString() == "#00FF00")
        #expect(Color(hexString: "#0000FF").hexString() == "#0000FF")
    }
    @Test func acceptsNoHashAndLowercase() {
        #expect(Color(hexString: "ffffff").hexString() == "#FFFFFF")
    }
    @Test func fallsBackToWhiteOnGarbage() {
        #expect(Color(hexString: "nope").hexString() == "#FFFFFF")
    }
    @Test func clampsOutOfGamutDisplayP3ToValidSixDigitHex() {
        let p3Red = Color(.displayP3, red: 1, green: 0, blue: 0, opacity: 1)
        let hex = p3Red.hexString()
        #expect(hex.count == 7)
        #expect(hex.hasPrefix("#"))
        #expect(hex == "#FF0000")
    }
}
