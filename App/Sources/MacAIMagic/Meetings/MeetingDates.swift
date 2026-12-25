import Foundation

/// "Vrijdag" in a conversation of a Tuesday is a date. The app works it out from the day of the recording and shows it
/// beside the words that were said; what is no single day ("volgende week") stays words.
enum MeetingDates {
    private static let days: [String: Int] = {
        var o: [String: Int] = [:]
        for names in [["zondag", "maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag"],
                      ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"],
                      ["sonntag", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag"],
                      ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"]] {
            for (i, n) in names.enumerated() { o[n] = i + 1 }
        }
        return o
    }()
    private static let months: [String: Int] = {
        var o: [String: Int] = [:]
        for names in [["januari", "februari", "maart", "april", "mei", "juni", "juli", "augustus", "september", "oktober", "november", "december"],
                      ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"],
                      ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober", "november", "dezember"],
                      ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre", "novembre", "décembre"]] {
            for (i, n) in names.enumerated() { o[n] = i + 1 }
        }
        return o
    }()
    private static let numbers = ["een": 1, "één": 1, "twee": 2, "drie": 3, "vier": 4, "vijf": 5, "zes": 6, "zeven": 7, "acht": 8, "negen": 9, "tien": 10,
                                  "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "ein": 1, "eine": 1, "einem": 1, "einer": 1, "zwei": 2, "drei": 3, "fünf": 5,
                                  "un": 1, "une": 1, "deux": 2, "trois": 3, "quatre": 4, "cinq": 5]
    private static let next: Set<String> = ["volgende", "next", "nächste", "nächsten", "nächster", "prochaine", "prochain"]
    private static let week: Set<String> = ["week", "woche", "semaine"]
    /// "Over twee weken" is a day. "Binnen twee weken" is too: the last one it may be.
    private static let ahead: Set<String> = ["over", "in", "binnen", "within", "innerhalb", "dans"]

    static func day(_ said: String, from: Date, calendar: Calendar = .current) -> Date? {
        let w = said.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !w.isEmpty else { return nil }
        let start = calendar.startOfDay(for: from)
        func plus(_ n: Int, _ unit: Calendar.Component = .day) -> Date? { calendar.date(byAdding: unit, value: n, to: start) }
        let text = " " + w.joined(separator: " ") + " "
        func has(_ any: [String]) -> Bool { any.contains { text.contains(" \($0) ") } }

        // 12 maart, maart 12, 12 maart 2027
        for (i, word) in w.enumerated() {
            guard let month = months[word] else { continue }
            let near = [i - 1, i + 1].compactMap { w.indices.contains($0) ? w[$0] : nil }
            guard let day = near.lazy.compactMap({ n in Int(n.filter(\.isNumber)).flatMap { (1...31).contains($0) && n.count <= 4 ? $0 : nil } }).first else { continue }
            let year = w.lazy.compactMap { $0.count == 4 ? Int($0) : nil }.first { (2000...2200).contains($0) }
            var c = calendar.dateComponents([.year], from: start)
            c.month = month
            c.day = day
            if let year { c.year = year }
            guard let found = calendar.date(from: c), calendar.component(.day, from: found) == day else { return nil }
            // without a year: the first such day that is not long past ("vorige week, 3 maart" stays this year)
            if year == nil, let old = plus(-60), found < old { return calendar.date(byAdding: .year, value: 1, to: found) }
            return found
        }
        if has(["overmorgen", "day after tomorrow", "übermorgen", "après demain"]) { return plus(2) }
        if has(["vandaag", "today", "heute", "vanmiddag", "vanavond", "tonight", "aujourd hui", "heute abend", "ce soir"]) { return start }
        for (i, word) in w.enumerated() where ahead.contains(word) && i + 2 < w.count {
            guard let n = Int(w[i + 1]) ?? numbers[w[i + 1]], n < 400 else { continue }
            let unit = w[i + 2]
            if ["dag", "dagen", "day", "days", "tag", "tage", "tagen", "jour", "jours"].contains(unit) { return plus(n) }
            if ["week", "weken", "weeks", "woche", "wochen", "semaine", "semaines"].contains(unit) { return plus(7 * n) }
            if ["maand", "maanden", "month", "months", "monat", "monate", "monaten", "mois"].contains(unit) { return plus(n, .month) }
        }
        for (i, word) in w.enumerated() {
            guard let day = days[word] else { continue }
            let to = (day - calendar.component(.weekday, from: start) + 7) % 7
            // "volgende week vrijdag", "vrijdag volgende week": the Friday of the week after this one, weeks beginning on Monday
            let around = Set(w[max(0, i - 2)..<min(w.count, i + 3)])
            if !around.isDisjoint(with: week), !around.isDisjoint(with: next) {
                let sinceMonday = (calendar.component(.weekday, from: start) + 5) % 7
                return plus(7 - sinceMonday + (day + 5) % 7)
            }
            // "vrijdag" said on a Friday is the next one
            return plus(to == 0 ? 7 : to)
        }
        // German "morgen" is also tomorrow; "maandagmorgen" is one word and "vrijdag morgen" was a weekday above
        if has(["morgen", "tomorrow", "demain", "morgenochtend", "morgenmiddag", "morgenavond"]) { return plus(1) }
        if has(["eind van de maand", "einde van de maand", "end of the month", "ende des monats", "fin du mois"]),
           let month = calendar.dateInterval(of: .month, for: start) { return calendar.date(byAdding: .day, value: -1, to: month.end) }
        return nil
    }
}
