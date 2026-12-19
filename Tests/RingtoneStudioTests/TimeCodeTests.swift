import Testing
@testable import Ringtone_Studio

struct TimeCodeTests {
    @Test func formatsMilliseconds() {
        #expect(TimeCode.format(milliseconds: 1000) == "00:00:01.000")
        #expect(TimeCode.format(milliseconds: 30_000) == "00:00:30.000")
        #expect(TimeCode.format(milliseconds: 3_723_045) == "01:02:03.045")
        #expect(TimeCode.format(milliseconds: -5) == "00:00:00.000")
    }

    @Test func parsesAcceptedForms() {
        #expect(TimeCode.parseMilliseconds("00:00:01.000") == 1000)
        #expect(TimeCode.parseMilliseconds("00:00:29.5") == 29_500)
        #expect(TimeCode.parseMilliseconds("1:02.03") == 62_030)
        #expect(TimeCode.parseMilliseconds("12") == 12_000)
        #expect(TimeCode.parseMilliseconds(" 0.001 ") == 1)
        #expect(TimeCode.parseMilliseconds("01:02:03.045") == 3_723_045)
    }

    @Test func rejectsMalformedInput() {
        for bad in ["", "abc", "1:60", "1:2:60", "00:61:00", "1.0000", "1..2", ":1", "1:", "-1", "1:2:3:4", "1.2.3"] {
            #expect(TimeCode.parseMilliseconds(bad) == nil, "\(bad) should be rejected")
        }
    }

    @Test func frameConversionRoundTrips() {
        for rate in [44_100.0, 48_000.0] {
            for ms: Int64 in [0, 1, 999, 1000, 29_000, 30_000] {
                let frames = TimeCode.frames(fromMilliseconds: ms, sampleRate: rate)
                #expect(TimeCode.milliseconds(fromFrames: frames, sampleRate: rate) == ms)
            }
        }
        #expect(TimeCode.frames(fromMilliseconds: 1, sampleRate: 44_100) == 44)
    }
}
