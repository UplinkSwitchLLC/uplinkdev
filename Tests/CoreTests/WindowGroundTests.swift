import Testing
@testable import Core

@Suite("The window's ground: frosted, clear glass or solid")
struct WindowGroundTests {
    @Test("nothing stored is the frosted material, a stored choice is kept, and an unknown one falls back")
    func stored() {
        #expect(WindowGround.shown(stored: nil, reduceTransparency: false) == .frosted)
        #expect(WindowGround.shown(stored: "frosted", reduceTransparency: false) == .frosted)
        #expect(WindowGround.shown(stored: "glass", reduceTransparency: false) == .glass)
        #expect(WindowGround.shown(stored: "solid", reduceTransparency: false) == .solid)
        #expect(WindowGround.shown(stored: "mirror", reduceTransparency: false) == .frosted)
    }

    @Test("Reduce Transparency always gives the solid ground")
    func reduceTransparency() {
        for ground in WindowGround.allCases {
            #expect(WindowGround.shown(stored: ground.rawValue, reduceTransparency: true) == .solid)
        }
        #expect(WindowGround.allCases.filter(\.isSeeThrough) == [.frosted, .glass])
    }

    @Test("full screen has nothing behind the window, so it is solid, and Increase Contrast frosts clear glass")
    func fullScreenAndContrast() {
        for ground in WindowGround.allCases {
            #expect(WindowGround.shown(stored: ground.rawValue, reduceTransparency: false, isFullScreen: true) == .solid)
        }
        #expect(WindowGround.shown(stored: "glass", reduceTransparency: false, increaseContrast: true) == .frosted)
        #expect(WindowGround.shown(stored: "solid", reduceTransparency: false, increaseContrast: true) == .solid)
        #expect(WindowGround.shown(stored: nil, reduceTransparency: false, increaseContrast: true) == .frosted)
    }

    @Test("Increase Contrast frosts the ground more heavily, and the frost always lets something through")
    func frosting() {
        let standard = WindowGround.frosting(increasedContrast: false)
        let contrasted = WindowGround.frosting(increasedContrast: true)
        #expect(contrasted > standard)
        #expect(standard > 0 && contrasted < 1)
    }

    @Test("a ground that shows stripes behind it sees through, and one flat colour does not")
    func reading() {
        let flat = Array(repeating: WindowGroundSample(red: 0.15, green: 0.15, blue: 0.15), count: 6)
        #expect(!WindowGroundReading.seesThrough(flat))
        let tinted = [
            WindowGroundSample(red: 0.42, green: 0.16, blue: 0.15),
            WindowGroundSample(red: 0.16, green: 0.17, blue: 0.44),
        ]
        #expect(WindowGroundReading.seesThrough(tinted))
        #expect(WindowGroundReading.spread([]) == 0)
    }
}
