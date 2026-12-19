import Testing
@testable import Ringtone_Studio

struct SelectionTests {
    let rules = SelectionRules(sampleRate: 44_100, totalFrames: 44_100 * 120)
    var oneSecond: Int64 { 44_100 }

    @Test func defaultSelectionIs29Seconds() {
        let s = rules.defaultSelection(preferredDuration: 29)
        #expect(s == RingtoneSelection(start: 0, end: 29 * oneSecond))
        #expect(rules.isValid(s))
    }

    @Test func defaultSelectionClampsToShortSource() {
        let short = SelectionRules(sampleRate: 48_000, totalFrames: 48_000 * 10)
        #expect(short.defaultSelection(preferredDuration: 29) == RingtoneSelection(start: 0, end: 48_000 * 10))
    }

    @Test func sourcesShorterThanOneSecondCannotProduceRingtone() {
        #expect(!SelectionRules(sampleRate: 44_100, totalFrames: 44_099).canProduceRingtone)
        #expect(SelectionRules(sampleRate: 44_100, totalFrames: 44_100).canProduceRingtone)
    }

    @Test func startCannotPassEndOrExceedMaximum() {
        let s = RingtoneSelection(start: 10 * oneSecond, end: 20 * oneSecond)
        #expect(rules.settingStart(25 * oneSecond, in: s).start == 19 * oneSecond, "end − 1 s")
        #expect(rules.settingStart(-5, in: s).start == 0)
        let far = RingtoneSelection(start: 50 * oneSecond, end: 70 * oneSecond)
        #expect(rules.settingStart(0, in: far).start == 40 * oneSecond, "max 30 s")
        #expect(rules.settingStart(0, in: far).end == 70 * oneSecond, "end is untouched")
    }

    @Test func endCannotPrecedeStartOrExceedSource() {
        let s = RingtoneSelection(start: 10 * oneSecond, end: 20 * oneSecond)
        #expect(rules.settingEnd(0, in: s).end == 11 * oneSecond)
        #expect(rules.settingEnd(100 * oneSecond, in: s).end == 40 * oneSecond)
        let tail = RingtoneSelection(start: 110 * oneSecond, end: 115 * oneSecond)
        #expect(rules.settingEnd(200 * oneSecond, in: tail).end == rules.totalFrames)
    }

    @Test func millisecondPrecisionIsPreserved() {
        let s = RingtoneSelection(start: oneSecond, end: 30 * oneSecond)
        let oneMs = TimeCode.frames(fromMilliseconds: 1, sampleRate: 44_100)
        let moved = rules.settingStart(s.start + oneMs, in: s)
        #expect(moved.start - s.start == oneMs)
        #expect(TimeCode.format(frames: moved.start, sampleRate: 44_100) == "00:00:01.001")
    }

    @Test func lengthChangesMoveEndThenStart() {
        let s = RingtoneSelection(start: 100 * oneSecond, end: 110 * oneSecond)
        let longer = rules.settingLength(25 * oneSecond, in: s)
        #expect(longer == RingtoneSelection(start: 95 * oneSecond, end: 120 * oneSecond))
        #expect(rules.settingLength(60 * oneSecond, in: s).length == 30 * oneSecond)
        #expect(rules.settingLength(0, in: s).length == oneSecond)
    }

    @Test func moveKeepsLengthInsideBounds() {
        let s = RingtoneSelection(start: 0, end: 29 * oneSecond)
        #expect(rules.moving(s, toStart: 200 * oneSecond) == RingtoneSelection(start: 91 * oneSecond, end: 120 * oneSecond))
        #expect(rules.moving(s, toStart: -10) == s)
    }

    @Test func spanNormalizesReversedAndTinyDrags() {
        let span = rules.spanning(20 * oneSecond, 5 * oneSecond)
        #expect(span == RingtoneSelection(start: 5 * oneSecond, end: 20 * oneSecond))
        let tiny = rules.spanning(10 * oneSecond, 10 * oneSecond + 5)
        #expect(tiny.length == oneSecond)
        let huge = rules.spanning(0, 100 * oneSecond)
        #expect(huge.length == 30 * oneSecond)
    }

    @Test func normalizedRepairsInvalidSelections() {
        for s in [RingtoneSelection(start: -100, end: 5), RingtoneSelection(start: 119 * oneSecond + 10, end: 200 * oneSecond),
                  RingtoneSelection(start: 50, end: 10)] {
            #expect(rules.isValid(rules.normalized(s)), "\(s)")
        }
    }
}
