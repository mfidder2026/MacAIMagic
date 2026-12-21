import XCTest
import SwiftUI
@testable import MacAIMagic

@MainActor final class CodeColorsTests: XCTestCase {
    /// "k:LDA n:#$01": the coloured pieces with the first letter of their kind.
    private func show(_ code: String, _ tag: String) -> String {
        let l = CodeColors.language(tag)!
        var open: CodeColors.Open?
        return code.components(separatedBy: "\n").map { line in
            let s = Array(line.utf8)
            return CodeColors.runs(s, l, open: &open).map { "\(String(describing: $0.kind).prefix(1)):" + String(decoding: s[$0.bytes], as: UTF8.self) }.joined(separator: " ")
        }.joined(separator: "|")
    }

    func testCommodoreBasic() {
        XCTAssertEqual(show("10 PRINT\"{clr}HALLO\":GOTO 10", "basic"), "l:10 k:PRINT s:\" e:{clr} s:HALLO\" k:GOTO n:10")
        // without spaces, as listings are typed; TOTAL is TO and TAL to the machine
        XCTAssertEqual(show("20 fori=1to10:poke53280,i:next", "c64basic"), "l:20 k:for n:1 k:to n:10 k:poke n:53280 k:next")
        XCTAssertEqual(show("30 IFA=1THENPRINTCHR$(147);TI$", "bas"), "l:30 k:IF n:1 k:THENPRINTCHR$ n:147 t:TI$")
        XCTAssertEqual(show("40 REM PRINT \"X\"", "basic"), "l:40 c:REM PRINT \"X\"")
        XCTAssertEqual(show("50 DATA 169,1,$FF,HALLO:READ A", "basic"), "l:50 k:DATA n:169 n:1 n:$FF s:HALLO k:READ")
        XCTAssertEqual(show("60 GRAPHIC 1,1:SCNCLR", "basic"), "l:60 k:GRAPHIC n:1 n:1 k:SCNCLR")
        XCTAssertEqual(show("Dim total As Integer ' som", "vb"), "k:Dim k:As c:' som", "whole words without a line number")
    }

    func testAssembler() {
        XCTAssertEqual(show("start:  lda #$01 ; rand\n        sta $d020,x", "6502"), "l:start: k:lda n:#$01 c:; rand|k:sta n:$d020 t:x")
        XCTAssertEqual(show("loop dex\n     bne loop\nborder = $d020", "acme"), "l:loop k:dex|k:bne|l:border n:$d020")
        XCTAssertEqual(show("!byte $00, %0101\n* = $0801", "asm"), "d:!byte n:$00 n:%0101|d:* n:$0801")
        XCTAssertEqual(show(".const KLEUR = 5\n!loop: inc.z $fb; jmp !loop-\nlda #<tekst // laag\n.text \"HOI\"", "kickass"),
                       "d:.const n:5|l:!loop: k:inc.z n:$fb k:jmp l:!loop|k:lda c:// laag|d:.text s:\"HOI\"")
        XCTAssertEqual(show("/* een\n twee */ rts", "asm"), "c:/* een|c: twee */ k:rts")
        XCTAssertEqual(show("    mov eax, 0x1f", "nasm"), "k:mov n:0x1f")
        // the start of a word in the middle of writing never crashes
        for t in ["!", "#", "#<", "$", "%", ".", "'", "'a", "\"", "*", "@", "lda #", "/*", "a:"] { _ = show(t, "6502"); _ = show("10 " + t, "basic"); _ = show(t, "swift"); _ = show(t, "html"); _ = show(t, "yaml") }
    }

    func testOtherLanguages() {
        XCTAssertEqual(show("let x: Int = 0x1F // tel\n/* a\nb */ func f()", "swift"), "k:let t:Int n:0x1F c:// tel|c:/* a|c:b */ k:func")
        XCTAssertEqual(show("s = \"\"\"een\ntwee\"\"\" # op", "python"), "s:\"\"\"een|s:twee\"\"\" c:# op")
        XCTAssertEqual(show("print(f\"a\\n{x}\")", "py"), "s:\"a e:\\n s:{x}\"")
        XCTAssertEqual(show("echo $HOME ${X}#1 'a' # b", "bash"), "k:echo d:$HOME d:${X} n:1 s:'a' c:# b")
        XCTAssertEqual(show("{\"a\": \"b\", \"n\": 12, \"t\": true}", "json"), "l:\"a\" s:\"b\" l:\"n\" n:12 l:\"t\" k:true")
        XCTAssertEqual(show("- naam: https://x.nl # c", "yaml"), "l:naam c:# c")
        XCTAssertEqual(show("<a href=\"x\">b &amp; c</a><!-- d", "html"), "k:<a l:href s:\"x\" k:> e:&amp; k:</a> c:<!-- d")
        XCTAssertEqual(show("+ja\n-nee\n@@ 1 @@\n x", "diff"), "a:+ja|r:-nee|d:@@ 1 @@|")
        XCTAssertEqual(show("Select a from t", "sql"), "k:Select k:from")
        XCTAssertNil(CodeColors.language(""))
        XCTAssertNil(CodeColors.language("text"))
        XCTAssertNotNil(CodeColors.language("Swift {1,3}"))
    }

    private let sample = "/* kop\n é🎉 */\nlet a = \"één\" // x\nfunc f() { return 1.5 }\n\n    if a == nil { print(\"\"\"\n lang\n\"\"\") }"

    /// Written letter by letter, it ends up the same as in one go, the text is untouched, and only new lines are read.
    func testWhileWriting() {
        let p = CodePainter()
        var text = ""
        for c in sample {
            text.append(c)
            XCTAssertEqual(String(p.paint(text, language: "swift").characters), text)
        }
        XCTAssertEqual(p.paint(text, language: "swift"), CodePainter().paint(sample, language: "swift"))
        XCTAssertLessThanOrEqual(p.lines, sample.count + sample.filter { $0 == "\n" }.count)
        XCTAssertEqual(String(p.paint("iets anders", language: "swift").characters), "iets anders")
        XCTAssertEqual(String(p.paint("10 REM", language: "basic").characters), "10 REM")
    }

    /// Nothing moves: every stage of writing is exactly as large with colours as without.
    func testTheSameSizeAsWithoutColours() {
        for (tag, code) in [("swift", sample), ("6502", "start: lda #$01 ; é\n sta $d020\n rts"), ("basic", "10 PRINT\"{clr}HOI\"\n20 GOTO10")] {
            for n in stride(from: 1, through: code.count, by: 3) {
                let part = String(code.prefix(n))
                func size<V: View>(_ v: V) -> NSSize { NSHostingView(rootView: v.font(.system(.callout, design: .monospaced)).fixedSize()).fittingSize }
                XCTAssertEqual(size(CodeText(code: part, language: tag)), size(Text(part)), "\(tag) \(n)")
            }
        }
    }

    func testSpeed() {
        let line = "    let waarde = berekening(\"tekst\", 12) // uitleg\n"
        let code = String(repeating: line, count: 1000)
        let p = CodePainter()
        var t = Date()
        _ = p.paint(code, language: "swift")
        let whole = Date().timeIntervalSince(t)
        t = Date()
        var more = code
        for _ in 0..<50 { more += "let x"; _ = p.paint(more, language: "swift") }
        let each = Date().timeIntervalSince(t) / 50
        print(String(format: "COLOURS 1,000 lines %.0f ms at once, %.2f ms for each new piece", whole * 1000, each * 1000))
        XCTAssertLessThan(each, 0.05)
    }
}
