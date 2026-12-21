import SwiftUI

/// Colours for code in the chat, also while it is being written. Only the colour of a piece differs, never its font or
/// weight, so a line is as wide and as high with colours as without: nothing moves when a word turns into a keyword.
/// Line by line, from top to bottom, with what is open (a comment, a long string) carried along: a line that is finished
/// is never looked at again.
enum CodeColors {
    enum Kind: UInt8 { case plain, keyword, type, string, escape, number, comment, directive, label, added, removed }

    static func color(_ kind: Kind) -> Color? {
        switch kind {
        case .plain: return nil
        case .keyword: return Color(red: 1.00, green: 0.55, blue: 0.78)
        case .type: return Color(red: 0.45, green: 0.85, blue: 0.95)
        case .string: return Color(red: 1.00, green: 0.76, blue: 0.48)
        case .escape: return Color(red: 0.95, green: 0.60, blue: 0.45)
        case .number: return Color(red: 0.80, green: 0.72, blue: 1.00)
        case .comment: return Color(red: 0.55, green: 0.66, blue: 0.62)
        case .directive: return Color(red: 0.95, green: 0.85, blue: 0.50)
        case .label: return Color(red: 0.55, green: 0.80, blue: 1.00)
        case .added: return Color(red: 0.50, green: 0.90, blue: 0.62)
        case .removed: return Color(red: 1.00, green: 0.58, blue: 0.55)
        }
    }

    struct Run: Equatable { var bytes: Range<Int>; var kind: Kind }

    /// What the line before left open: the text that ends it.
    struct Open: Equatable { var end: [UInt8]; var kind: Kind }

    // MARK: - languages

    enum Family { case words, basic, asm, markup, diff }

    struct Language {
        var family = Family.words
        var keywords: Set<String> = []
        var types: Set<String> = []
        var line: [[UInt8]] = []
        var block: ([UInt8], [UInt8])?
        var quotes: [UInt8] = [UInt8(ascii: "\""), UInt8(ascii: "'")]
        /// Strings over more than one line.
        var long: [[UInt8]] = []
        /// SQL, BASIC.
        var anyCase = false
        /// @attribute, #include, $variable: these signs with the word after them.
        var signs: Set<UInt8> = []
        /// A capital starts a type.
        var capitals = false
        /// The word before a colon or an equals sign at the start of a line is a name (yaml, json, toml).
        var keys = false
        /// kickass: ; between instructions, no comment
        var semicolon = true
    }

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }
    private static func b(_ s: String) -> [UInt8] { Array(s.utf8) }
    private static let cTypes = "int char long short unsigned signed float double void bool size_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t"
    private static let cWords = "if else for while do switch case default break continue return goto sizeof struct union enum typedef static const extern volatile register inline true false NULL"

    private static let languages: [String: Language] = {
        var l: [String: Language] = [:]
        let slashes = [b("//")], stars = (b("/*"), b("*/"))
        func put(_ names: String, _ x: Language) { for n in words(names) { l[n] = x } }
        put("swift", Language(keywords: words("actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func get guard if import in indirect init inout internal is isolated lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self set some static struct subscript super switch throw throws true try typealias unowned var weak where while"),
                              line: slashes, block: stars, quotes: b("\""), long: [b("\"\"\"")], signs: Set(b("@#")), capitals: true))
        put("c h", Language(keywords: words(cWords), types: words(cTypes), line: slashes, block: stars, signs: Set(b("#"))))
        put("cpp c++ cc hpp cxx arduino ino objc objective-c objectivec metal", Language(keywords: words(cWords + " auto class public private protected virtual override final template typename namespace using new delete this nullptr try catch throw constexpr noexcept operator friend explicit mutable static_cast dynamic_cast reinterpret_cast const_cast co_await co_return concept requires self nil YES NO kernel device thread threadgroup"), types: words(cTypes + " string vector map id"), line: slashes, block: stars, signs: Set(b("#@"))))
        put("cs csharp c#", Language(keywords: words("abstract as async await base break case catch class const continue default delegate do else enum event explicit extern false finally fixed for foreach get if implicit in init interface internal is lock namespace new null operator out override params partial private protected public readonly record ref return sealed set sizeof static struct switch this throw true try typeof using var virtual volatile when where while with yield"), types: words("bool byte char decimal double dynamic float int long nint object sbyte short string uint ulong ushort void"), line: slashes, block: stars, long: [b("\"\"\"")], signs: Set(b("#")), capitals: true))
        put("java kotlin kt scala groovy dart", Language(keywords: words("abstract as assert async await break by case catch class companion const constructor continue data def default do else enum extends final finally for fun get if implements import in init inline instanceof interface internal is it late lateinit native new null object open operator out override package private protected public required return sealed set static super suspend switch synchronized this throw throws trait transient true false try typealias val var vararg void volatile when where while with yield"), types: words("boolean byte char double float int long short num bool"), line: slashes, block: stars, long: [b("\"\"\"")], signs: Set(b("@")), capitals: true))
        put("js javascript jsx mjs ts typescript tsx", Language(keywords: words("abstract as async await break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null of private protected public readonly return satisfies set static super switch this throw true try type typeof undefined var void while with yield"), types: words("any bigint boolean never number object string symbol unknown"), line: slashes, block: stars, long: [b("`")], signs: Set(b("@")), capitals: true))
        put("go golang", Language(keywords: words("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var"), types: words("any bool byte complex128 complex64 error float32 float64 int int16 int32 int64 int8 rune string uint uint16 uint32 uint64 uint8 uintptr"), line: slashes, block: stars, long: [b("`")]))
        // no ' as a quote: 'a is a lifetime
        put("rust rs zig", Language(keywords: words("as async await break const continue crate defer dyn else enum errdefer extern false fn for if impl in let loop match mod move mut null orelse pub ref return self Self static struct super trait true try type unsafe use var where while comptime"), types: words("bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize void"), line: slashes, block: stars, quotes: b("\""), signs: Set(b("#@")), capitals: true))
        put("php", Language(keywords: words("abstract and array as break callable case catch class clone const continue default do echo else elseif enum extends false final finally fn for foreach function global if implements include include_once instanceof interface isset list match namespace new null or private protected public readonly require require_once return static switch throw trait true try unset use var while yield"), types: words("bool float int iterable mixed object string void"), line: [b("//"), b("#")], block: stars, signs: Set(b("$")), capitals: true))
        put("py python python3", Language(keywords: words("and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return True try while with yield self"), types: words("bool bytes dict float int list object set str tuple"), line: [b("#")], long: [b("\"\"\""), b("'''")], signs: Set(b("@"))))
        put("rb ruby", Language(keywords: words("alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require attr_accessor puts"), line: [b("#")], signs: Set(b("@$")), capitals: true))
        put("sh bash zsh shell console terminal fish", Language(keywords: words("case do done elif else esac export fi for function if in local read return select set shift source then unset until while exit eval exec trap cd echo sudo"), line: [b("#")], signs: Set(b("$"))))
        put("powershell ps1 pwsh", Language(keywords: words("begin break catch class continue do else elseif end enum exit filter finally for foreach function if in param process return switch throw trap try until using while"), line: [b("#")], block: (b("<#"), b("#>")), anyCase: true, signs: Set(b("$"))))
        put("lua", Language(keywords: words("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"), line: [b("--")], block: (b("--[["), b("]]"))))
        put("sql sqlite postgres postgresql mysql", Language(keywords: words("add all alter and any as asc begin between by case check column commit constraint create cross database default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references replace returning right rollback select set table then trigger union unique update using values view virtual when where with"), types: words("bigint blob boolean char date decimal float int integer json numeric real serial text timestamp uuid varchar"), line: [b("--")], block: stars, anyCase: true))
        put("json jsonc json5", Language(keywords: words("true false null"), line: slashes, block: stars, quotes: b("\""), keys: true))
        put("yaml yml toml ini conf", Language(keywords: words("true false null yes no on off"), line: [b("#")], keys: true))
        put("dockerfile docker", Language(keywords: words("ADD ARG AS CMD COPY ENTRYPOINT ENV EXPOSE FROM HEALTHCHECK LABEL RUN SHELL USER VOLUME WORKDIR"), line: [b("#")], signs: Set(b("$"))))
        put("make makefile cmake", Language(keywords: words("define else endef endif export ifdef ifeq ifndef ifneq include override if elseif endif foreach endforeach function endfunction set add_executable target_link_libraries"), line: [b("#")], signs: Set(b("$"))))
        put("css scss less", Language(keywords: words("important auto none inherit initial flex grid block inline absolute relative fixed sticky"), block: stars, signs: Set(b("@#.")), keys: true))
        put("html xml svg xhtml plist vue svelte", Language(family: .markup))
        put("diff patch", Language(family: .diff))
        put("basic bas cbm cbmbasic c64basic c64-basic commodore commodore-basic basicv2 petcat vb vbnet vba qbasic freebasic", Language(family: .basic))
        put("asm assembly assembler 6502 6510 65c02 6502asm asm6502 acme ca65 dasm tass 64tass c64 c64asm nasm masm x86 x86asm arm armasm z80 gas s", Language(family: .asm))
        put("kickass kickassembler kick kickasm", Language(family: .asm, semicolon: false))
        return l
    }()

    /// The first word after the ```: "swift", "6502 asm", "js {1,3}", "language-python".
    static func language(_ tag: String) -> Language? {
        var t = tag.lowercased().split(whereSeparator: { " ,{:".contains($0) }).first.map(String.init) ?? ""
        if t.hasPrefix("language-") { t = String(t.dropFirst(9)) }
        return languages[t]
    }

    // MARK: - one line

    /// The pieces of a line that have a colour, in order. `open` is what is still open, before and after.
    static func runs(_ s: [UInt8], _ l: Language, open: inout Open?) -> [Run] {
        var out: [Run] = []
        func put(_ from: Int, _ to: Int, _ kind: Kind) {
            guard to > from, kind != .plain else { return }
            if let last = out.last, last.kind == kind, last.bytes.upperBound == from { out[out.count - 1].bytes = last.bytes.lowerBound..<to }
            else { out.append(Run(bytes: from..<to, kind: kind)) }
        }
        var i = 0
        if let o = open {
            guard let e = find(o.end, in: s, from: 0, escapes: o.kind == .string) else { put(0, s.count, o.kind); return out }
            put(0, e, o.kind)
            i = e
            open = nil
        }
        switch l.family {
        case .diff:
            guard let c = s.first else { return out }
            let head = starts(s, 0, b("+++")) || starts(s, 0, b("---")) || starts(s, 0, b("diff ")) || starts(s, 0, b("index "))
            put(0, s.count, head ? .comment : c == UInt8(ascii: "+") ? .added : c == UInt8(ascii: "-") ? .removed : c == UInt8(ascii: "@") ? .directive : .plain)
        case .markup: markup(s, from: i, open: &open, put)
        case .basic: basic(s, put)
        case .asm: asm(s, from: i, l, open: &open, put)
        case .words: plainWords(s, from: i, l, open: &open, put)
        }
        return out
    }

    private static func starts(_ s: [UInt8], _ i: Int, _ x: [UInt8]) -> Bool {
        guard i + x.count <= s.count else { return false }
        for k in x.indices where s[i + k] != x[k] { return false }
        return true
    }

    /// The place after `x`, looking from `from`; nil when it is not in this line.
    private static func find(_ x: [UInt8], in s: [UInt8], from: Int, escapes: Bool) -> Int? {
        var i = from
        while i < s.count {
            if escapes && s[i] == UInt8(ascii: "\\") { i += 2; continue }
            if starts(s, i, x) { return i + x.count }
            i += 1
        }
        return nil
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
    private static func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128 }
    private static func isWord(_ c: UInt8) -> Bool { isLetter(c) || isDigit(c) }
    private static func isHex(_ c: UInt8) -> Bool { isDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
    private static func end(_ s: [UInt8], _ i: Int, _ ok: (UInt8) -> Bool) -> Int { var j = i; while j < s.count && ok(s[j]) { j += 1 }; return j }
    private static func text(_ s: [UInt8], _ from: Int, _ to: Int) -> String { String(decoding: s[from..<to], as: UTF8.self) }

    /// A string on one line with its escapes; the place after it.
    private static func string(_ s: [UInt8], _ i: Int, _ put: (Int, Int, Kind) -> Void) -> Int {
        let q = s[i]
        var j = i + 1, from = i
        while j < s.count {
            if s[j] == UInt8(ascii: "\\"), j + 1 < s.count {
                put(from, j, .string); put(j, j + 2, .escape)
                j += 2; from = j
            } else if s[j] == q { put(from, j + 1, .string); return j + 1 } else { j += 1 }
        }
        put(from, s.count, .string)
        return s.count
    }

    private static func plainWords(_ s: [UInt8], from: Int, _ l: Language, open: inout Open?, _ put: (Int, Int, Kind) -> Void) {
        var i = from
        scan: while i < s.count {
            let c = s[i]
            if let (a, z) = l.block, starts(s, i, a) {
                guard let e = find(z, in: s, from: i + a.count, escapes: false) else { put(i, s.count, .comment); open = Open(end: z, kind: .comment); return }
                put(i, e, .comment); i = e; continue
            }
            // a # inside a word or a $# is no comment (sh); // after a colon is an address
            for x in l.line where starts(s, i, x) && (x != b("#") || i == 0 || s[i - 1] <= 32) && !(i > 0 && s[i - 1] == 58 && l.keys) {
                put(i, s.count, .comment); return
            }
            for x in l.long where starts(s, i, x) {
                guard let e = find(x, in: s, from: i + x.count, escapes: true) else { put(i, s.count, .string); open = Open(end: x, kind: .string); return }
                put(i, e, .string); i = e; continue scan
            }
            if l.quotes.contains(c) {
                let e = string(s, i, { _, _, _ in })
                let after = end(s, e, { $0 <= 32 })
                if l.keys && after < s.count && s[after] == 58 { put(i, e, .label) } else { _ = string(s, i, put) }
                i = e; continue
            }
            if isDigit(c) {
                let e = end(s, i, { isWord($0) || $0 == 46 })
                put(i, e, .number); i = e; continue
            }
            if l.signs.contains(c), i + 1 < s.count, isLetter(s[i + 1]) || s[i + 1] == UInt8(ascii: "{") && c == UInt8(ascii: "$") {
                let e = s[i + 1] == UInt8(ascii: "{") ? (find([UInt8(ascii: "}")], in: s, from: i, escapes: false) ?? s.count) : end(s, i + 1, isWord)
                put(i, e, .directive); i = e; continue
            }
            if isLetter(c) {
                var e = end(s, i, isWord)
                if l.keys { e = end(s, i, { isWord($0) || $0 == 45 || $0 == 46 }) }
                let w = text(s, i, e), look = l.anyCase ? w.lowercased() : w
                let after = end(s, e, { $0 <= 32 })
                if l.keys, after < s.count, s[after] == 58 || s[after] == 61, end(s, 0, { $0 <= 32 || $0 == 45 }) == i { put(i, e, .label) }
                else if l.keywords.contains(look) { put(i, e, .keyword) }
                else if l.types.contains(look) || (l.capitals && c >= 65 && c <= 90) { put(i, e, .type) }
                i = e; continue
            }
            i += 1
        }
    }

    private static func markup(_ s: [UInt8], from: Int, open: inout Open?, _ put: (Int, Int, Kind) -> Void) {
        var i = from, tag = false
        while i < s.count {
            let c = s[i]
            if starts(s, i, b("<!--")) {
                guard let e = find(b("-->"), in: s, from: i + 4, escapes: false) else { put(i, s.count, .comment); open = Open(end: b("-->"), kind: .comment); return }
                put(i, e, .comment); i = e
            } else if c == 60, i + 1 < s.count, isLetter(s[i + 1]) || [47, 33, 63].contains(s[i + 1]) {
                let e = end(s, i + 2, { isWord($0) || $0 == 45 || $0 == 58 })
                put(i, e, .keyword); i = e; tag = true
            } else if c == 62 || (c == 47 && tag) {
                if tag { put(i, i + 1, .keyword) }
                if c == 62 { tag = false }
                i += 1
            } else if c == 34 || c == 39 {
                guard tag || (i > 0 && s[i - 1] == 61) else { i += 1; continue }
                let e = find([c], in: s, from: i + 1, escapes: false) ?? s.count
                put(i, e, .string); i = e
            } else if c == 38, let e = find([59], in: s, from: i, escapes: false), e - i < 10 {
                put(i, e, .escape); i = e
            } else if isLetter(c) {
                let e = end(s, i, { isWord($0) || $0 == 45 || $0 == 58 })
                // an attribute, also on a line of its own
                if e < s.count && s[e] == 61 { put(i, e, .label) }
                i = e
            } else { i += 1 }
        }
    }

    // MARK: - Commodore BASIC

    /// The words of BASIC V2 (C64, VIC-20). The machine finds them anywhere, also without spaces: FORI=1TO10:PRINTI.
    private static let v2: [[UInt8]] = "PRINT# INPUT# RESTORE RETURN RIGHT$ VERIFY PRINT INPUT GOSUB CLOSE LEFT$ READ DATA NEXT GOTO THEN STEP STOP LOAD SAVE POKE CONT LIST OPEN GET# CHR$ STR$ MID$ TAB( SPC( PEEK WAIT END FOR DIM LET RUN DEF CMD SYS CLR NEW NOT AND SGN INT ABS USR FRE POS SQR RND LOG EXP COS SIN TAN ATN LEN VAL ASC GET REM GO IF ON OR TO FN"
        .split(separator: " ").map { Array($0.utf8) }.sorted { $0.count > $1.count }
    /// V3.5 and V7 (Plus/4, C128), and the BASICs of other machines: only as a word of its own.
    private static let later = words("AUTO BANK BEGIN BEND BOX CHAR CIRCLE COLLECT COLLISION COLOR COPY DCLEAR DCLOSE DELETE DIRECTORY DLOAD DO DOPEN DRAW DSAVE ELSE ENVELOPE EXIT FAST FILTER GRAPHIC HEADER HELP INSTR JOY KEY LOCATE LOOP MONITOR MOVSPR PAINT PLAY RENAME RENUMBER RESUME SCALE SCNCLR SCRATCH SLEEP SLOW SOUND SPRITE SPRCOLOR SPRDEF SPRSAV SSHAPE GSHAPE SWAP TEMPO TRAP TROFF TRON UNTIL USING VOL WHILE WIDTH WINDOW XOR SUB FUNCTION CALL SELECT CASE WEND ELSEIF ENDIF AS CONST CLS BYVAL BYREF PRIVATE PUBLIC MOD TRUE FALSE NOTHING")

    private static func basic(_ s: [UInt8], _ put: (Int, Int, Kind) -> Void) {
        let u = s.map { $0 >= 97 && $0 <= 122 ? $0 - 32 : $0 }
        var i = end(u, 0, { $0 <= 32 })
        let n = end(u, i, isDigit)
        // with a line number, words are found as the C64 does; without one (Visual Basic, QBasic) only whole ones
        let numbered = n > i
        put(i, n, .label)
        i = n
        var data = false
        while i < u.count {
            let c = u[i]
            if c == 34 {
                // {clr}, {down 3}: the way listings write the control characters in a string
                var j = i + 1, from = i
                while j < u.count, u[j] != 34 {
                    if u[j] == UInt8(ascii: "{"), let e = find([UInt8(ascii: "}")], in: u, from: j, escapes: false) {
                        put(from, j, .string); put(j, e, .escape); j = e; from = j
                    } else { j += 1 }
                }
                put(from, min(u.count, j + 1), .string)
                i = min(u.count, j + 1); continue
            }
            if c == 58 { data = false; i += 1; continue }
            if data && c > 32 && c != 44 {
                let e = end(u, i, { $0 != 44 && $0 != 58 && $0 != 34 })
                put(i, e, text(u, i, e).allSatisfy { $0.isHexDigit || " .+-$".contains($0) } ? .number : .string)
                i = max(e, i + 1); continue
            }
            if !numbered && c == 39 { put(i, u.count, .comment); return }
            if c == 63 { put(i, i + 1, .keyword); i += 1; continue }
            if isDigit(c) || (c == 46 && i + 1 < u.count && isDigit(u[i + 1])) {
                var e = end(u, i, { isDigit($0) || $0 == 46 })
                // 1E3, but not 1END
                if e < u.count, u[e] == 69, let x = Optional(end(u, e + 1, { $0 == 43 || $0 == 45 })), x < u.count, isDigit(u[x]) { e = end(u, x, isDigit) }
                put(i, e, .number); i = e; continue
            }
            // $D020 in the BASICs that know it, {…} outside a string
            if c == 36, i + 1 < u.count, isHex(u[i + 1]) { let e = end(u, i + 1, isHex); put(i, e, .number); i = e; continue }
            guard isLetter(c) else { i += 1; continue }
            let whole = end(u, i, isWord)
            let w = text(u, i, whole)
            if later.contains(w) { put(i, whole, .keyword); i = whole; continue }
            if let k = v2.first(where: { starts(u, i, $0) && (numbered || !isWord($0.last!) || i + $0.count == whole) }) {
                let name = text(k, 0, k.count)
                if name == "REM" { put(i, u.count, .comment); return }
                data = name == "DATA"
                put(i, i + k.count, .keyword)
                i += k.count; continue
            }
            // TI, TI$ and ST are the machine's own
            if numbered, w == "TI" || w == "ST" { put(i, whole < u.count && u[whole] == 36 ? whole + 1 : whole, .type); i = whole; continue }
            // the name of a variable ends where a word begins (IFA=1THEN, XANDY)
            var e = i + 1
            if numbered { while e < whole, !v2.contains(where: { starts(u, e, $0) }) { e += 1 } } else { e = whole }
            i = e
        }
    }

    // MARK: - assembler

    /// The 6502 with the undocumented instructions of the C64 and those of the 65C02.
    static let mos = words("adc and asl bcc bcs beq bit bmi bne bpl brk bvc bvs clc cld cli clv cmp cpx cpy dec dex dey eor inc inx iny jmp jsr lda ldx ldy lsr nop ora pha php pla plp rol ror rti rts sbc sec sed sei sta stx sty tax tay tsx txa txs tya slo rla sre rra sax lax dcp isc isb anc alr asr arr xaa ane axs sbx ahx sha shy shx tas shs las lxa bra phx phy plx ply stz trb tsb wai stp")

    private static func asm(_ s: [UInt8], from: Int, _ l: Language, open: inout Open?, _ put: (Int, Int, Kind) -> Void) {
        var i = from
        // the first word of an instruction, until it is seen; `after`: a name before it is a label
        var expect = true
        let indented = (s.first ?? 0) <= 32
        while i < s.count {
            let c = s[i]
            if (c == 59 && l.semicolon) || starts(s, i, b("//")) { put(i, s.count, .comment); return }
            if c == 59 || c == UInt8(ascii: "{") || c == UInt8(ascii: "}") { expect = true; i += 1; continue }
            if starts(s, i, b("/*")) {
                guard let e = find(b("*/"), in: s, from: i + 2, escapes: false) else { put(i, s.count, .comment); open = Open(end: b("*/"), kind: .comment); return }
                put(i, e, .comment); i = e; continue
            }
            if c == 34 { i = string(s, i, put); continue }
            if c == 39 {
                // 'A' or 'A
                let e = i + 2 < s.count && s[i + 2] == 39 ? i + 3 : min(s.count, i + 2)
                put(i, e, .string); i = e; continue
            }
            // #$20, $d020, %0101, #%11, 0x1f, 1fh
            var j = i
            if s[j] == 35 { j += 1; if j < s.count, s[j] == 60 || s[j] == 62 { j += 1 } }
            if j < s.count {
                let k = j + 1
                if s[j] == 36, k < s.count, isHex(s[k]) { let e = end(s, k, isHex); put(i, e, .number); i = e; expect = false; continue }
                if s[j] == 37, k < s.count, s[k] == 48 || s[k] == 49 || s[k] == 46 { let e = end(s, k, { [48, 49, 46, 35].contains($0) }); put(i, e, .number); i = e; expect = false; continue }
                if isDigit(s[j]) { let e = end(s, j, isWord); put(i, e, .number); i = e; expect = false; continue }
            }
            if s[i] == 35 { i += 1; if i < s.count, s[i] == 60 || s[i] == 62 { i += 1 }; continue }
            // !loop: and !loop+ (Kick Assembler), !byte (ACME), .byte, .const, @label:, .label
            if [33, 46, 64].contains(c), i + 1 < s.count, isLetter(s[i + 1]) {
                let e = end(s, i + 1, isWord)
                let colon = e < s.count && s[e] == 58
                put(i, colon ? e + 1 : e, colon || !expect ? .label : .directive)
                if colon { i = e + 1 } else { i = e; expect = false }
                continue
            }
            if c == 42 && expect { let e = end(s, i + 1, { $0 <= 32 }); put(i, i + 1, .directive); i = max(e, i + 1); expect = false; continue }
            guard isLetter(c) else { if c > 32 && c != 58 { expect = false }; i += 1; continue }
            let e = end(s, i, isWord), w = text(s, i, e).lowercased()
            let next = end(s, e, { $0 <= 32 })
            if e < s.count, s[e] == 58, expect { put(i, e + 1, .label); i = e + 1; continue }
            if expect, mos.contains(w), !(next < s.count && s[next] == 61) {
                put(i, e, .keyword); expect = false
                // lda.z, lda.abs
                if e + 1 < s.count, s[e] == 46, isLetter(s[e + 1]) { let x = end(s, e + 1, isWord); put(e, x, .keyword); i = x; continue }
            } else if expect, i == 0, !indented {
                // a name at the start of the line, before an instruction or an =
                put(i, e, .label)
                if next < s.count, s[next] == 61 { expect = false }
            } else if expect {
                // another processor's instruction, or a macro
                put(i, e, next < s.count && s[next] == 61 ? .label : .keyword); expect = false
            } else if (w == "x" || w == "y" || w == "a" || w == "s"), e - i == 1, i == 0 || !isWord(s[i - 1]) {
                put(i, e, .type)
            }
            i = e
        }
    }
}

/// Colours one block of code and keeps what it did: while the model writes, only the last line is looked at again.
@MainActor
final class CodePainter {
    /// Beyond this the rest stays without colours: a long listing would keep the chat busy.
    static let longest = 60_000
    private var tag: String?
    private var language: CodeColors.Language?
    private var doneText = ""
    private var done = AttributedString()
    private var open: CodeColors.Open?
    private var last: (code: String, painted: AttributedString)?
    /// Lines looked at, for the tests.
    private(set) var lines = 0

    func paint(_ code: String, language name: String) -> AttributedString {
        if name != tag { tag = name; language = CodeColors.language(name); reset() }
        guard let language else { return AttributedString(code) }
        if let last, last.code == code { return last.painted }
        if !code.utf8.starts(with: doneText.utf8) { reset() }
        var rest = code.utf8.dropFirst(doneText.utf8.count)
        // the finished lines go into `done`
        while doneText.utf8.count < Self.longest, let nl = rest.firstIndex(of: 10) {
            let line = String(code[rest.startIndex...nl])
            done += piece(line, language, &open)
            doneText += line
            rest = code.utf8[code.utf8.index(after: nl)...]
        }
        var after = open
        let tail = String(code[rest.startIndex...])
        let painted = done + (doneText.utf8.count < Self.longest && tail.utf8.count < Self.longest ? piece(tail, language, &after) : AttributedString(tail))
        last = (code, painted)
        return painted
    }

    private func reset() { doneText = ""; done = AttributedString(); open = nil; last = nil }

    private func piece(_ line: String, _ l: CodeColors.Language, _ open: inout CodeColors.Open?) -> AttributedString {
        lines += 1
        var bytes = Array(line.utf8)
        let nl = bytes.last == 10
        if nl { bytes.removeLast() }
        var out = AttributedString(), at = 0
        func add(_ from: Int, _ to: Int, _ kind: CodeColors.Kind) {
            guard to > from else { return }
            var a = AttributedString(String(decoding: bytes[from..<to], as: UTF8.self))
            if let c = CodeColors.color(kind) { a.foregroundColor = c }
            out += a
        }
        for r in CodeColors.runs(bytes, l, open: &open) {
            add(at, r.bytes.lowerBound, .plain)
            add(r.bytes.lowerBound, r.bytes.upperBound, r.kind)
            at = r.bytes.upperBound
        }
        add(at, bytes.count, .plain)
        if nl { out += AttributedString("\n") }
        return out
    }
}

/// Code as text with colours; the painter lives as long as the block is on screen.
struct CodeText: View {
    let code: String
    let language: String
    @State private var painter = CodePainter()
    var body: some View { Text(painter.paint(code, language: language)) }
}
