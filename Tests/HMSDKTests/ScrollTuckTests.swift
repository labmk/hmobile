import HMSDK
import Testing

@Suite struct ScrollTuckTests {
    @Test func scrollingDownTucksAndUpBringsBack() {
        var s = ScrollTuck()
        s.moved(to: 30)
        #expect(!s.pastTop && !s.tucked)
        s.moved(to: 200)
        #expect(s.pastTop && s.tucked)
        s.moved(to: 900); s.moved(to: 850)
        #expect(s.tucked, "a small turn back changes nothing")
        s.moved(to: 830)
        #expect(!s.tucked && s.pastTop)
        s.moved(to: 860)
        #expect(!s.tucked, "a small move down changes nothing")
        s.moved(to: 880)
        #expect(s.tucked)
    }

    @Test func theTopAlwaysShowsEverything() {
        var s = ScrollTuck()
        s.moved(to: 500)
        s.moved(to: 0)
        #expect(!s.tucked && !s.pastTop)
        s.moved(to: -80)   // the pull to refresh
        s.moved(to: 30)
        #expect(!s.tucked && !s.pastTop)
    }
}
