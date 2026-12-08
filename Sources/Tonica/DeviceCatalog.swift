import Foundation

enum DeviceCatalog {
    private static let identification = DeviceSource("Apple · iPod", "https://support.apple.com/en-us/103823")
    private static let compare = DeviceSource("Apple · Compare Models", "https://store.apple.com/Catalog/US/images/ipod_compare_np.html")
    private static let firmwareArchive = DeviceSource("iPod Updater", "https://theapplewiki.com/wiki/IPod_Updater")
    private static let firmware13 = DeviceSource("iPod Software 1.3", "https://www.mactech.com/2003/04/28/ipod-software-1-3-adds-itunes-4-support/")
    private static let firmware2004 = DeviceSource("iPod / iPod mini Update 2004-04-28", "https://www.mactech.com/2004/04/28/ipod-ipod-mini-firmware-update-posted/")
    private static let rockboxPorts = DeviceSource("Rockbox · Stable ports", "https://github.com/Rockbox/www/blob/master/index.t")
    private static let rockboxArtwork = DeviceSource("Rockbox · Artwork settings", "https://github.com/Rockbox/rockbox/blob/master/manual/configure_rockbox/playback_options.tex")
    private static let rockboxFormats = DeviceSource("Rockbox · File formats", "https://github.com/Rockbox/rockbox/blob/master/manual/appendix/file_formats.tex")

    private static func apple(_ spec: String) -> DeviceSource {
        DeviceSource("Apple · Technical Specifications", "https://support.apple.com/\(spec)")
    }

    private static func guide(_ title: String, _ link: String) -> DeviceSource {
        DeviceSource(title, link)
    }

    private static func audio(mp3: Int?, aac: Int?, wav: Bool = true, aiff: Bool = true,
                              alac: Bool = false, flac: Bool = false) -> [DocumentedAudio] {
        var formats = [DocumentedAudio(format: .mp3, bitrate: mp3.map { $0...320 })]
        if let aac { formats.append(.init(format: .aac, bitrate: aac...320)) }
        if alac { formats.append(.init(format: .alac)) }
        if flac { formats.append(.init(format: .flac)) }
        if wav { formats.append(.init(format: .wav)) }
        if aiff { formats.append(.init(format: .aiff)) }
        return formats
    }

    private static let earlyAudio = audio(mp3: 32, aac: nil)
    private static let dockAudio = audio(mp3: 32, aac: 16)
    private static let earlyLossless = audio(mp3: 32, aac: 16, alac: true)
    private static let clickWheel = audio(mp3: 16, aac: 16, alac: true)
    private static let later = audio(mp3: 8, aac: 8, alac: true)
    private static let aacUpdate = FirmwareOption(id: "1.3", name: "1.3+",
                                                   adds: .init(format: .aac, bitrate: nil))
    private static let alacDockUpdate = FirmwareOption(id: "2.2", name: "2.2+", adds: .init(format: .alac))
    private static let alacMiniUpdate = FirmwareOption(id: "1.1", name: "1.1+", adds: .init(format: .alac))

    private static func device(_ id: String, _ name: String, _ family: DeviceFamily, _ year: Int,
                               _ capacity: [Double], _ audio: [DocumentedAudio], _ artwork: ArtworkSupport,
                               _ pixels: Int?, _ sources: [DeviceSource], update: FirmwareOption? = nil,
                               cdOnly: Bool = false, allow24Bit: Bool = false, compact: Bool = false,
                               extraAACProfiles: [AACProfile] = []) -> DevicePreset {
        DevicePreset(id: id, name: name, family: family, year: year, firmware: .apple, capacitiesGB: capacity,
                     audio: audio, artwork: artwork, artworkPixels: pixels, sources: sources + [identification],
                     firmwareOption: update, cdOnly: cdOnly, allow24Bit: allow24Bit, compact: compact, extraAACProfiles: extraAACProfiles)
    }

    static let applePresets: [DevicePreset] = [
        device("ipod-1", "iPod 1G", .classic, 2001, [5, 10], earlyAudio, .monochrome, nil, [
            guide("Apple · Apple Presents iPod", "https://www.apple.com/newsroom/2001/10/23Apple-Presents-iPod/"),
            firmware13, firmwareArchive
        ], update: aacUpdate, cdOnly: true),
        device("ipod-2", "iPod 2G", .classic, 2002, [10, 20], earlyAudio, .monochrome, nil, [
            guide("Apple · Apple Unveils New iPods", "https://www.apple.com/newsroom/2002/07/17Apple-Unveils-New-iPods/"),
            firmware13, firmwareArchive
        ], update: aacUpdate, cdOnly: true),
        device("ipod-3", "iPod 3G", .classic, 2003, [10, 15, 20, 30, 40], dockAudio, .monochrome, nil, [
            guide("Apple · Apple Introduces New iPods", "https://www.apple.com/newsroom/2003/04/28Apple-Introduces-New-iPods/"),
            firmware2004, firmwareArchive
        ], update: alacDockUpdate, cdOnly: true),
        device("ipod-4", "iPod 4G", .classic, 2004, [20, 40], earlyLossless, .monochrome, nil, [
            guide("Apple · Click Wheel User Guide", "https://cdsassets.apple.com/live/6GJYWVAV/user/ma520_ipod_click_wheel_userguide.pdf")
        ], cdOnly: true),
        device("ipod-photo", "iPod photo / Color Display", .classic, 2004, [20, 30, 40, 60], earlyLossless, .color, 320, [
            apple("en-us/112539")
        ], cdOnly: true),
        device("ipod-5", "iPod Video 5G", .classic, 2005, [30, 60], clickWheel, .color, 320, [
            compare, guide("Technical specifications archive", "https://everymac.com/systems/apple/ipod/specs/ipod_5thgen.html")
        ], cdOnly: true),
        device("ipod-5.5", "iPod Video 5.5G", .classic, 2006, [30, 80], clickWheel, .color, 320, [
            guide("Apple · Manuals and Downloads", "https://support.apple.com/en-us/docs/ipod/131146"),
            guide("Apple specifications archive · Late 2006", "https://savagetaylor.com/til/26.html")
        ], cdOnly: true),
        device("classic-2007", "iPod Classic 6G", .classic, 2007, [80, 160], clickWheel, .color, 320, [apple("en-us/112478")]),
        device("classic-2008", "iPod Classic 120 GB", .classic, 2008, [120], clickWheel, .color, 320, [apple("en-kg/112321")]),
        device("classic-2009", "iPod Classic 160 GB", .classic, 2009, [160], later, .color, 320, [apple("en-us/112601")]),
        device("mini-1", "iPod mini 1G", .mini, 2004, [4], dockAudio, .monochrome, nil, [
            apple("en-us/112317"), firmware2004, firmwareArchive
        ], update: alacMiniUpdate, cdOnly: true, compact: true),
        device("mini-2", "iPod mini 2G", .mini, 2005, [4, 6], earlyLossless, .monochrome, nil, [apple("en-us/112317")],
               cdOnly: true, compact: true),
        device("nano-1", "iPod nano 1G", .nano, 2005, [1, 2, 4], clickWheel, .color, 240, [
            compare, guide("Apple · Manuals and Downloads", "https://support.apple.com/en-us/docs/ipod/130659")
        ], cdOnly: true, compact: true),
        device("nano-2", "iPod nano 2G", .nano, 2006, [2, 4, 8], clickWheel, .color, 240, [
            apple("en-us/112309")
        ], cdOnly: true, compact: true),
        device("nano-3", "iPod nano 3G", .nano, 2007, [4, 8], clickWheel, .color, 320, [
            guide("Apple · Manuals and Downloads", "https://support.apple.com/en-us/docs/ipod/131645"),
            guide("Apple specifications archive", "https://savagetaylor.com/til/14.html")
        ], compact: true),
        device("nano-4", "iPod nano 4G", .nano, 2008, [8, 16], clickWheel, .color, 320, [apple("en-am/112320")], compact: true),
        device("nano-5", "iPod nano 5G", .nano, 2009, [8, 16], later, .color, 320, [
            guide("Apple · User Guide", "https://cdsassets.apple.com/live/6GJYWVAV/user/ma1194_ipod_nano_5th_gen_userguide.pdf#page=89"),
            guide("Technical specifications archive", "https://everymac.com/systems/apple/ipod/specs/ipod-5th-generation-5g-nano-specs.html")
        ], compact: true, extraAACProfiles: [.he]),
        device("nano-6", "iPod nano 6G", .nano, 2010, [8, 16], later, .color, 320, [apple("en-lamr/112432")], compact: true, extraAACProfiles: [.he]),
        device("nano-7", "iPod nano 7G", .nano, 2012, [16], later, .color, 480, [apple("en-is/112039")], compact: true, extraAACProfiles: [.he]),
        device("shuffle-1", "iPod shuffle 1G", .shuffle, 2005, [0.512, 1], audio(mp3: 8, aac: 8, aiff: false), .none, nil, [
            compare, guide("Apple · Manuals and Downloads", "https://support.apple.com/en-us/docs/ipod/130300")
        ], cdOnly: true, compact: true),
        device("shuffle-2", "iPod shuffle 2G", .shuffle, 2006, [1, 2], audio(mp3: 8, aac: 8), .none, nil, [
            apple("en-om/112319"), guide("Technical specifications archive", "https://everymac.com/systems/apple/ipod/specs/ipod-2nd-generation-shuffle-specs.html")
        ], cdOnly: true, compact: true),
        device("shuffle-3", "iPod shuffle 3G", .shuffle, 2009, [2, 4], clickWheel, .none, nil, [
            guide("Apple · User Guide", "https://support.apple.com/en-asia/docs/ipod/132404"),
            guide("Technical specifications archive", "https://www.bigpicturebigsound.com/Apple_iPod_shuffle_Third_Generation_4GB.shtml")
        ], compact: true),
        device("shuffle-4", "iPod shuffle 4G", .shuffle, 2010, [2], later, .none, nil, [apple("en-in/112422")], compact: true),
        device("touch-1", "iPod touch 1G", .touch, 2007, [8, 16, 32], clickWheel, .color, 480, [
            guide("Apple · Manuals and Downloads", "https://support.apple.com/en-us/docs/ipod"),
            guide("Technical specifications archive", "https://everymac.com/systems/apple/ipod/specs/ipod-touch-specs.html")
        ]),
        device("touch-2", "iPod touch 2G", .touch, 2008, [8, 16, 32], clickWheel, .color, 480, [apple("en-lb/112319")]),
        device("touch-3", "iPod touch 3G", .touch, 2009, [32, 64], later, .color, 480, [
            guide("Apple · User Guide", "https://cdsassets.apple.com/live/6GJYWVAV/user/ma1196_ipod_touch_3_1_user_guide.pdf#page=153"),
            guide("Technical specifications archive", "https://everymac.com/systems/apple/ipod/specs/ipod-touch-3g-specs.html")
        ]),
        device("touch-4", "iPod touch 4G", .touch, 2010, [8, 16, 32, 64], later, .color, 600, [apple("en-ie/112431")], extraAACProfiles: [.he]),
        device("touch-5", "iPod touch 5G", .touch, 2012, [16, 32, 64], later, .color, 600, [apple("en-us/112021")], extraAACProfiles: [.he]),
        device("touch-6", "iPod touch 6G", .touch, 2015, [16, 32, 64, 128], later, .color, 600, [apple("en-us/112023")], extraAACProfiles: [.he]),
        device("touch-7", "iPod touch 7G", .touch, 2019, [32, 128, 256],
               [.init(format: .mp3), .init(format: .aac), .init(format: .alac), .init(format: .flac),
                .init(format: .wav), .init(format: .aiff)],
               .color, 600, [apple("en-al/111961")], allow24Bit: true, extraAACProfiles: [.he, .heV2]),
    ]

    private static let rockboxModels: Set<String> = [
        "ipod-1", "ipod-2", "ipod-3", "ipod-4", "ipod-photo", "ipod-5", "ipod-5.5",
        "classic-2007", "classic-2008", "classic-2009", "mini-1", "mini-2", "nano-1", "nano-2"
    ]

    static let rockboxPresets = applePresets.filter { rockboxModels.contains($0.id) }.map { hardware in
        DevicePreset(id: "rockbox-\(hardware.id)", name: hardware.name, family: hardware.family,
                     year: hardware.year, firmware: .rockbox, capacitiesGB: hardware.capacitiesGB,
                     audio: [.init(format: .mp3), .init(format: .aac), .init(format: .flac), .init(format: .alac),
                             .init(format: .wav), .init(format: .aiff), .init(format: .ogg)],
                     artwork: hardware.artwork, artworkPixels: hardware.artwork == .color ? 300 : nil,
                     sources: [rockboxPorts, rockboxFormats, rockboxArtwork, identification], cdOnly: true, compact: hardware.compact)
    }

    static let all = applePresets + rockboxPresets
    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}
