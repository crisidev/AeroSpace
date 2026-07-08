import Common

// Fork-only feature. Upstream rejects native window borders as out of scope (issue #85), so
// this whole file is additive and isolated to keep `git merge upstream/main` conflict-free.
// The nested `[border]` table costs a single line in Config.swift + parseConfig.swift; the
// rest lives here. Mirrors the structure of parseGaps.swift.

struct WindowBorderConfig: ConvenienceMutable, Equatable, Sendable {
    var enabled: Bool
    var activeColor: String
    var inactiveColor: String
    var width: Int
    var radius: Int
    var inset: Int
    var opacity: Int
    var gradient: Gradient

    static let `default` = WindowBorderConfig(
        enabled: false,
        activeColor: "0xffe1e3e4",
        inactiveColor: "0xff494d64",
        width: 4,
        radius: 10,
        inset: 0,
        opacity: 100,
        gradient: .default,
    )

    struct Gradient: ConvenienceMutable, Equatable, Sendable {
        var enabled: Bool
        var activeColors: [String]
        var inactiveColors: [String]
        var angle: Int

        static let `default` = Gradient(enabled: false, activeColors: [], inactiveColors: [], angle: 45)
    }
}

private let windowBorderParser: [String: any ParserProtocol<WindowBorderConfig>] = [
    "enabled": Parser(\.enabled, parseBool),
    "active-color": Parser(\.activeColor, parseString),
    "inactive-color": Parser(\.inactiveColor, parseString),
    "width": Parser(\.width, parseInt),
    "radius": Parser(\.radius, parseInt),
    "inset": Parser(\.inset, parseInt),
    "opacity": Parser(\.opacity, parseInt),
    "gradient": Parser(\.gradient, parseWindowBorderGradient),
]

private let windowBorderGradientParser: [String: any ParserProtocol<WindowBorderConfig.Gradient>] = [
    "enabled": Parser(\.enabled, parseBool),
    "active-colors": Parser(\.activeColors, parseWindowBorderColorArray),
    "inactive-colors": Parser(\.inactiveColors, parseWindowBorderColorArray),
    "angle": Parser(\.angle, parseInt),
]

func parseWindowBorder(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> WindowBorderConfig {
    parseTable(raw, .default, windowBorderParser, backtrace, &c)
}

func parseWindowBorderGradient(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> WindowBorderConfig.Gradient {
    parseTable(raw, .default, windowBorderGradientParser, backtrace, &c)
}

// Local copy of `parseArrayOfStrings` (which is `private` in parseConfig.swift) built from the
// non-private `parseTomlArray` + `parseString` primitives.
private func parseWindowBorderColorArray(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<[String]> {
    parseTomlArray(raw, backtrace)
        .flatMap { arr in
            arr.enumerated().mapAllOrFailure { (index, elem) in
                parseString(elem, backtrace + .index(index))
            }
        }
}
