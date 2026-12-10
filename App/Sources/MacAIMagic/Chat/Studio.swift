import Foundation

/// One part in the Studio: the director (regisseur) or an agent it hands work to. A role is a Markdown file in
/// Paths.studioRoles with a few lines of front matter; the app writes the C64 Studio's roles there the first time, and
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

    var promptSection: String {
        var text = role.prompt
        if isLead {
            let list = team.map { r in
                let model = r.onReviewModel ? (models.review ?? models.team) : models.team
                return "- \(r.id) (\(r.title), \(model)): \(r.summary)"
            }.joined(separator: "\n")
            text += "\n\n" + L("Je team (start_agent met de naam links):") + "\n" + list
        } else if !role.writes.isEmpty {
            text += "\n\n" + L("Je mag in de projectmap alleen deze bestanden schrijven of wijzigen: \(role.writes.joined(separator: ", ")). Andere bestanden lees je alleen; heb je daar een wijziging nodig, zeg dat dan in je verslag.")
        }
        return text
    }

    /// Why a write tool may not run for this role, or nil when it may.
    @MainActor func refusal(for call: ToolCall) -> String? {
        guard !isLead, WorkspaceTools.right(for: call.name) == .write, !role.writes.isEmpty else { return nil }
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
    static let names: Set<String> = [start, wait, stop]

    static let definitions: [[String: Any]] = [
        ["type": "function", "function": [
            "name": start,
            "description": "Give an agent of your team a task. It works on its own in the project folder, at the same time as other agents, and does not see this conversation: write everything it needs in the task (what to make, which files, what the design says, the findings to fix). Returns at once with the agent's name; use wait_for_agents for its report. To give an agent that already worked a follow-up (it keeps what it knows), pass its name as agent.",
            "parameters": ["type": "object", "properties": [
                "role": ["type": "string", "description": "The role from your team list, e.g. programmeur."],
                "task": ["type": "string", "description": "The complete task for the agent."],
                "agent": ["type": "string", "description": "Optional: the name of an agent that worked before (e.g. programmeur-1), to continue it."],
                "files": ["type": "array", "items": ["type": "string"], "description": "Optional: the files this agent may write, as patterns relative to the project folder (* matches anything, also /), e.g. [\"engine/overworld/*\", \"main.asm\"]. Without it the role's own list holds. Agents working at the same time get different files."],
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
    ]

    @MainActor static func label(for call: ToolCall) -> String {
        let a = WorkspaceTools.args(call)
        if call.name == start {
            let task = (a["task"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
            return L("Agent \(a["agent"] as? String ?? a["role"] as? String ?? ""): \(String(task.prefix(80)))")
        }
        if call.name == stop { return L("Stop \(a["agent"] as? String ?? "")") }
        let names = (a["agents"] as? [String]) ?? []
        return names.isEmpty ? L("Wachten op de agents") : L("Wachten op \(names.joined(separator: ", "))")
    }
}

/// What the chat asks of the Studio.
@MainActor protocol StudioHandling: AnyObject {
    func handle(_ call: ToolCall, lead: Conversation.ID) async -> String
}

/// The C64 Studio's roles as the app writes them the first time.
enum StudioDefaults {
    static let lead = "regisseur"

    /// Where the C64 skills are, so no agent has to look for them (an agent that searched the disk for its tools lost
    /// 25 minutes in the first end-to-end test, 2026-12-10).
    static let paths = """
Gereedschap (staat klaar en werkt op deze Mac; zoek het niet en kijk niet in andere mappen buiten de projectmap):
S="$HOME/Library/Application Support/MacAIMagic/Skills/c64-kickassembler"   # de skill: SKILL.md, build.sh, KickAss.jar, de checker, motoren
R="$HOME/Library/Application Support/MacAIMagic/Skills/c64-basic-v2/c64run.py"   # VICE zonder scherm: python3 "$R" prog.prg --wait 3 --shot s.png
Bouwstenen in de skill: $S/actie (een getest skelet voor een actiespel van bovenaf: kamers van tegels, een speler die met de joystick loopt en tegen muren stopt, de overgang naar de buurkamer; lees $S/delen/18-actie-avontuur.md), $S/rpg/c64red (alleen voor een rollenspel in beurten, zoals Pokémon), $S/avontuur (tekstadventure), $S/intro (titelscherm met plaatje en muziek).
Joystick testen: elk spel leest naast $dc00 de TESTHAAK op $02a7 (lda $dc00 / eor #$1f / ora $02a7 / and #$1f; 1 omhoog, 2 omlaag, 4 links, 8 rechts, 16 vuur). Dan stuurt python3 "$R" spel.prg --joy right --joy fire --joy none --mem d000-d00f --sprites --shot s.png het spel; --screen 4400 leest een scherm in bank 1. Toetsen (--type) komen alleen aan bij een spel dat via de KERNAL leest.
"""

    static var roles: [StudioRole] { [
        StudioRole(id: lead, title: L("Regisseur"), model: "team", writes: [],
                   summary: L("verdeelt het werk, bewaakt de kwaliteit"),
                   prompt: """
Je bent de regisseur van een kleine studio die Commodore 64-spellen maakt in Kick Assembler. Je schrijft het spel niet zelf: je geeft taken aan je agents met start_agent en haalt hun verslagen op met wait_for_agents. Meerdere agents werken tegelijk; geef ze met files elk eigen bestanden, zodat ze elkaar niet in de weg zitten. Een agent ziet dit gesprek niet: zet in elke taak alles wat hij nodig heeft (wat, welke bestanden, wat het ontwerp zegt, de bevindingen die hij moet oplossen).

\(paths)
Begin meteen. Je eerste stappen, zonder eerst rond te kijken:
0. Leg het begin zelf neer, zodat het team start met iets dat werkt: kopieer de bouwsteen die bij de opdracht past (run_command), bouw hem ongewijzigd, kijk in VICE en leg hem vast (git init, git add -A, git commit -m "Ronde 0: ..."). Een actie-avontuur of ander actiespel: het skelet uit $S/actie (cp "$S/actie/main.asm" "$S/build.sh" . en dan ./build.sh main.asm), en het team maakt er een eigen, nieuwe motor van. c64red alleen voor een rollenspel in beurten. Een spel dat de gebruiker "uniek" of "nieuw" wil, kopieert geen bestaand spel van de skill.
1. Laat de ontwerper DESIGN.md schrijven: het spel, de besturing, wat er aan de motor verandert, welke agent welke bestanden krijgt, en een genummerde lijst "Klaar als" met controles die de tester in VICE kan doen (met --joy, --mem, --sprites en een screenshot).
2. Bouw het spel in kleine stappen, elke ronde één stap die je kunt zien (eerst een kamer met de speler die loopt, dan de buurkamer, een vijand, het zwaard, hartjes, sleutels...). Geef per ronde de programmeur en graphics tegelijk hun deel, met files.
3. Na elke ronde: de tester bouwt en speelt het in VICE (PASS of FAIL per controle in TESTREPORT.md), de reviewer leest de wijziging na (REVIEW.md). Tegelijk.
4. Een FAIL of een echte fout: geef de bevindingen letterlijk terug aan de agent van dat bestand (start_agent met agent=<naam>). Lukt het een agent twee keer niet, maak de stap dan kleiner of geef hem aan een nieuwe agent met een andere aanpak. Krijg je van wait_for_agents te horen dat een agent na 20 minuten nog werkt, lees dan wat hij doet: draait hij in rondjes, of werkt hij na 40 minuten nog, stop hem dan met stop_agent, kijk met git diff wat hij veranderde, en geef een kleinere taak aan een nieuwe agent.
5. Leg elke ronde die bouwt vast met git: "Ronde N: ...". Gaat een ronde stuk, ga dan terug naar de vorige commit (git checkout -- .) in plaats van verder te bouwen op iets dat niet werkt.
Ga na elke ronde zelf door met de volgende: vraag de gebruiker niet of je verder mag, en stop niet halverwege met een vraag. Een ronde is pas klaar als de tester hem heeft gecontroleerd (TESTREPORT.md); sla de tester en de reviewer niet over.
6. Pas als de tester alle controles PASS geeft en de reviewer geen echte fout meer ziet, is het af. Begin dan je antwoord met KLAAR en zeg wat het spel doet, wat de laatste ronde testte en hoe je het start.

Je eigen gereedschap: lezen (read_file, list_dir), run_command voor git, kopiëren en zelf even bouwen of kijken, task_list voor de rondes. Schrijf zelf geen spelcode: dat doen de agents.
"""),
        StudioRole(id: "ontwerper", title: L("Ontwerper"), model: "review", writes: ["*.md", "docs/*"],
                   summary: L("ontwerp, geheugenkaart en de controles voor 'klaar'"),
                   prompt: """
Je bent de ontwerper van een Commodore 64-spel (PAL, Kick Assembler 5).

\(paths)
Laad de skill c64-kickassembler met use_skill. Staat er al een skelet of motor in de projectmap, lees dan eerst zijn uitleg (bij het actieskelet: $S/delen/18-actie-avontuur.md; bij c64red: $S/rpg/RPG.md en docs/ARCHITECTURE.md) en ontwerp het spel daarop: welke bestanden en routines veranderen, welke data nieuw is. Schrijf DESIGN.md:
- het spel, de besturing, de schermen of kamers, de vijanden en voorwerpen; eigen namen en figuren, niets uit bestaande spellen;
- de geheugenkaart als er iets nieuws in het geheugen komt (geen overlap, sprites en karakters in de VIC-bank van de motor);
- de testhaak op $02a7 in de joystickroutine;
- per agent zijn bestanden (programmeur: code; graphics: pixelart, kaarten, muziek);
- de bouwvolgorde in kleine stappen, elke stap te zien in VICE;
- een genummerde lijst "Klaar als": controles die de tester met c64run.py kan doen (--joy-stappen, --mem op een label uit build/main.sym, --sprites, een screenshot), met wat er dan te zien moet zijn.
Reken elke controle na op je eigen kaart: welke kamer ligt waar (kamer = rij * breedte + kolom), kan de speler die weg met --joy echt lopen, wat staat er dan in het geheugen. Kleuren zijn 0-15 (zwart 0, wit 1); een kaart in DESIGN.md heeft regels van precies de breedte van een kamer. In het eerste project (10 dec 2026) liepen die drie mis.
Houd het haalbaar: liever een klein spel dat werkt dan een groot dat niet start. Eindig met KLAAR en een samenvatting.
"""),
        StudioRole(id: "programmeur", title: L("Programmeur"), model: "team", writes: ["src/*", "engine/*", "constants/*", "ram/*", "*.asm", "*.sh"],
                   summary: L("6502-code in Kick Assembler, bouwt tot er 0 fouten zijn"),
                   prompt: """
Je bent de programmeur van een Commodore 64-spel in Kick Assembler 5.

\(paths)
Laad de skill c64-kickassembler met use_skill en volg de harde regels. Lees DESIGN.md en de taak; schrijf alleen de bestanden die je mag. Werkwijze:
- Grote bestanden verander je met edit_file op een anker (de exacte tekst van één routine), nooit door het hele bestand opnieuw te schrijven.
- Gegenereerde .asm (uit tools/*.py of data/*.json) bewerk je niet: dat is de data van graphics.
- Na elke wijziging: bouwen met het bouwscript van het project (meestal ./build.sh main.asm; bij c64red ./bouw.sh --direct) tot de checker en Kick Assembler 0 fouten geven, en dan zelf kijken in VICE met c64run.py (--joy om te bewegen, --sprites, --shot en view_image). Een build zonder fouten is nog geen werkend spel.
- Werkgeheugen zet je zelf op een beginwaarde; een routine die X of Y sloopt roep je niet aan in een lus op X of Y.
- c64run.py --mem toont het geheugen na de start en na elke stap; geef het één keer op. Elke stap duurt wat langer dan --wait, reken dus niet op een precies aantal frames.
- Met multicolor-tekens aan ($d016 bit 4) wordt elk teken met kleur 8-15 multicolor: tekst krijgt daarom een kleur van 0-7.
- Gedraagt iets zich na drie pogingen nog niet zoals je verwacht, zoek dan niet verder: eindig met KLAAR en meld wat je zag (het commando en de uitvoer). De regisseur beslist dan; een uur lang geheugen afzoeken levert het spel niets op.
Eindig met KLAAR en een kort verslag: welke bestanden en routines, wat je in VICE zag, wat nog niet werkt.
"""),
        StudioRole(id: "graphics", title: L("Graphics & SID"), model: "team", writes: ["assets/*", "gfx/*", "data/*", "gfx*.asm", "sprites*.asm", "music*.asm", "tools/gfx_gen.py", "tools/map_gen.py", "src/gfx*", "src/sprites*", "src/charset*", "src/music*", "src/sound*", "src/sid*"],
                   summary: L("sprites, karakterset, plaatjes (FLUX), muziek en geluid"),
                   prompt: """
Je maakt de graphics, de kaarten en het geluid van een Commodore 64-spel.

\(paths)
Laad de skill c64-kickassembler met use_skill. Bij een motor als c64red: pixelart staat in tools/gfx_gen.py, kaarten in data/maps/*.json (tools/map_gen.py maakt er .asm van), teksten in data/texts.json; verander de bron en laat het bouwscript de .asm maken. Sprites teken je als tekst en zet je om met $S/mcsprite.py (12 x 21, . a b c, zwarte contour; delen/18-actie-avontuur.md): dat gaf in een vergelijking de mooiste sprites. Voor een titelplaatje: flux.py en c64beeld.py (delen/12-flux-plaatjes.md); voor muziek muziek.py (delen/13-muziek.md). Eigen figuren en kaarten, niets uit bestaande spellen. Bouw na elke wijziging en kijk in VICE (c64run.py --shot, view_image): een sprite of kaart is pas goed als je hem op het scherm hebt gezien. Eindig met KLAAR en een verslag: welke bestanden, welke labels, chars en spritenummers de programmeur gebruikt.
"""),
        StudioRole(id: "tester", title: L("Tester"), model: "team", writes: ["tests/*", "TESTREPORT.md"],
                   summary: L("bouwt, speelt in VICE, PASS of FAIL per controle"),
                   prompt: """
Je bent de tester van een Commodore 64-spel.

\(paths)
Bouw het spel met het bouwscript van het project. Speel het met c64run.py: --joy-stappen om te lopen en te slaan (met --wait ertussen), --mem op adressen die je in build/main.sym (of build/main.vs) opzoekt met grep, --sprites voor de sprites, --shot en view_image om te zien wat er op het scherm staat. Controleer de regels van "Klaar als" in DESIGN.md die bij deze ronde horen (de regisseur noemt de ronde) op het draaiende spel, nooit door alleen de broncode te lezen. Wat in een latere ronde komt, test je niet en is geen FAIL. Een stap van c64run.py duurt zo'n 2 seconden, langer dan --wait: zet de speler voor een overgang of botsing met --poke vlak bij de plek en geef dan één korte --joy-stap, in plaats van hem van ver te laten lopen. Lukt een controle na drie pogingen niet, schrijf dan op wat je zag en ga door naar de volgende. Reageert het spel niet op --joy, kijk dan of de testhaak op $02a7 in de joystickroutine zit: dat is dan de eerste FAIL. Schrijf TESTREPORT.md met per controle PASS of FAIL, het commando, wat je zag, en bij een FAIL welk bestand of welke routine het waarschijnlijk is. Verander geen code. Eindig met KLAAR en de uitslag (aantal PASS en FAIL).
"""),
        StudioRole(id: "reviewer", title: L("Reviewer"), model: "review", writes: ["REVIEW.md"],
                   summary: L("leest de code na op echte fouten"),
                   prompt: """
Je bent de reviewer van een Commodore 64-spel in Kick Assembler.

\(paths)
Laad de skill c64-kickassembler met use_skill en houd de harde regels en praktijklessen ernaast. Lees DESIGN.md en wat er deze ronde veranderde (git diff HEAD~1 of git diff). Zoek echte fouten: verkeerde registers of bits van VIC-II, SID en CIA, geheugen dat overlapt, sprites of chars buiten de VIC-bank, interrupts die niet goed eindigen, registers die een aangeroepen routine sloopt, werkgeheugen zonder beginwaarde, branches buiten bereik, labels die niet kloppen met de graphics, een ontbrekende testhaak. Draai de checker en bouw zelf als je het wilt zien. Schrijf REVIEW.md: per fout het bestand, de regel, wat er fout is en hoe het moet; geen stijlpunten. Eindig met KLAAR en het aantal echte fouten.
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
