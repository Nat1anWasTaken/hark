import Foundation

/// The languages services accept, by the codes they use. Names come from the
/// system; only codes it doesn't know are named here.
public enum Languages {
    private static let special = [
        "multi": "多語（可混用）",
        "cmn": "中文（普通話／國語）",
        "cmn_en": "中文＋英文",
        "es-bilingual-en": "西班牙文＋英文",
        "ar_en": "阿拉伯文＋英文",
        "en_ta": "坦米爾文＋英文",
        "en_ms": "馬來文＋英文",
        "cmn_en_ms_ta": "中文、馬來文、坦米爾文＋英文",
        "zh-TW": "中文（台灣，繁體）",
        "zh-Hant": "中文（繁體）",
        "zh-HK": "粵語（香港，繁體）",
        "zh-CN": "中文（中國，簡體）",
    ]

    public static func name(_ code: String) -> String {
        special[code] ?? Locale(identifier: "zh-Hant-TW").localizedString(forIdentifier: code) ?? code
    }

    public static func list(_ codes: String) -> [Choice] {
        codes.split(whereSeparator: \.isWhitespace).map { Choice(String($0), name(String($0))) }
    }

    /// Common languages by ISO 639-1 code, after "detect it" as the empty value.
    public static let iso = [Choice("", "自動偵測")] + isoCodes
    /// The same without automatic detection.
    public static let isoCodes = list("""
        en zh ja ko es fr de it pt nl ru uk pl cs sk ro hu el tr ar he fa hi bn ta ur th vi id ms tl sv no da fi et lv
        lt ca cy af sw
        """)
    public static let deepgramNova3 = list("""
        multi en en-US en-GB en-AU en-CA en-IN en-NZ zh zh-CN zh-TW zh-Hant zh-HK ja ko es es-419 fr fr-CA de de-CH it
        pt pt-BR pt-PT nl nl-BE ru uk pl cs sk sl hr sr bs bg mk ro hu el tr ar he fa hi bn mr gu kn ta te ml ur ne th
        vi id ms tl sv no da fi et lv lt is ca gl eu cy be ka hy az kk uz mn af sw am yo ha xh zu
        """)
    public static let deepgramNova3Medical = list("""
        multi en en-US en-GB en-AU en-CA en-IE en-IN en-NZ
        """)
    public static let deepgramNova2 = list("""
        multi en en-US en-GB en-AU en-IN en-NZ zh zh-CN zh-TW zh-HK ja ko es es-419 fr fr-CA de de-CH it pt pt-BR
        pt-PT nl nl-BE ru uk pl cs sk bg ro hu el tr hi th vi id ms sv no da fi et lv lt ca
        """)
    public static let englishOnly = list("""
        en en-US
        """)
    public static let speechmatics = list("""
        en cmn cmn_en yue ja ko es es-bilingual-en fr de it pt nl ru uk pl cs sk sl hr bg ro hu el tr ar ar_en he fa
        hi bn mr ta en_ta ur th vi id ms en_ms cmn_en_ms_ta tl sv no da fi et lv lt ca gl eu cy ga mt be ba mn ug sw
        eo ia
        """)
}
