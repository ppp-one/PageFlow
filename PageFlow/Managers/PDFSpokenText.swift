//
//  PDFSpokenText.swift
//  PageFlow
//
//  A PDF page's words as the voice gets them, and the way back from them to
//  the page, so the sentence and the word being spoken can be painted.
//
//  A PDF gives its text as it was set in print, which is not how it is read
//  aloud. Four things are put right here:
//  - the line breaks inside a paragraph, and words split by a hyphen;
//  - the lines every page repeats (running heads, page numbers);
//  - letters a font gives the wrong codes for ("%ow" for "flow");
//  - the short forms of a scientific text ("Fig.", "±", "5 µm").
//

import AppKit

/// Text being rewritten for the voice. `map` holds, for each UTF-16 unit, its
/// place in the page's string.
struct MappedUnits {
    var units: [unichar] = []
    var map: [Int] = []

    /// Replaces what `regex` finds. A nil from `replacement` leaves the match as it is.
    /// The new units share the old ones' places, the first with the first and the last with the last.
    mutating func replace(_ regex: NSRegularExpression, with replacement: (NSTextCheckingResult, NSString) -> String?) {
        let string = NSString(characters: units, length: units.count)
        let matches = regex.matches(in: string as String, range: NSRange(location: 0, length: string.length))
        guard !matches.isEmpty else { return }
        var newUnits: [unichar] = []
        var newMap: [Int] = []
        newUnits.reserveCapacity(units.count)
        newMap.reserveCapacity(units.count)
        var cursor = 0
        for match in matches {
            let range = match.range
            guard range.location >= cursor, range.length > 0, let new = replacement(match, string) else { continue }
            newUnits.append(contentsOf: units[cursor..<range.location])
            newMap.append(contentsOf: map[cursor..<range.location])
            let added = Array(new.utf16)
            let first = map[range.location]
            let last = map[NSMaxRange(range) - 1]
            for index in added.indices {
                newUnits.append(added[index])
                newMap.append(added.count == 1 ? first : first + (last - first) * index / (added.count - 1))
            }
            cursor = NSMaxRange(range)
        }
        newUnits.append(contentsOf: units[cursor...])
        newMap.append(contentsOf: map[cursor...])
        units = newUnits
        map = newMap
    }

    mutating func replace(_ regex: NSRegularExpression, with new: String) {
        replace(regex) { _, _ in new }
    }
}

/// The lines a document repeats at the top and the bottom of its pages: a
/// journal's name, the article's reference, the page number. They are not
/// part of the text, and the voice leaves them out.
struct PDFPageFurniture {
    static let none = PDFPageFurniture(pages: [])

    /// How many lines from a page's top and from its bottom are looked at.
    static let depth = 3
    /// A line counts when at least this many pages have it, and this share of them.
    private static let fewestPages = 3
    private static let pageShare = 0.4

    private let keys: Set<String>

    init(pages: [String]) {
        var counts: [String: Int] = [:]
        for page in pages {
            let lines = page.components(separatedBy: .newlines).map(Self.key).filter { !$0.isEmpty }
            for key in Set(lines.prefix(Self.depth) + lines.suffix(Self.depth)) { counts[key, default: 0] += 1 }
        }
        let needed = max(Self.fewestPages, Int((Double(pages.count) * Self.pageShare).rounded(.up)))
        keys = Set(counts.filter { $0.value >= needed }.keys)
    }

    /// A line with its numbers made alike, so "Page 7" and "Page 8" are one line.
    static func key(_ line: String) -> String {
        var key = ""
        var inNumber = false
        for character in line.trimmingCharacters(in: .whitespaces) {
            if character.isNumber {
                if !inNumber { key.append("#") }
                inNumber = true
            } else {
                key.append(character)
                inNumber = false
            }
        }
        return key
    }

    func contains(_ line: String) -> Bool {
        !keys.isEmpty && keys.contains(Self.key(line))
    }
}

/// Letters that a document's font gives the wrong codes for.
///
/// Some PDFs (many journal articles) hold a joined pair of letters such as
/// "fl" or "fi" as one shape, and do not say which letters it stands for. The
/// text then has a symbol in the word: "%ow" for "flow", "signi#cant", "e&ect".
/// Which symbol stands for which letters differs from document to document,
/// so it is learned from the document: a symbol inside words counts as a pair
/// of letters when that pair makes real words of several of them.
struct PDFGlyphRepair {
    static let none = PDFGlyphRepair()

    /// Symbol to letters.
    private(set) var letters: [String: String] = [:]
    /// The document's "(" right after a word or a number is a narrow space ("Fig.(5", "30(mV").
    private(set) var spaceGlyph = false
    /// The document's "!" in front of a unit is the micro sign ("5 !m").
    private(set) var microGlyph = false

    var isEmpty: Bool { letters.isEmpty }

    private static let ligatures = ["fi", "fl", "ff", "ffi", "ffl", "ft", "Th"]
    /// Symbols that are at home inside a word or a web address.
    private static let wordSymbols: Set<String> = ["-", "/", ".", "_", "@", ":", ";", ",", ")", "]", "}", "\\"]
    /// Symbols that are at home in front of a word.
    private static let openers: Set<String> = ["(", "[", "{", "\"", "'"]
    /// Different words a symbol must make whole: fewer once the document is known to have the fault.
    private static let wordsNeeded = 3
    private static let wordsNeededInFaultyDocument = 2
    private static let spaceGlyphsNeeded = 5
    private static let microGlyphsNeeded = 2

    private static let glued = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])([A-Za-z]*)([!-/:-@\[-`{-~])([a-z]+)(?![A-Za-z])"#)
    private static let gluedParenthesis = try! NSRegularExpression(pattern: #"(?<=[A-Za-z0-9.])\("#)
    private static let micro = try! NSRegularExpression(pattern: #"(?<![A-Za-z])!(?=(?:m|s|l|L|g|M|A|V|W|F|N)(?![A-Za-z]))"#)

    init() {}

    /// Learns from a sample of the document's text. `isWord` says whether a string is a correct word.
    init(sample: String, isWord: (String) -> Bool) {
        let text = sample as NSString
        let whole = NSRange(location: 0, length: text.length)
        var tokens: [String: (prefix: String, symbol: String, suffix: String, count: Int)] = [:]
        Self.glued.enumerateMatches(in: sample, range: whole) { match, _, _ in
            guard let match else { return }
            let token = text.substring(with: match.range)
            tokens[token, default: (text.substring(with: match.range(at: 1)), text.substring(with: match.range(at: 2)),
                                    text.substring(with: match.range(at: 3)), 0)].count += 1
        }

        struct Tally {
            var words = 0
            var uses = 0
        }
        var made: [String: [String: Tally]] = [:]
        var natural: [String: Int] = [:]
        var known: [String: Bool] = [:]
        func word(_ string: String) -> Bool {
            if let answer = known[string] { return answer }
            let answer = isWord(string)
            known[string] = answer
            return answer
        }
        for token in tokens.values where !Self.wordSymbols.contains(token.symbol) {
            // The symbol as it is: an opening bracket or quote in front of a word, an apostrophe in one.
            let isNatural = token.prefix.isEmpty
                ? Self.openers.contains(token.symbol) && token.suffix.count >= 2 && word(token.suffix)
                : word(token.prefix + token.symbol + token.suffix)
            if isNatural { natural[token.symbol, default: 0] += token.count }
            for ligature in Self.ligatures where token.prefix.isEmpty || ligature.first?.isLowercase == true {
                guard word(token.prefix + ligature + token.suffix) else { continue }
                made[token.symbol, default: [:]][ligature, default: Tally()].words += 1
                made[token.symbol, default: [:]][ligature, default: Tally()].uses += token.count
            }
        }
        func learn(needing needed: Int) {
            for (symbol, tallies) in made where letters[symbol] == nil {
                let ranked = tallies.sorted { ($0.value.words, $0.value.uses) > ($1.value.words, $1.value.uses) }
                guard let best = ranked.first, best.value.words >= needed,
                      best.value.uses > 2 * (natural[symbol] ?? 0),
                      ranked.count < 2 || best.value.words > ranked[1].value.words else { continue }
                letters[symbol] = best.key
            }
        }
        learn(needing: Self.wordsNeeded)
        guard !letters.isEmpty else { return }
        learn(needing: Self.wordsNeededInFaultyDocument)

        // Shapes that are not letters cannot be learned from words. They are
        // taken only in a document that has the fault, and only where the
        // symbol makes no sense as itself.
        if letters["("] == nil {
            let gluedCount = Self.gluedParenthesis.numberOfMatches(in: sample, range: whole)
            let opened = sample.filter { $0 == "(" }.count
            let closed = sample.filter { $0 == ")" }.count
            spaceGlyph = gluedCount >= Self.spaceGlyphsNeeded && opened - closed >= gluedCount / 2
        }
        if letters["!"] == nil {
            microGlyph = Self.micro.numberOfMatches(in: sample, range: whole) >= Self.microGlyphsNeeded
        }
    }

    /// Learns with the Mac's own word list for `language` (a code such as "en"). Without one, nothing is learned.
    static func learned(from sample: String, language: String?) -> PDFGlyphRepair {
        guard let language, sample.unicodeScalars.contains(where: { $0.value >= 0x21 && $0.value <= 0x26 }) else { return .none }
        let checker = NSSpellChecker.shared
        let available = checker.availableLanguages
        guard let name = available.first(where: { $0 == language }) ?? available.first(where: { $0.hasPrefix(language) }) else {
            return .none
        }
        return PDFGlyphRepair(sample: sample) { word in
            checker.checkSpelling(of: word, startingAt: 0, language: name, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
                .location == NSNotFound
        }
    }

    func apply(to text: inout MappedUnits) {
        guard !isEmpty else { return }
        for (symbol, ligature) in letters {
            let escaped = NSRegularExpression.escapedPattern(for: symbol)
            // "Th" starts a word. The others can be anywhere in one.
            let pattern = ligature.first?.isUppercase == true
                ? "(?<![A-Za-z0-9])\(escaped)(?=[a-z])"
                : "(?<=[A-Za-z])\(escaped)|(?<![A-Za-z0-9])\(escaped)(?=[a-z])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            text.replace(regex, with: ligature)
        }
        if spaceGlyph { text.replace(Self.gluedParenthesis, with: " ") }
        if microGlyph { text.replace(Self.micro, with: "μ") }
    }
}

/// The short forms of a scientific text, written out as they are said.
/// Every voice then reads them the same way, and "Fig." no longer looks like
/// the end of a sentence.
enum ScienceSpeech {
    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are fixed text, checked by the tests.
        try! NSRegularExpression(pattern: pattern)
    }

    private static func alternatives(_ keys: some Sequence<String>) -> String {
        keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
    }

    // Joined letters with codes of their own, and spaces that are not the plain one.
    private static let presentationForms = ["ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl", "ﬅ": "ft", "ﬆ": "st"]
    private static let presentationForm = regex("[ﬀ-ﬆ]")
    private static let oddSpace = regex("[\u{00A0}\u{2002}-\u{200A}\u{202F}\u{205F}]")
    private static let softHyphen = regex("\u{00AD}")

    /// A citation's numbers in brackets: "[12]", "[3, 4]", "[5–8]".
    private static let citation = regex(#" ?\[\d{1,3}(?:\s?[,–-]\s?\d{1,3})*\]"#)

    /// A citation's numbers set small and high, which the text has right
    /// after a word or its stop: "the reference instrument37." Taken out only
    /// in a document that has many (`hasSuperscriptCitations`).
    private static let superscriptCitation = regex(#"([a-z]{3}[)”’]?[.,;]?)(\d{1,3}(?:[,–-]\d{1,3})*)(?=[\s.,;:)]|$)"#)
    private static let citationNumbersNeeded = 8

    /// Whether a document marks its citations with small numbers after the
    /// words: many different numbers stand right after words. A text about
    /// "python3" and "base64" has few.
    static func hasSuperscriptCitations(in sample: String) -> Bool {
        let text = sample as NSString
        var numbers = Set<String>()
        for match in superscriptCitation.matches(in: sample, range: NSRange(location: 0, length: text.length)) {
            text.substring(with: match.range(at: 2)).split(whereSeparator: { !$0.isNumber }).forEach { numbers.insert(String($0)) }
        }
        return numbers.count >= citationNumbersNeeded
    }

    private static let abbreviations: [(NSRegularExpression, String)] = [
        (regex(#"\bFigs\.[ ]?"#), "Figures "),
        (regex(#"\bFig\.[ ]?"#), "Figure "),
        (regex(#"\bEqs\.[ ]?"#), "Equations "),
        (regex(#"\bEq\.[ ]?"#), "Equation "),
        (regex(#"\bRefs\.[ ]?(?=[\[\d])"#), "References "),
        (regex(#"\bRef\.[ ]?(?=[\[\d])"#), "Reference "),
        (regex(#"\bSect?\.[ ]?(?=[S\d])"#), "Section "),
        (regex(#"\bTab\.[ ]?(?=[S\d])"#), "Table "),
        (regex(#"\bca\.[ ]?(?=[\d~∼≈<>])"#), "about "),
        (regex(#"\bapprox\.[ ]?"#), "approximately "),
        (regex(#"\bi\.[ ]?e\.,?"#), "that is,"),
        (regex(#"\be\.[ ]?g\.,?"#), "for example,"),
        (regex(#"\bvs\.?(?= )"#), "versus"),
        (regex(#"\bcf\.(?= )"#), "compare"),
        // The stop stays where the sentence may end with it ("… et al. The method …").
        (regex(#"\bet al\.(?=,| [a-z(\[\d])"#), "et al"),
    ]

    private static let units: [String: (one: String, many: String)] = {
        var units: [String: (String, String)] = [:]
        func add(_ symbols: [String], _ one: String, _ many: String? = nil) {
            for symbol in symbols { units[symbol] = (one, many ?? one + "s") }
        }
        add(["μm", "µm"], "micrometre")
        add(["nm"], "nanometre")
        add(["mm"], "millimetre")
        add(["cm"], "centimetre")
        add(["km"], "kilometre")
        add(["μs", "µs"], "microsecond")
        add(["ms"], "millisecond")
        add(["ns"], "nanosecond")
        add(["min"], "minute")
        add(["μL", "µL", "μl", "µl"], "microlitre")
        add(["mL", "ml"], "millilitre")
        add(["μg", "µg"], "microgram")
        add(["mg"], "milligram")
        add(["ng"], "nanogram")
        add(["kg"], "kilogram")
        add(["Hz"], "hertz", "hertz")
        add(["kHz"], "kilohertz", "kilohertz")
        add(["MHz"], "megahertz", "megahertz")
        add(["GHz"], "gigahertz", "gigahertz")
        add(["μV", "µV"], "microvolt")
        add(["mV"], "millivolt")
        add(["kV"], "kilovolt")
        add(["V"], "volt")
        add(["μW", "µW"], "microwatt")
        add(["mW"], "milliwatt")
        add(["kW"], "kilowatt")
        add(["W"], "watt")
        add(["μA", "µA"], "microamp")
        add(["mA"], "milliamp")
        add(["Pa"], "pascal")
        add(["hPa"], "hectopascal")
        add(["kPa"], "kilopascal")
        add(["MPa"], "megapascal")
        add(["dB"], "decibel")
        add(["eV"], "electronvolt")
        add(["keV"], "kiloelectronvolt")
        add(["ppm"], "part per million", "parts per million")
        add(["ppb"], "part per billion", "parts per billion")
        add(["°C"], "degree Celsius", "degrees Celsius")
        add(["°F"], "degree Fahrenheit", "degrees Fahrenheit")
        add(["L/min", "l/min", "lpm"], "litre per minute", "litres per minute")
        add(["mL/min", "ml/min"], "millilitre per minute", "millilitres per minute")
        add(["m/s"], "metre per second", "metres per second")
        add(["cm/s"], "centimetre per second", "centimetres per second")
        add(["mm/s"], "millimetre per second", "millimetres per second")
        add(["μg/m3", "µg/m3", "μg/m³", "µg/m³"], "microgram per cubic metre", "micrograms per cubic metre")
        add(["mg/m3", "mg/m³"], "milligram per cubic metre", "milligrams per cubic metre")
        add(["cm3", "cm³"], "cubic centimetre")
        add(["m3", "m³"], "cubic metre")
        add(["/cc", "/cm3", "/cm³"], "per cubic centimetre", "per cubic centimetre")
        add(["#/cc", "#/cm3", "#/cm³"], "particle per cubic centimetre", "particles per cubic centimetre")
        return units
    }()
    /// A number, then a unit.
    /// "5 µm" is five micrometres, and "a 5-µm particle" a five-micrometre one.
    private static let unit = regex(#"(?<![\d.,A-Za-z])(\d+(?:[.,]\d+)*)( ?|- ?)("# + alternatives(units.keys) + #")(?![A-Za-z0-9/])"#)
    /// A unit by itself in brackets, as on a figure's axis: "Diameter (mm)".
    /// Not the units of one letter, and not "min", which is also "minimum".
    private static let bracketedUnit = regex(#"\(("# + alternatives(units.keys.filter { $0.count >= 2 && $0 != "min" }) + #")\)"#)
    /// "1 s" and "30 s": only with the space, so "the 1980s" stays.
    private static let seconds = regex(#"(?<![\d.,A-Za-z])(\d+(?:[.,]\d+)*) s(?![A-Za-z0-9/'’])"#)

    private static let symbols: [String: String] = [
        "±": " plus or minus ", "≈": " approximately ", "∼": " about ", "≤": " less than or equal to ",
        "≥": " greater than or equal to ", "≪": " much less than ", "≫": " much greater than ", "×": " times ",
        "÷": " divided by ", "≠": " not equal to ", "∝": " proportional to ", "∞": " infinity ", "√": " square root of ",
        "°": " degrees ", "®": "", "™": "", "©": "", "•": " ", "·": " ",
    ]
    private static let symbol = regex("[" + symbols.keys.joined() + "]")
    private static let tildeNumber = regex(#"~ ?(?=\d)"#)
    private static let numberRange = regex(#"(?<=\d) ?– ?(?=\d)"#)
    private static let minusNumber = regex(#"−(?=\d)"#)
    private static let minus = regex(#" ?− ?"#)
    private static let equals = regex(#"(?<=[\w)\]]) ?= ?(?=[\w(\[+−-])"#)
    private static let greater = regex(#"(?<=[\w)\]%]) ?> ?(?=[\w(\[+−-])"#)
    private static let less = regex(#"(?<=[\w)\]%]) ?< ?(?=[\w(\[+−-])"#)

    private static let greek: [String: String] = [
        "α": "alpha", "β": "beta", "γ": "gamma", "δ": "delta", "ε": "epsilon", "ζ": "zeta", "η": "eta", "θ": "theta",
        "κ": "kappa", "λ": "lambda", "μ": "mu", "µ": "mu", "ν": "nu", "ξ": "xi", "π": "pi", "ρ": "rho", "σ": "sigma",
        "τ": "tau", "φ": "phi", "χ": "chi", "ψ": "psi", "ω": "omega", "Γ": "gamma", "Δ": "delta", "∆": "delta",
        "Θ": "theta", "Λ": "lambda", "Π": "pi", "Σ": "sigma", "Φ": "phi", "Ψ": "psi", "Ω": "omega",
    ]
    /// A Greek letter by itself, as in a formula. Greek words are left alone.
    private static let greekLetter = regex(#"(?<![\p{Greek}µ∆])["# + greek.keys.joined() + #"](?![\p{Greek}µ∆])"#)
    private static let spaces = regex(" {2,}")

    static func apply(to text: inout MappedUnits, superscriptCitations: Bool = false) {
        text.replace(presentationForm) { match, string in presentationForms[string.substring(with: match.range)] }
        text.replace(oddSpace, with: " ")
        text.replace(softHyphen, with: "")
        text.replace(spaces, with: " ")
        text.replace(citation, with: "")
        if superscriptCitations { text.replace(superscriptCitation) { match, string in string.substring(with: match.range(at: 1)) } }
        for (pattern, words) in abbreviations { text.replace(pattern, with: words) }
        text.replace(unit) { match, string in
            guard let name = units[string.substring(with: match.range(at: 3))] else { return nil }
            let number = string.substring(with: match.range(at: 1))
            let isCompound = string.substring(with: match.range(at: 2)).hasPrefix("-")
            return number + " " + (number == "1" || isCompound ? name.one : name.many)
        }
        text.replace(bracketedUnit) { match, string in
            units[string.substring(with: match.range(at: 1))].map { "(\($0.many))" }
        }
        text.replace(seconds) { match, string in
            let number = string.substring(with: match.range(at: 1))
            return number + (number == "1" ? " second" : " seconds")
        }
        text.replace(symbol) { match, string in symbols[string.substring(with: match.range)] }
        text.replace(tildeNumber, with: "about ")
        text.replace(numberRange, with: " to ")
        text.replace(minusNumber, with: "minus ")
        text.replace(minus, with: " minus ")
        text.replace(equals, with: " equals ")
        text.replace(greater, with: " greater than ")
        text.replace(less, with: " less than ")
        text.replace(greekLetter) { match, string in greek[string.substring(with: match.range)].map { " \($0) " } }
        text.replace(spaces, with: " ")
    }
}

/// A page's words as the voice gets them.
///
/// A PDF breaks its text at the end of every printed line, and a voice given
/// that text stops at each one. Here the lines of a paragraph are joined with
/// spaces, and a word split by a hyphen at a line's end is made whole. A
/// short line still ends its paragraph (a heading, a list row, a paragraph's
/// last line), unless its sentence plainly runs on into the next line.
/// `map` leads from this text back to the page's own.
struct PDFSpokenText {
    let text: String
    /// For each UTF-16 unit of `text`, its place in the page's string, and
    /// one more entry for the end.
    private let map: [Int]

    /// A line shorter than this share of the page's usual line ends a paragraph.
    private static let shortLineShare = 0.6

    init(page string: String, furniture: PDFPageFurniture = .none, glyphs: PDFGlyphRepair = .none,
         superscriptCitations: Bool = false) {
        let source = string as NSString
        var lines: [NSRange] = []
        source.enumerateSubstrings(in: NSRange(location: 0, length: source.length),
                                   options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            lines.append(range)
        }
        func isBlank(_ line: NSRange) -> Bool {
            source.substring(with: line).trimmingCharacters(in: .whitespaces).isEmpty
        }
        // Without the lines every page has at its top and its bottom.
        let filled = lines.indices.filter { !isBlank(lines[$0]) }
        let edges = Set(filled.prefix(PDFPageFurniture.depth) + filled.suffix(PDFPageFurniture.depth))
        lines = lines.indices.filter { !edges.contains($0) || !furniture.contains(source.substring(with: lines[$0])) }.map { lines[$0] }

        // A line of numbers alone is not read: the marks on a figure's axes,
        // a row of a table, an equation's number. Nor is a figure's "(a)".
        // It still parts the lines around it, as an empty line does.
        func isSilent(_ line: NSRange) -> Bool {
            let words = source.substring(with: line).replacingOccurrences(of: #"\([A-Za-z]\)"#, with: "", options: .regularExpression)
            return !words.unicodeScalars.contains(where: CharacterSet.letters.contains)
        }
        let lengths = lines.map { isSilent($0) ? 0 : source.substring(with: $0).trimmingCharacters(in: .whitespaces).utf16.count }
        let sorted = lengths.filter { $0 > 0 }.sorted()
        let usual = sorted.isEmpty ? 0 : sorted[sorted.count / 2]

        func isIn(_ set: CharacterSet, _ unit: unichar) -> Bool {
            Unicode.Scalar(unit).map(set.contains) ?? false
        }
        let hyphens: Set<unichar> = [0x2D, 0xAD, 0x2010]
        let sentenceEnds: Set<unichar> = [0x2E, 0x21, 0x3F, 0x3A]   // . ! ? :
        // A line that starts or ends with one of these is a piece of a formula
        // ("Qa" / "= 0.19" / "L/min"): small letters set low get lines of their own.
        let joints = Set("=<>≤≥±+−×/,;".utf16)

        var units: [unichar] = []
        var map: [Int] = []
        for (index, line) in lines.enumerated() {
            if lengths[index] > 0 {
                for offset in line.location..<NSMaxRange(line) {
                    units.append(source.character(at: offset))
                    map.append(offset)
                }
            }
            guard index + 1 < lines.count else { break }
            let next = lines[index + 1]
            let end = NSMaxRange(line)
            if lengths[index] == 0 || lengths[index + 1] == 0 {
                units.append(0x0A)
                map.append(end)
            } else if line.length >= 2, hyphens.contains(source.character(at: end - 1)),
                      isIn(.letters, source.character(at: end - 2)),
                      isIn(.lowercaseLetters, source.character(at: next.location)) {
                // "exam-" and "ple" on the next line: one word.
                units.removeLast()
                map.removeLast()
            } else if line.length >= 2, source.character(at: end - 1) == 0x2D,
                      isIn(.alphanumerics, source.character(at: end - 2)),
                      isIn(.alphanumerics, source.character(at: next.location)) {
                // "OPS-" and "OS", "21501-" and "4": one name, with its hyphen.
            } else {
                // "…the kernel checks" then "every request…": one sentence, whatever the line's length.
                var last = end - 1
                while last > line.location, isIn(.whitespaces, source.character(at: last)) { last -= 1 }
                var first = next.location
                while first < NSMaxRange(next) - 1, isIn(.whitespaces, source.character(at: first)) { first += 1 }
                var lineStart = line.location
                while lineStart < last, isIn(.whitespaces, source.character(at: lineStart)) { lineStart += 1 }
                let isFormula = joints.contains(source.character(at: first)) || joints.contains(source.character(at: last))
                    || joints.contains(source.character(at: lineStart))
                let runsOn = isFormula || (!sentenceEnds.contains(source.character(at: last))
                    && isIn(.lowercaseLetters, source.character(at: first)))
                let isShort = Double(lengths[index]) < Double(usual) * Self.shortLineShare
                units.append(isShort && !runsOn ? 0x0A : 0x20)
                map.append(end)
            }
        }
        var mapped = MappedUnits(units: units, map: map)
        glyphs.apply(to: &mapped)
        ScienceSpeech.apply(to: &mapped, superscriptCitations: superscriptCitations)
        self.text = String(utf16CodeUnits: mapped.units, count: mapped.units.count)
        self.map = mapped.map + [source.length]
    }

    var hasWords: Bool {
        text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// Where a range of `text` is in the page's string.
    func pageRange(for range: NSRange) -> NSRange? {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) < map.count else { return nil }
        let start = map[range.location]
        let end = map[NSMaxRange(range) - 1] + 1
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// Where a place in the page's string is in `text`.
    func offset(forPageOffset pageOffset: Int) -> Int {
        var low = 0
        var high = map.count - 1
        while low < high {
            let middle = (low + high) / 2
            if map[middle] < pageOffset { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
