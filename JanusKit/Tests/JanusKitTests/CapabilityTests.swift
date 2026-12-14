import Foundation
@testable import JanusKit
import Testing

struct CapabilityLookupTests {
    @Test func entryLookupMatchesModeRangeAndRung() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 30)], sdr: [Rung(.hd1080, 60)])
        #expect(table.entry(mode: .dual, range: .hlg, rung: Rung(.uhd4k, 30))?.supported == true)
        #expect(table.entry(mode: .dual, range: .sdr, rung: Rung(.uhd4k, 30))?.supported == false)
        #expect(table.entry(mode: .single, range: .hlg, rung: Rung(.uhd4k, 30)) == nil)
        #expect(CapabilityTable().entry(mode: .dual, range: .sdr, rung: Rung(.uhd4k, 60)) == nil)
    }

    @Test func isSupportedIsFalseForMissingEntries() {
        let table = makeTable(.dual, sdr: [Rung(.hd1080, 60)])
        #expect(table.isSupported(mode: .dual, range: .sdr, rung: Rung(.hd1080, 60)))
        #expect(!table.isSupported(mode: .dual, range: .sdr, rung: Rung(.hd1080, 30)))
        #expect(!table.isSupported(mode: .single, range: .sdr, rung: Rung(.hd1080, 60)))
        #expect(!CapabilityTable().isSupported(mode: .dual, range: .sdr, rung: Rung(.hd1080, 60)))
    }

    @Test func supportsAnyChecksModeAndRange() {
        let table = makeTable(.dual, sdr: [Rung(.hd720, 30)])
        #expect(table.supportsAny(mode: .dual, range: .sdr))
        #expect(!table.supportsAny(mode: .dual, range: .hlg))
        #expect(!table.supportsAny(mode: .single, range: .sdr))
    }

    @Test func tableRoundTripsThroughJSON() throws {
        let pair = FormatPair(back: makeFormat(0, .uhd4k), front: makeFormat(1, .hd1080), frameRate: 30, range: .sdr)
        let table = CapabilityTable(entries: [
            CapabilityEntry(
                mode: .dual,
                range: .sdr,
                rung: Rung(.uhd4k, 30),
                supported: true,
                pair: pair,
                hardwareCost: 0.75
            ),
            CapabilityEntry(mode: .single, range: .hlg, rung: Rung(.hd720, 24), supported: false, reason: "no format"),
        ])
        let decoded = try JSONDecoder().decode(CapabilityTable.self, from: JSONEncoder().encode(table))
        #expect(decoded == table)
    }
}

struct SelectableTests {
    @Test func explicitSettingIsSelectableWhenItsRungIsSupported() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 60)], sdr: [Rung(.hd1080, 30)])
        let hlg = CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .hlg)
        #expect(table.isSelectable(hlg, mode: .dual))
        #expect(!table.isSelectable(
            CaptureSettings(resolution: .uhd4k, frameRate: .fps30, dynamicRange: .hlg),
            mode: .dual
        ))
        #expect(!table.isSelectable(
            CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .sdr),
            mode: .dual
        ))
        #expect(!table.isSelectable(hlg, mode: .single))
    }

    @Test func autoIsSelectableWhenAnyAutoRungIsSupported() {
        let table = makeTable(.dual, sdr: [Rung(.hd720, 30)])
        #expect(table.isSelectable(CaptureSettings(dynamicRange: .sdr), mode: .dual))
        #expect(!table.isSelectable(CaptureSettings(dynamicRange: .hlg), mode: .dual))
    }

    @Test func autoFrameRateDoesNotCountTwentyFour() {
        let table = makeTable(.dual, sdr: [Rung(.hd1080, 24)])
        #expect(!table.isSelectable(CaptureSettings(dynamicRange: .sdr), mode: .dual))
        #expect(table.isSelectable(CaptureSettings(frameRate: .fps24, dynamicRange: .sdr), mode: .dual))
    }

    @Test func emptyTableSelectsNothing() {
        #expect(!CapabilityTable().isSelectable(.auto, mode: .dual))
        #expect(!CapabilityTable().isSelectable(.auto, mode: .single))
    }
}

struct ResolveTests {
    private let hlgAuto = CaptureSettings(dynamicRange: .hlg)

    @Test func picksHighestSupportedRungResolutionFirstThenFrameRate() {
        let table = makeTable(.dual, hlg: [Rung(.hd1080, 60), Rung(.uhd4k, 30), Rung(.hd720, 60)])
        let resolved = table.resolve(hlgAuto, mode: .dual)
        #expect(resolved?.entry.rung == Rung(.uhd4k, 30))
        #expect(resolved?.entry.range == .hlg)
        #expect(resolved?.fellBack == false)
    }

    @Test func picksHigherFrameRateAtTheSameResolution() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 30), Rung(.uhd4k, 60), Rung(.hd1080, 60)])
        #expect(table.resolve(hlgAuto, mode: .dual)?.entry.rung == Rung(.uhd4k, 60))
    }

    @Test func autoNeverResolvesToTwentyFour() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 24), Rung(.hd1080, 30)])
        #expect(table.resolve(hlgAuto, mode: .dual)?.entry.rung == Rung(.hd1080, 30))
    }

    @Test func explicitSettingIsHonouredWhenSupported() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 60), Rung(.hd1080, 60), Rung(.hd1080, 30)])
        let resolved = table.resolve(CaptureSettings(resolution: .hd1080, dynamicRange: .hlg), mode: .dual)
        #expect(resolved?.entry.rung == Rung(.hd1080, 60))
        #expect(resolved?.fellBack == false)

        let exact = table.resolve(
            CaptureSettings(resolution: .hd1080, frameRate: .fps30, dynamicRange: .hlg),
            mode: .dual
        )
        #expect(exact?.entry.rung == Rung(.hd1080, 30))
        #expect(exact?.fellBack == false)
    }

    @Test func fallsBackFromHLGToSDRAndFlagsIt() {
        let table = makeTable(.dual, sdr: [Rung(.hd1080, 60), Rung(.hd720, 30)])
        let resolved = table.resolve(hlgAuto, mode: .dual)
        #expect(resolved?.entry.range == .sdr)
        #expect(resolved?.entry.rung == Rung(.hd1080, 60))
        #expect(resolved?.fellBack == true)
    }

    @Test func prefersAnyHLGRungOverSDRAtHigherResolution() {
        let table = makeTable(.dual, hlg: [Rung(.hd720, 30)], sdr: [Rung(.uhd4k, 60)])
        let resolved = table.resolve(hlgAuto, mode: .dual)
        #expect(resolved?.entry.range == .hlg)
        #expect(resolved?.entry.rung == Rung(.hd720, 30))
        #expect(resolved?.fellBack == false)
    }

    @Test func sdrSettingNeverReportsFallback() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 60)], sdr: [Rung(.hd1080, 30)])
        let resolved = table.resolve(CaptureSettings(dynamicRange: .sdr), mode: .dual)
        #expect(resolved?.entry.range == .sdr)
        #expect(resolved?.entry.rung == Rung(.hd1080, 30))
        #expect(resolved?.fellBack == false)
    }

    @Test func fallsBackToAutoWhenStoredExplicitCombinationIsUnsupported() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 30), Rung(.hd1080, 60)])
        let stored = CaptureSettings(resolution: .hd720, frameRate: .fps24, dynamicRange: .hlg)
        let resolved = table.resolve(stored, mode: .dual)
        #expect(resolved?.entry.rung == Rung(.uhd4k, 30))
        #expect(resolved?.entry.range == .hlg)
        #expect(resolved?.fellBack == true)
    }

    @Test func explicitRungIsKeptInSDRBeforeFallingBackToAuto() {
        let table = makeTable(.dual, hlg: [Rung(.hd1080, 30)], sdr: [Rung(.uhd4k, 60)])
        let stored = CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .hlg)
        let resolved = table.resolve(stored, mode: .dual)
        #expect(resolved?.entry.range == .sdr)
        #expect(resolved?.entry.rung == Rung(.uhd4k, 60))
        #expect(resolved?.fellBack == true)
    }

    @Test func autoFallbackKeepsHLGWhenExplicitRungExistsInNeitherRange() {
        let table = makeTable(.dual, hlg: [Rung(.hd1080, 30)], sdr: [Rung(.uhd4k, 30)])
        let stored = CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .hlg)
        let resolved = table.resolve(stored, mode: .dual)
        #expect(resolved?.entry.range == .hlg)
        #expect(resolved?.entry.rung == Rung(.hd1080, 30))
        #expect(resolved?.fellBack == true)
    }

    @Test func honoursTheThermalCeiling() {
        let table = makeTable(
            .dual,
            hlg: [Rung(.uhd4k, 60), Rung(.uhd4k, 30), Rung(.hd1080, 60), Rung(.hd1080, 30), Rung(.hd720, 30)]
        )
        let resolved = table.resolve(
            hlgAuto,
            mode: .dual,
            ceiling: ThermalCeiling(maxFrameRate: 30, maxResolution: .hd1080)
        )
        #expect(resolved?.entry.rung == Rung(.hd1080, 30))
        #expect(resolved?.fellBack == false)

        let frameRateOnly = table.resolve(hlgAuto, mode: .dual, ceiling: ThermalCeiling(maxFrameRate: 30))
        #expect(frameRateOnly?.entry.rung == Rung(.uhd4k, 30))

        let resolutionOnly = table.resolve(hlgAuto, mode: .dual, ceiling: ThermalCeiling(maxResolution: .hd720))
        #expect(resolutionOnly?.entry.rung == Rung(.hd720, 30))
    }

    @Test func ceilingAppliesToSDRFallbackToo() {
        let table = makeTable(.dual, sdr: [Rung(.uhd4k, 60), Rung(.hd1080, 30)])
        let resolved = table.resolve(hlgAuto, mode: .dual, ceiling: ThermalCeiling(maxFrameRate: 30))
        #expect(resolved?.entry.range == .sdr)
        #expect(resolved?.entry.rung == Rung(.hd1080, 30))
        #expect(resolved?.fellBack == true)
    }

    @Test func ceilingThatRulesOutAnExplicitSettingFallsBackToAuto() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 60), Rung(.uhd4k, 30), Rung(.hd1080, 30)])
        let stored = CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .hlg)
        let resolved = table.resolve(stored, mode: .dual, ceiling: ThermalCeiling(maxFrameRate: 30))
        #expect(resolved?.entry.rung == Rung(.uhd4k, 30))
        #expect(resolved?.fellBack == true)
    }

    @Test func ceilingThatRulesOutEverythingStillResolvesInsteadOfReturningNil() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 60)])
        let resolved = table.resolve(hlgAuto, mode: .dual, ceiling: ThermalCeiling(maxFrameRate: 30))
        #expect(resolved?.entry.rung == Rung(.uhd4k, 60))
        #expect(resolved?.fellBack == true)
    }

    @Test func returnsNilForAnEmptyTable() {
        #expect(CapabilityTable().resolve(.auto, mode: .dual) == nil)
        #expect(CapabilityTable().resolve(.auto, mode: .single, ceiling: ThermalCeiling(maxFrameRate: 24)) == nil)
        let explicit = CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .sdr)
        #expect(CapabilityTable().resolve(explicit, mode: .dual) == nil)
    }

    @Test func returnsNilWhenNothingIsSupported() {
        #expect(makeTable(.dual).resolve(.auto, mode: .dual) == nil)
    }

    @Test func returnsNilWhenOnlyAutoExcludedRungsAreSupported() {
        let table = makeTable(.dual, hlg: [Rung(.uhd4k, 24)])
        #expect(table.resolve(hlgAuto, mode: .dual) == nil)
        #expect(table.resolve(CaptureSettings(frameRate: .fps24, dynamicRange: .hlg), mode: .dual)?.entry.rung == Rung(
            .uhd4k,
            24
        ))
    }

    @Test func modesAreIndependent() {
        let table = CapabilityTable(
            entries: makeTable(.dual, hlg: [Rung(.hd1080, 30)]).entries
                + makeTable(.single, hlg: [Rung(.uhd4k, 60)]).entries
        )
        #expect(table.resolve(hlgAuto, mode: .dual)?.entry.rung == Rung(.hd1080, 30))
        #expect(table.resolve(hlgAuto, mode: .single)?.entry.rung == Rung(.uhd4k, 60))
        #expect(makeTable(.single, hlg: [Rung(.uhd4k, 60)]).resolve(hlgAuto, mode: .dual) == nil)
    }

    @Test func resolvedEntryCarriesItsPair() {
        let pair = FormatPair(back: makeFormat(0, .uhd4k), front: makeFormat(1, .hd1080), frameRate: 30, range: .sdr)
        let table = CapabilityTable(entries: [
            CapabilityEntry(mode: .dual, range: .sdr, rung: Rung(.uhd4k, 30), supported: true, pair: pair),
        ])
        #expect(table.resolve(CaptureSettings(dynamicRange: .sdr), mode: .dual)?.entry.pair == pair)
    }
}
