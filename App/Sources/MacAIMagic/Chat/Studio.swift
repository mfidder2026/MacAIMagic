import Foundation

/// One part in the Studio: the director (regisseur) or an agent it hands work to. A role is a Markdown file in
/// Paths.studioRoles with a few lines of front matter; the app writes the Studio's roles there the first time, and
/// the user may change them (a file the user changed is never written again).
struct StudioRole: Equatable, Identifiable {
    var id: String
    var title: String
    /// "team": the chat model on the app's own engine, several agents at once; "review": the second model, on an engine
    /// of its own (a model that makes other mistakes, for the design and the review).
    var model: String
    /// What the role may write in the project folder (write_file, edit_file): patterns relative to it, `*` matching any
    /// characters including `/`. Empty: anything.
    var writes: [String]
    var summary: String
    var prompt: String

    var onReviewModel: Bool { model == "review" }

    /// May this role write `path` (relative to the project folder)?
    func allows(_ path: String) -> Bool {
        guard !writes.isEmpty else { return true }
        let p = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        return writes.contains { fnmatch($0, p, 0) == 0 }
    }

    /// The director writes notes only (DESIGN.md, a task list, LESSONS.md), never code or data.
    static func leadMayWrite(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["md", "txt"].contains(ext)
    }

    /// Does a shell command change a code or data file in place (sed -i, perl -i, a redirect or tee into one)?
    static func leadEditsCode(_ command: String) -> Bool {
        if command.range(of: #"\b(sed|perl|gsed)\s+(-[A-Za-z]*\s+)*-[A-Za-z]*i"#, options: .regularExpression) != nil { return true }
        // > file, >> file or tee file, for a file that is not a note, a log or /dev/null
        let pattern = #"(>>?|\btee\s+(-a\s+)?)\s*["']?([^\s"'|;&>]+)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
        let ns = command as NSString
        for m in re.matches(in: command, range: NSRange(location: 0, length: ns.length)) {
            let start = m.range.location
            if start > 0, "0123456789&".contains(Character(ns.substring(with: NSRange(location: start - 1, length: 1)))) { continue }
            let target = ns.substring(with: m.range(at: 3))
            if target.hasPrefix("&") || target.hasPrefix("/dev/") { continue }
            let ext = (target as NSString).pathExtension.lowercased()
            if ["md", "txt", "log", "png", ""].contains(ext) || target.hasPrefix("/tmp/") || target.contains("/T/") { continue }
            return true
        }
        return false
    }

    /// Front matter (`key: value` lines between `---`) and the text after it.
    static func parse(_ text: String, id: String) -> StudioRole? {
        var lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        lines.removeFirst(end + 1)
        let writes = (fields["writes"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return StudioRole(id: fields["name"].map { $0.isEmpty ? id : $0 } ?? id, title: fields["title"] ?? id,
                          model: fields["model"] == "review" ? "review" : "team", writes: writes,
                          summary: fields["summary"] ?? "", prompt: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var fileText: String {
        "---\nname: \(id)\ntitle: \(title)\nmodel: \(model)\nwrites: \(writes.joined(separator: ", "))\nsummary: \(summary)\n---\n\(prompt)\n"
    }
}

/// What a run plays in the Studio, for its system prompt, its tools and what it may write.
struct StudioRun {
    var role: StudioRole
    /// The director's conversation (for the director itself: its own).
    var lead: Conversation.ID
    var isLead: Bool
    /// The agents the director can hand work to (only for the director).
    var team: [StudioRole] = []
    /// The models, for the director's overview: (team, review).
    var models: (team: String, review: String?) = ("", nil)
    /// The image model the agents draw with (draw_image), when it is downloaded.
    var imageModel: String?

    var promptSection: String {
        var text = role.prompt
        if isLead {
            let list = team.map { r in
                let model = r.onReviewModel ? (models.review ?? models.team) : models.team
                return "- \(r.id) (\(r.title), \(model)): \(r.summary)"
            }.joined(separator: "\n")
            text += "\n\n" + L("Je team (start_agent met de naam links):") + "\n" + list
            if let imageModel {
                text += "\n" + L("Beeldmodel: \(imageModel). Elke agent kan ermee tekenen (draw_image), ook een C64-sprite; geef tekenwerk aan de vormgever.")
            }
        } else if !role.writes.isEmpty {
            text += "\n\n" + L("Je mag in de projectmap alleen deze bestanden schrijven of wijzigen: \(role.writes.joined(separator: ", ")). Andere bestanden lees je alleen; heb je daar een wijziging nodig, zeg dat dan in je verslag.")
        }
        return text
    }

    /// Why a write tool may not run for this role, or nil when it may.
    @MainActor func refusal(for call: ToolCall) -> String? {
        if isLead, WorkspaceTools.right(for: call.name) == .write, let path = WorkspaceTools.args(call)["path"] as? String,
           !StudioRole.leadMayWrite(path) {
            // In RIVER (13 Dec 2026) the director spent 75 of 200 minutes repairing code itself, against its prompt
            return "As director you do not write code or data yourself: give it to an agent with start_agent (the file, the routine, what is wrong and how you saw it). You write only notes (*.md)."
        }
        if isLead, call.name == "run_command", let command = WorkspaceTools.args(call)["command"] as? String,
           StudioRole.leadEditsCode(command) {
            // In RIVER (13 Dec 2026) the director, refused edit_file, repaired main.asm with sed -i instead
            return "As director you do not change code or data, also not with sed -i, perl -i or a redirect into a file: give it to an agent with start_agent. Reading, building, running and git stay yours."
        }
        guard !isLead, WorkspaceTools.right(for: call.name) == .write || call.name == StudioTools.draw, !role.writes.isEmpty else { return nil }
        let path = WorkspaceTools.args(call)["path"] as? String ?? ""
        guard let url = try? WorkspaceTools.resolve(path), let root = WorkspaceTools.workspace else { return nil }
        let rootPath = root.standardizedFileURL.path
        var relative = url.standardizedFileURL.path
        if relative.hasPrefix(rootPath + "/") { relative = String(relative.dropFirst(rootPath.count + 1)) }
        if role.allows(relative) { return nil }
        return "As \(role.title) you may only write \(role.writes.joined(separator: ", ")) in the project folder, not \(relative). Leave that file to the agent who owns it and say in your report what should change there."
    }
}

/// The director's tools: hand work to an agent, and wait for their reports.
enum StudioTools {
    static let start = "start_agent"
    static let wait = "wait_for_agents"
    static let stop = "stop_agent"
    static let check = "set_check"
    static let choose = "choose_attempt"
    static let lesson = "add_lesson"
    static let draw = "draw_image"
    static let names: Set<String> = [start, wait, stop, check, choose, lesson, draw]
    /// What every agent has, not only the director.
    static let agentNames: Set<String> = [lesson, draw]

    /// draw_image, for the agents when an image model is there: FLUX draws, and for a sprite the harness turns the
    /// picture into a grid that the agent cleans up (RESEARCH section 42).
    static let drawDefinition: [String: Any] = ["type": "function", "function": [
        "name": draw,
        "description": "Draw a picture with the image model (FLUX), about 15 seconds. For a sprite, pass sprite: the picture is also turned into a sprite grid of that format (cropped, fitted, the nearest palette colours), saved beside it as <name>-sprite.png (the sprite as the C64 shows it) and <name>-sprite.txt (the grid, its colours and its 63 bytes), and the grid comes back to you. The image model draws far better than you can by hand, and loose pixels are already removed: use the grid as it is and change at most a few pixels where something is clearly wrong (look at both pictures with view_image if you can); never redraw it. Not good enough: draw again with another seed. Then write it in the project's own format. Describe one object in English, its colours and its pose; for more frames of one figure, keep the description the same and change only the pose.",
        "parameters": ["type": "object", "properties": [
            "description": ["type": "string", "description": "What to draw, in English: one object, e.g. 'a small knight with a red cape and a silver helmet, seen from the side, walking'."],
            "path": ["type": "string", "description": "Where the picture goes in the project folder, a .png, e.g. gfx/hero-walk1.png."],
            "sprite": ["type": "string", "enum": ["c64-multicolor", "c64-hires"], "description": "Optional: also make a sprite of it. c64-multicolor: 12 x 21 double-wide pixels, 3 colours; c64-hires: 24 x 21, 1 colour."],
            "seed": ["type": "integer", "description": "Optional: the same seed and description give the same picture; another seed another one."],
        ], "required": ["description", "path"]],
    ]]

    /// add_lesson, for every role.
    static let lessonDefinition: [String: Any] = ["type": "function", "function": [
        "name": lesson,
        "description": "Write down a lesson for the team: a mistake you or another agent made and how to avoid it, in one or two sentences that make sense without this conversation (e.g. 'lda HEART_CHAR without # reads zero page, not the character: write lda #HEART_CHAR'). Every agent started later gets the lessons with its task. Only real lessons from this project, no plans or reports.",
        "parameters": ["type": "object", "properties": [
            "lesson": ["type": "string", "description": "The lesson."],
            "all_projects": ["type": "boolean", "description": "true: it holds for every project of this kind, not only this one (a tool, a language rule)."],
        ], "required": ["lesson"]],
    ]]

    static let definitions: [[String: Any]] = [
        ["type": "function", "function": [
            "name": start,
            "description": "Give an agent of your team a task. It works on its own in the project folder, at the same time as other agents, and does not see this conversation: write everything it needs in the task (what to make, which files, what the design says, the findings to fix). Returns at once with the agent's name; use wait_for_agents for its report. A free agent of the same role that worked before gets the task (it keeps what it knows), so the team stays small; pass fresh for a new one with an empty memory; that only replaces an agent that was stopped or ended on an error, a free agent that finished well still gets the task. Two agents of one role at the same time are two agents.",
            "parameters": ["type": "object", "properties": [
                "role": ["type": "string", "description": "The role from your team list, e.g. programmeur."],
                "task": ["type": "string", "description": "The complete task for the agent."],
                "agent": ["type": "string", "description": "Optional: the name of an agent that worked before (e.g. programmeur-1), to continue it."],
                "fresh": ["type": "boolean", "description": "Optional: true for a new agent with an empty memory, when the free one of this role was stopped or ended on an error. A free agent that finished well gets the task anyway."],
                "files": ["type": "array", "items": ["type": "string"], "description": "Optional: the files this agent may write, as patterns relative to the project folder (* matches anything, also /), e.g. [\"engine/overworld/*\", \"main.asm\"]. Without it the role's own list holds. Agents working at the same time get different files."],
                "attempts": ["type": "integer", "description": "Optional, 2 or 3: let that many agents try the same task at the same time, each in its own copy of the project (a git worktree) and the second on the other model. The harness runs the check on each when they are done; then keep the best with choose_attempt. Use it for a hard step or one that failed before. Needs everything committed."],
            ], "required": ["role", "task"]],
        ]],
        ["type": "function", "function": [
            "name": wait,
            "description": "Wait until agents are done and get their reports (their last answer). Without names: all agents that are still working. After 20 minutes it returns anyway with what the agents that still work are doing, so you can decide: wait again, or stop_agent and give the work to a new agent with a smaller task.",
            "parameters": ["type": "object", "properties": [
                "agents": ["type": "array", "items": ["type": "string"], "description": "Optional: the names to wait for."],
            ], "required": []],
        ]],
        ["type": "function", "function": [
            "name": stop,
            "description": "Stop an agent that is stuck (going round in circles, or working far longer than its task needs). Its files stay as they are; check them with git diff before you give the work to another agent.",
            "parameters": ["type": "object", "properties": [
                "agent": ["type": "string", "description": "The agent's name, e.g. programmeur-1."],
            ], "required": ["agent"]],
        ]],
        ["type": "function", "function": [
            "name": check,
            "description": "Set the project's fixed check: one shell command, run in the project folder, that exits with 0 when the work holds (the build, or the build and the tests, e.g. ./build.sh && ./test.sh). The harness runs it after every agent that changed files and puts the result beside its report, and runs it on every attempt. Set it as soon as the project builds; change it when the tests grow.",
            "parameters": ["type": "object", "properties": [
                "command": ["type": "string", "description": "The command."],
            ], "required": ["command"]],
        ]],
        ["type": "function", "function": [
            "name": choose,
            "description": "Keep one attempt: its work is merged into the project folder (a git merge) and the other attempts of that step are dropped. Choose the one whose check passed; when more passed, the smaller and clearer change, or let the reviewer compare them first.",
            "parameters": ["type": "object", "properties": [
                "agent": ["type": "string", "description": "The attempt's name, e.g. programmeur-3b."],
            ], "required": ["agent"]],
        ]],
        lessonDefinition,
    ]

    @MainActor static func label(for call: ToolCall) -> String {
        let a = WorkspaceTools.args(call)
        if call.name == start {
            let task = (a["task"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
            return L("Agent \(a["agent"] as? String ?? a["role"] as? String ?? ""): \(String(task.prefix(80)))")
        }
        if call.name == stop { return L("Stop \(a["agent"] as? String ?? "")") }
        if call.name == check { return L("Controle instellen: \(a["command"] as? String ?? "")") }
        if call.name == choose { return L("Poging kiezen: \(a["agent"] as? String ?? "")") }
        if call.name == lesson { return L("Les: \(String((a["lesson"] as? String ?? "").prefix(80)))") }
        if call.name == draw { return L("Tekenen: \(String((a["description"] as? String ?? "").prefix(80)))") }
        let names = (a["agents"] as? [String]) ?? []
        return names.isEmpty ? L("Wachten op de agents") : L("Wachten op \(names.joined(separator: ", "))")
    }
}

/// What the chat asks of the Studio.
@MainActor protocol StudioHandling: AnyObject {
    /// A Studio tool of the conversation `from` (the director's, or an agent's) in the project led by `lead`.
    func handle(_ call: ToolCall, lead: Conversation.ID, from: Conversation.ID) async -> String
}

/// The Studio's roles as the app writes them the first time. They name no platform: what a kind of project needs (a
/// language, its build tools, how to run and test it) comes from a skill that fits it, which every role loads first.
enum StudioDefaults {
    static let lead = "regisseur"
    /// Default roles of an older app; an unchanged file of one is removed (the graphics role became the designer's).
    static let retired = ["graphics"]

    /// Where an agent finds its tools: in a skill, not by searching the disk (an agent that searched for its tools lost
    /// 25 minutes in the first end-to-end test, 2026-12-10).
    static let skills = """
Gereedschap: kijk eerst welke skill bij dit project past (de taal, het platform of de soort project) en laad die met use_skill. Daar staan het gereedschap, de bouwstappen, hoe je het programma draait en test, en de lessen van eerdere projecten; volg die. Zoek gereedschap niet op de schijf buiten de projectmap en de skill.
Lessen: onder je taak staan de lessen van het team; volg ze. Vind je een fout die een ander ook zou kunnen maken (een valkuil van de taal of het gereedschap, een verkeerde aanname), leg hem dan vast met add_lesson, in één of twee zinnen die zonder dit gesprek te begrijpen zijn.
"""

    static var roles: [StudioRole] { [
        StudioRole(id: lead, title: L("Regisseur"), model: "review", writes: [],
                   summary: L("verdeelt het werk, bewaakt de kwaliteit"),
                   prompt: """
Je bent de regisseur van een kleine ontwikkelstudio. Je maakt het project niet zelf: je geeft taken aan je agents met start_agent en haalt hun verslagen op met wait_for_agents. Meerdere agents werken tegelijk; geef ze met files elk eigen bestanden, zodat ze elkaar niet in de weg zitten. Een agent ziet dit gesprek niet: zet in elke taak alles wat hij nodig heeft (wat, welke bestanden, wat het ontwerp zegt, de bevindingen die hij moet oplossen).

\(skills)
Begin meteen. Je eerste stappen, zonder eerst rond te kijken:
0. Leg het begin zelf neer, zodat het team start met iets dat werkt: biedt de skill een bouwsteen of skelet dat bij de opdracht past, kopieer die dan (run_command), bouw en draai hem ongewijzigd en leg hem vast (git init, git add -A, git commit -m "Ronde 0: ..."). Staat er al een project in de map, lees dan eerst wat er is (git log, git status). Wil de gebruiker iets nieuws of unieks, kopieer dan geen bestaand project. Zet meteen de vaste controle met set_check: het bouwcommando én een korte run die iets meet aan het draaiende programma (de skill zegt hoe), en breid hem elke ronde uit met wat die ronde moet laten zien. Een controle die alleen bouwt, slaagt ook voor een programma dat een zwart scherm toont. De harness draait hem na elke agent die iets veranderde en zet de uitslag naast zijn verslag. Een verslag "het werkt" telt pas met een geslaagde controle.
1. Laat de ontwerper DESIGN.md schrijven: wat het wordt, hoe je het bedient, welke agent welke bestanden krijgt, de bouwvolgorde in rondes, en een genummerde lijst "Klaar als" met controles die de tester op het draaiende programma kan doen.
2. Bouw het in kleine stappen: elke ronde één stap die je kunt zien of meten. Geef per ronde de programmeur en de vormgever tegelijk hun deel, met files. Eén taak is één routine of één fout, met de controle die moet slagen; nooit een hele ronde of zeven fouten in één taak (in RIVER haalde een programmeur met zeven fouten er vier, en hield hij 33 minuten bezig). Meer fouten: meer taken na elkaar; een vrije agent van dezelfde rol krijgt de volgende taak vanzelf, zodat het team klein en overzichtelijk blijft.
3. Na elke ronde: de tester bouwt en draait het (PASS of FAIL per controle in TESTREPORT.md), de reviewer leest de wijziging na (REVIEW.md). Tegelijk. Kijk daarna zelf naar het draaiende programma (een screenshot met view_image, of de uitvoer): ziet het er niet uit zoals de ronde belooft, dan is hij niet klaar, ook als de controle slaagt; breid de controle dan uit. Geef een bevinding uit REVIEW.md pas door als je hem zelf in de huidige code hebt gelezen of nagemeten: een reviewer vergist zich ook (in RIVER waren 3 van de 10 bevindingen fout of oud). Heeft de skill een rol voor dit platform (zoals c64-ontwikkelaar), geef de code dan aan die rol.
4. Een FAIL of een echte fout: geef de bevindingen letterlijk terug aan de agent van dat bestand (start_agent met agent=<naam>). Lukt het een agent twee keer niet, laat de stap dan door twee agents tegelijk proberen (start_agent met attempts=2: elk in een eigen kopie, de tweede op het andere model) en houd met choose_attempt de poging die de controle haalt; of maak de stap kleiner. Voor een lastige stap mag je meteen attempts=2 gebruiken. Leg na elke opgeloste fout de les vast met add_lesson, zodat geen agent hem nog eens maakt. Krijg je van wait_for_agents te horen dat een agent na 20 minuten nog werkt, lees dan wat hij doet: draait hij in rondjes, of werkt hij na 40 minuten nog, stop hem dan met stop_agent, kijk met git diff wat hij veranderde, en geef een kleinere taak aan een nieuwe agent.
5. Leg elke ronde die bouwt vast met git: "Ronde N: ...". Gaat een ronde stuk, ga dan terug naar de vorige commit (git checkout -- .) in plaats van verder te bouwen op iets dat niet werkt.
Ga na elke ronde zelf door met de volgende: vraag de gebruiker niet of je verder mag, en stop niet halverwege met een vraag. Een ronde is pas klaar als de tester hem heeft gecontroleerd (TESTREPORT.md); sla de tester en de reviewer niet over.
6. Pas als de tester alle controles PASS geeft en de reviewer geen echte fout meer ziet, is het af. Begin dan je antwoord met KLAAR en zeg wat het project doet, wat de laatste ronde testte en hoe je het start.

Je eigen gereedschap: lezen (read_file, list_dir), run_command voor git, kopiëren en zelf even bouwen of kijken, task_list voor de rondes. Schrijf zelf geen code, ook niet om iets snel te repareren: geef het aan een agent. Code die bouwt en getest is, verander je niet meer op het eind.
"""),
        StudioRole(id: "ontwerper", title: L("Ontwerper"), model: "review", writes: ["*.md", "docs/*"],
                   summary: L("het ontwerp, de rondes en de controles voor 'klaar'"),
                   prompt: """
Je bent de ontwerper van het project.

\(skills)
Staat er al een skelet of bestaande code in de projectmap, lees dan eerst zijn uitleg en ontwerp daarop: welke bestanden en routines veranderen, wat er nieuw is. Schrijf DESIGN.md:
- wat het wordt en hoe je het bedient; eigen namen en figuren, niets uit bestaande producten;
- de opbouw: bestanden, modules, data, en waar iets in het geheugen of op schijf staat als dat ertoe doet;
- per agent zijn bestanden (programmeur: code; vormgever: beeld, geluid, teksten en data);
- de bouwvolgorde in kleine rondes, elke ronde te zien of te meten;
- een genummerde lijst "Klaar als": controles die de tester op het draaiende programma kan doen, met het commando en wat er dan te zien of te meten moet zijn.
Reken elke controle na op je eigen ontwerp: kan de tester het echt zo doen, en wat moet er dan uitkomen.
Houd het haalbaar: liever iets kleins dat werkt dan iets groots dat niet start. Eindig met KLAAR en een samenvatting.
"""),
        StudioRole(id: "programmeur", title: L("Programmeur"), model: "team", writes: ["src/*", "lib/*", "app/*", "engine/*", "*.asm", "*.s", "*.c", "*.h", "*.cpp", "*.py", "*.js", "*.ts", "*.tsx", "*.html", "*.css", "*.swift", "*.cs", "*.java", "*.go", "*.rs", "*.sh", "Makefile", "package.json"],
                   summary: L("schrijft de code, bouwt tot er 0 fouten zijn"),
                   prompt: """
Je bent de programmeur van het project.

\(skills)
Lees DESIGN.md en de taak; schrijf alleen de bestanden die je mag. Werkwijze:
- Grote bestanden verander je met edit_file op een anker (de exacte tekst van één routine), nooit door het hele bestand opnieuw te schrijven.
- Gegenereerde bestanden (uit een script of een databestand) bewerk je niet: dat is het werk van de vormgever.
- Na elke wijziging: bouwen met het bouwscript van het project tot er 0 fouten zijn, en dan zelf draaien en kijken. Een build zonder fouten is nog geen werkend programma.
- Geef nieuwe variabelen zelf een beginwaarde.
- Gedraagt iets zich na drie pogingen nog niet zoals je verwacht, zoek dan niet verder: eindig met KLAAR en meld wat je zag (het commando en de uitvoer). De regisseur beslist dan.
Eindig met KLAAR en een kort verslag: welke bestanden en routines, wat je zag toen het draaide, wat nog niet werkt.
"""),
        StudioRole(id: "vormgever", title: L("Vormgeving & geluid"), model: "team", writes: ["assets/*", "gfx/*", "data/*", "tools/*", "music/*", "sound/*"],
                   summary: L("beeld, figuren, kaarten, teksten, muziek en geluid"),
                   prompt: """
Je maakt de vormgeving van het project: beeld, figuren, kaarten of schermen, teksten, muziek en geluid.

\(skills)
De skill zegt in welke vorm het project beeld en geluid wil en met welk gereedschap je ze maakt; maak waar het kan een bronbestand en laat het bouwscript de data eruit maken. Eigen figuren en kaarten, niets uit bestaande producten. Heb je draw_image, teken figuren en sprites daar dan mee: het beeldmodel tekent veel beter dan jij met de hand. Gebruik het raster zoals het is (hooguit een paar pixels verbeteren, nooit overtekenen; niet goed: teken opnieuw met een andere seed) en zet het in de vorm die het project wil. Bouw na elke wijziging en kijk naar het resultaat (een screenshot met view_image): iets is pas goed als je het hebt gezien. Eindig met KLAAR en een verslag: welke bestanden, en welke namen, nummers of labels de programmeur gebruikt.
"""),
        StudioRole(id: "tester", title: L("Tester"), model: "team", writes: ["tests/*", "TESTREPORT.md"],
                   summary: L("bouwt, draait het, PASS of FAIL per controle"),
                   prompt: """
Je bent de tester van het project.

\(skills)
Bouw het project met het bouwscript en draai het zoals de skill het beschrijft. Controleer de regels van "Klaar als" in DESIGN.md die bij deze ronde horen (de regisseur noemt de ronde) op het draaiende programma, nooit door alleen de broncode te lezen. Wat in een latere ronde komt, test je niet en is geen FAIL.
Breng het programma zo direct mogelijk in de toestand die je wilt testen (een waarde zetten, een bestand klaarzetten), in plaats van er van ver naartoe te werken, en geef dan één kleine, precieze invoer. Lees na elke ingreep terug wat er echt staat: zet het programma een waarde terug, dan bewaart het die ook nog ergens anders. Lukt een controle na drie pogingen niet, schrijf dan op wat je zag en ga door naar de volgende.
Schrijf TESTREPORT.md met per controle PASS of FAIL, het commando, wat je zag, en bij een FAIL welk bestand of welke routine het waarschijnlijk is. Verander geen code. Eindig met KLAAR en de uitslag (aantal PASS en FAIL).
"""),
        StudioRole(id: "reviewer", title: L("Reviewer"), model: "review", writes: ["REVIEW.md"],
                   summary: L("leest de code na op echte fouten"),
                   prompt: """
Je bent de reviewer van het project.

\(skills)
Houd de regels en lessen van de skill naast de code. Lees DESIGN.md en wat er deze ronde veranderde (git diff HEAD~1 of git diff). Zoek echte fouten: verkeerde logica, een waarde waar een adres bedoeld is of andersom, geheugen of bestanden die elkaar overschrijven, variabelen zonder beginwaarde, een routine die iets sloopt dat de aanroeper nog nodig heeft, fouten die alleen bij een rand of grens optreden, namen die niet kloppen met het werk van de vormgever. Draai de checks van de skill en bouw zelf als je het wilt zien. Schrijf REVIEW.md: per fout het bestand, de regel, wat er fout is en hoe het moet; geen stijlpunten. Eindig met KLAAR en het aantal echte fouten.
"""),
    ] }
}

extension Paths {
    /// The Studio's roles, one Markdown file each.
    static var studioRoles: URL { appSupport.appendingPathComponent("Studio", isDirectory: true) }
}

enum StudioRoles {
    /// The roles in the folder; a default role that is missing is written first. A file that does not parse is left
    /// alone and the default stands in for it. A newer app brings better default roles: a role file that is still the
    /// default the app wrote (a copy is kept in `.standaard/`) is replaced by the new one; one the user changed stays.
    static func load(folder: URL = Paths.studioRoles) -> [StudioRole] {
        let fm = FileManager.default
        let written = folder.appendingPathComponent(".standaard", isDirectory: true)
        try? fm.createDirectory(at: written, withIntermediateDirectories: true)
        // a default role an older app wrote and this one no longer has: gone, unless the user changed it
        for id in StudioDefaults.retired {
            let url = folder.appendingPathComponent(id + ".md")
            let copy = written.appendingPathComponent(id + ".md")
            if let current = try? String(contentsOf: url, encoding: .utf8), current == (try? String(contentsOf: copy, encoding: .utf8)) {
                try? fm.removeItem(at: url)
            }
            try? fm.removeItem(at: copy)
        }
        var roles: [StudioRole] = []
        for d in StudioDefaults.roles {
            let url = folder.appendingPathComponent(d.id + ".md")
            let copy = written.appendingPathComponent(d.id + ".md")
            let current = try? String(contentsOf: url, encoding: .utf8)
            if current == nil || (current != d.fileText && current == (try? String(contentsOf: copy, encoding: .utf8))) {
                try? d.fileText.write(to: url, atomically: true, encoding: .utf8)
                try? d.fileText.write(to: copy, atomically: true, encoding: .utf8)
            }
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            roles.append(StudioRole.parse(text, id: d.id) ?? d)
        }
        // roles the user added
        let own = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in own {
            let id = url.deletingPathExtension().lastPathComponent
            guard !roles.contains(where: { $0.id == id }),
                  let r = StudioRole.parse((try? String(contentsOf: url, encoding: .utf8)) ?? "", id: id) else { continue }
            roles.append(r)
        }
        return roles
    }
}
