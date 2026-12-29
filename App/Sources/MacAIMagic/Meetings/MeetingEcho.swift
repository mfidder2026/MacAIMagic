import Foundation

/// Loudspeakers: the microphone hears the others too, so their words stand on both tracks. Kleoth's idea (its
/// ChannelAttribution.swift) that such words are not the user's; found here in the words themselves, without its code.
enum MeetingEcho {
    /// The echo comes a little later than the sound itself; the times of words are not exact either.
    static let earliest = -0.6, latest = 1.0
    /// So many words in a row, with so many letters, are no accident.
    static let row = 3, letters = 9
    /// After so many repeated words it is certain that loudspeakers are on: then a single word at the same delay is one too.
    static let certain = 12
    static let sameDelay = 0.3

    static func plain(_ s: String) -> [Character] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }.map { $0 }
    }

    /// The same word, or misheard by a letter or so.
    static func alike(_ a: [Character], _ b: [Character]) -> Bool {
        if a == b { return !a.isEmpty }
        let n = max(a.count, b.count), most = n / 4
        guard most > 0, abs(a.count - b.count) <= most else { return false }
        var last = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var now = [i] + [Int](repeating: 0, count: b.count)
            for j in b.indices { now[j + 1] = min(last[j + 1] + 1, now[j] + 1, last[j] + (a[i - 1] == b[j] ? 0 : 1)) }
            last = now
        }
        return last[b.count] <= most
    }

    /// The places in `mine` that only repeat what `theirs` says at that moment. Words the others did not say are never in it.
    static func repeated(_ mine: [HeardWord], _ theirs: [HeardWord]) -> Set<Int> {
        struct Pair { let i, j: Int; var length = 1, letters: Int; var before: Int? = nil; let delay: Double }
        let a = mine.map { plain($0.text) }, b = theirs.map { plain($0.text) }
        var pairs: [Pair] = [], from = 0
        // the last pairs of each of the words before, to go on from
        var starts: [Int: Range<Int>] = [:]
        for i in mine.indices {
            while from < theirs.count, theirs[from].start < mine[i].start - latest - 0.5 { from += 1 }
            let first = pairs.count
            var j = from
            while j < theirs.count, theirs[j].start <= mine[i].start - earliest {
                let delay = mine[i].start - theirs[j].start
                if delay >= earliest, delay <= latest, alike(a[i], b[j]) {
                    var p = Pair(i: i, j: j, letters: a[i].count, delay: delay)
                    // the word before, or one further when a word between was not understood
                    for back in 1...3 {
                        for k in starts[i - back] ?? 0..<0 where (1...3).contains(j - pairs[k].j) && pairs[k].length + 1 > p.length {
                            p.length = pairs[k].length + 1
                            p.letters = pairs[k].letters + a[i].count
                            p.before = k
                        }
                    }
                    pairs.append(p)
                }
                j += 1
            }
            starts[i] = first..<pairs.count
        }
        var out = Set<Int>(), delays: [Double] = []
        for k in pairs.indices.sorted(by: { pairs[$0].length > pairs[$1].length }) where pairs[k].length >= row && pairs[k].letters >= letters {
            var at: Int? = k
            while let p = at {
                if out.insert(pairs[p].i).inserted { delays.append(pairs[p].delay) }
                at = pairs[p].before
            }
        }
        guard out.count >= certain else { return out }
        let usual = delays.sorted()[delays.count / 2]
        for p in pairs where abs(p.delay - usual) <= sameDelay { out.insert(p.i) }
        return out
    }

    /// What the user said, without the echo of the others.
    static func own(_ mine: [HeardWord], _ theirs: [HeardWord]) -> [HeardWord] {
        let echo = repeated(mine, theirs)
        return echo.isEmpty ? mine : mine.indices.filter { !echo.contains($0) }.map { mine[$0] }
    }
}
