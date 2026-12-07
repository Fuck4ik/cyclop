import XCTest
@testable import CyclopDictation

final class HoldGestureTests: XCTestCase {
    func testShortTapIsIgnored() {
        var gesture = HoldGesture(minimumHold: 0.25)
        XCTAssertTrue(gesture.press(at: 100))
        guard case .ignoredTap = gesture.release(at: 100.1) else {
            return XCTFail("нажатие короче порога должно игнорироваться")
        }
    }

    func testHeldPressIsRecorded() {
        var gesture = HoldGesture(minimumHold: 0.25)
        _ = gesture.press(at: 100)
        guard case .recorded(let held) = gesture.release(at: 103) else {
            return XCTFail("удержание должно давать запись")
        }
        XCTAssertEqual(held, 3, accuracy: 0.001)
    }

    func testSecondPressWhileHeldIsRejected() {
        var gesture = HoldGesture(minimumHold: 0.25)
        XCTAssertTrue(gesture.press(at: 100))
        XCTAssertFalse(gesture.press(at: 100.5), "автоповтор не должен начинать вторую запись")
    }

    func testReleaseWithoutPressIsIgnored() {
        var gesture = HoldGesture(minimumHold: 0.25)
        guard case .ignoredTap = gesture.release(at: 100) else {
            return XCTFail("отпускание без нажатия ничего не значит")
        }
    }

    func testTwoQuickTapsAreADoubleTap() {
        var gesture = HoldGesture(minimumHold: 0.25, doubleTapWindow: 0.4)
        _ = gesture.press(at: 100)
        _ = gesture.release(at: 100.08)
        _ = gesture.press(at: 100.2)
        guard case .doubleTap = gesture.release(at: 100.28) else {
            return XCTFail("два быстрых тапа — это двойное нажатие")
        }
    }

    func testTapsTooFarApartAreJustTaps() {
        var gesture = HoldGesture(minimumHold: 0.25, doubleTapWindow: 0.4)
        _ = gesture.press(at: 100)
        _ = gesture.release(at: 100.08)
        _ = gesture.press(at: 101)
        guard case .ignoredTap = gesture.release(at: 101.08) else {
            return XCTFail("через секунду это уже не двойное нажатие")
        }
    }

    func testThirdTapDoesNotFireAgainOnItsOwn() {
        // Иначе тремя тапами вставилось бы два раза: пара засчитывается
        // целиком и начинает отсчёт заново, а не тянется хвостом.
        var gesture = HoldGesture(minimumHold: 0.25, doubleTapWindow: 0.4)
        _ = gesture.press(at: 100)
        _ = gesture.release(at: 100.08)
        _ = gesture.press(at: 100.2)
        _ = gesture.release(at: 100.28)
        _ = gesture.press(at: 100.4)
        guard case .ignoredTap = gesture.release(at: 100.48) else {
            return XCTFail("третий тап начинает новую пару, а не повторяет прежнюю")
        }
    }

    func testHoldingBetweenTapsBreaksThePair() {
        // Продиктовал, отпустил, тут же коротко нажал — это не двойной тап:
        // иначе после каждой быстрой диктовки прилетало бы лишнее слово.
        var gesture = HoldGesture(minimumHold: 0.25, doubleTapWindow: 0.4)
        _ = gesture.press(at: 100)
        _ = gesture.release(at: 100.08)
        _ = gesture.press(at: 100.2)
        _ = gesture.release(at: 101.0)
        _ = gesture.press(at: 101.1)
        guard case .ignoredTap = gesture.release(at: 101.18) else {
            return XCTFail("удержание между тапами разрывает пару")
        }
    }

    func testRightOptionDownDetection() {
        let rightOptionMask: UInt64 = 0x40 // NX_DEVICERALTKEYMASK
        let leftOptionMask: UInt64 = 0x20  // NX_DEVICELALTKEYMASK

        // Right Option only
        XCTAssertTrue(HoldGesture.isRightOptionDown(rawFlags: rightOptionMask))

        // Left Option only
        XCTAssertFalse(HoldGesture.isRightOptionDown(rawFlags: leftOptionMask))

        // Both Options (user holding left while pressing right)
        XCTAssertTrue(HoldGesture.isRightOptionDown(rawFlags: rightOptionMask | leftOptionMask))

        // Neither
        XCTAssertFalse(HoldGesture.isRightOptionDown(rawFlags: 0))
    }

    func testBugScenario_LeftOptionHeldWhileRightToggled() {
        // This test catches the original bug: if we used maskAlternate (generic bit),
        // releasing right Option while left is held would incorrectly report it as still down.
        let leftOptionMask: UInt64 = 0x20
        let rightOptionMask: UInt64 = 0x40
        let bothMask = leftOptionMask | rightOptionMask

        // User holds left Option and presses right
        XCTAssertTrue(HoldGesture.isRightOptionDown(rawFlags: bothMask),
                      "Right Option should be detected as down, even with left held")

        // User releases right Option (left still held)
        // With the buggy maskAlternate logic, this would still read as "down"
        // With the correct device-specific mask, it correctly reads as "not down"
        XCTAssertFalse(HoldGesture.isRightOptionDown(rawFlags: leftOptionMask),
                       "Right Option should be detected as up, even with left held")
    }

    // MARK: - Right Command

    /// ⌘C then ⌘V is two quick presses of ⌘; cancelling each chord keeps
    /// them from pairing into a double tap.
    func testCancelledChordsNeverPair() {
        var gesture = HoldGesture(minimumHold: 0.25)
        _ = gesture.press(at: 0)
        gesture.cancel()
        _ = gesture.press(at: 0.2)
        gesture.cancel()
        _ = gesture.press(at: 0.3)
        XCTAssertEqual(gesture.release(at: 0.35), .ignoredTap)
    }

    /// A chord between two real taps breaks the pair.
    func testChordBetweenTapsBreaksThePair() {
        var gesture = HoldGesture(minimumHold: 0.25)
        _ = gesture.press(at: 0)
        XCTAssertEqual(gesture.release(at: 0.05), .ignoredTap)
        _ = gesture.press(at: 0.1)
        gesture.cancel()
        _ = gesture.press(at: 0.2)
        XCTAssertEqual(gesture.release(at: 0.25), .ignoredTap)
    }

    func testCancelFreesAPressInFlight() {
        var gesture = HoldGesture(minimumHold: 0.25)
        XCTAssertTrue(gesture.press(at: 0))
        gesture.cancel()
        XCTAssertTrue(gesture.press(at: 1))
    }

    func testRightCommandIsReadFromItsOwnBit() {
        let rightCommand: UInt64 = 0x10 | 0x100000
        let leftCommand: UInt64 = 0x08 | 0x100000
        XCTAssertTrue(HoldGesture.isRightCommandDown(rawFlags: rightCommand))
        XCTAssertFalse(HoldGesture.isRightCommandDown(rawFlags: leftCommand))
    }
}
