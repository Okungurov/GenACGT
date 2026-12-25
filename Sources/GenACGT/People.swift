import GenACGTKit
import os
import SwiftUI

/// Whose kits these are: each kit's DNA read once at some 2,400 places (`KitDNA`, seconds, kept with its file), and what it
/// says beside the other kits' (`SamePerson`). It only offers and warns; the Person of a kit is the person's own word.
@MainActor @Observable
final class PeopleStore {
    /// The file whose DNA is read now, and how far it is.
    private(set) var reading: (file: URL, session: UUID, fraction: Double)?
    /// What the open kit's DNA says beside the others'.
    private(set) var findings: [UUID: SamePerson.Finding] = [:]
    /// Files that could not be read: once a launch (the tool's words are in Window › Activity).
    @ObservationIgnored private var failed: Set<String> = []

    /// Reads a genome's DNA when it is not kept yet, then looks at whose it is.
    func read(_ source: StatsSource, session: UUID, model: AppModel) {
        guard reading == nil, !failed.contains(source.id), let build = source.build, !Self.isKept(source.url),
              let samtools = model.tools.samtools, let bcftools = model.tools.bcftools, let list = model.tools.peopleSites else { return }
        reading = (source.url, session, 0)
        let (url, reference, environment) = (source.url, source.reference, model.tools.environment)
        Task {
            let found = await ToolLog.$purpose.withValue("DNA of \(url.lastPathComponent), to tell whose kit it is") {
                await Task.detached(priority: .utility) { () -> KitDNA? in
                    try? KitDNA.read(url, build: build, reference: reference, sites: KitDNA.sites(list), samtools: samtools, bcftools: bcftools,
                                     environment: environment) { fraction in
                        Task { @MainActor in if self.reading != nil { self.reading?.fraction = fraction } }
                    }
                }.value
            }
            reading = nil
            if let found, let data = try? JSONEncoder().encode(found) { FileResults.write(KitDNA.kind, data, for: url) } else { failed.insert(url.path) }
            compare(session, model: model)
        }
    }

    /// The same from a chip's raw data (a moment, nothing to show).
    func read(chip: ChipTest.File, session: UUID, model: AppModel) {
        guard !failed.contains(chip.path), !Self.isKept(chip.url), let list = model.tools.peopleSites else { return }
        failed.insert(chip.path)   // one reading a launch, whatever it gives
        Task {
            let found = await Task.detached(priority: .utility) { () -> KitDNA? in
                (try? String(contentsOf: chip.url, encoding: .utf8)).map { KitDNA.read(chip: $0, isVCF: chip.isVCF, sites: KitDNA.sites(list)) }
            }.value
            if let found, let data = try? JSONEncoder().encode(found) { FileResults.write(KitDNA.kind, data, for: chip.url) }
            compare(session, model: model)
        }
    }

    private static func isKept(_ url: URL) -> Bool {
        FileResults.read(KitDNA.kind, for: url).flatMap { try? JSONDecoder().decode(KitDNA.self, from: $0) }?.isCurrent == true
    }

    /// What the kit's DNA says beside the others', from what is kept (no file is read).
    func compare(_ id: UUID, model: AppModel) {
        // Snapshots of a test store: APP_SNAPSHOT_FINDING=same, y or not, against the first kit with a name.
        if Store.isOverridden, let asked = ProcessInfo.processInfo.environment["APP_SNAPSHOT_FINDING"],
           let other = model.sessions.first(where: { $0.id != id && model.kitCard(for: $0)[.person] != nil }) {
            findings[id] = asked == "same" ? .same(other.id) : asked == "y" ? .yFits(other.id) : .notSame(other.id)
            return
        }
        guard let session = model.sessions.first(where: { $0.id == id }) else { findings[id] = nil; return }
        let begun = ContinuousClock.now
        defer { AppModel.slow("person compare", since: begun) }
        // The Y branches are asked only for a kit with no name yet (`SamePerson`): reading every kit's takes the longest.
        let calls = model.kitCard(for: session)[.person] == nil ? model.haplogroupCalls(model.sessions) : [:]
        func kit(_ session: WGSSession) -> SamePerson.Kit {
            let card = model.kitCard(for: session), y = calls[session.id.uuidString + "Y"]
            return .init(id: session.id, person: card[.person], dna: card[.health]?.hasPrefix("Unusable") == true ? nil : model.dna(of: session), isYTest: card.isYTest || card.isYCapture,
                         yBranch: y?.branch, yPath: y?.path ?? [], yAge: y?.tmrca)
        }
        findings[id] = SamePerson.finding(kit(session), among: model.sessions.filter { $0.id != id }.map(kit))
    }
}

extension AppModel {
    /// The DNA kept for a kit's files: the one that knows the most places.
    func dna(of session: WGSSession) -> KitDNA? {
        Set([session.folders[.input]?.url.path, session.kitResultsFolder?.path].compactMap { $0 })
            .flatMap { (try? vault.fileResults(kind: KitDNA.kind, under: $0)) ?? [] }
            .compactMap { try? JSONDecoder().decode(KitDNA.self, from: $0.data) }
            .filter(\.isCurrent).max { $0.known < $1.known }
    }

    /// The call that stands for each kit's Y and mtDNA, by the kit's id and the line ("…Y", "…mtDNA").
    func haplogroupCalls(_ kits: [WGSSession]) -> [String: HaplogroupTable.Call] {
        let labels = Dictionary(uniqueKeysWithValues: kits.map { ($0.id, $0.id.uuidString) })
        let calls = ((try? HaplogroupTable.calls(vault: vault, sessions: kits, labels: labels)) ?? []).filter(\.used)
        return Dictionary(calls.map { ($0.kit + $0.line, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Work on the main thread that took longer than a frame or two, in the log: `log show --predicate 'category == "slow"'`.
    static func slow(_ what: String, since begun: ContinuousClock.Instant) {
        let took = ContinuousClock.now - begun
        if took > .milliseconds(30) { Logger(subsystem: "com.genacgt.app", category: "slow").notice("\(what, privacy: .public) \(took.formatted(.units(allowed: [.milliseconds])), privacy: .public)") }
    }

    /// Every kit of a person, the open one too, newest first as in the list.
    func kits(of person: String) -> [WGSSession] {
        let key = PersonGroups.key(person)
        return sessions.filter { PersonGroups.key(kitCard(for: $0)[.person]) == key }
    }

    /// The best answers over a person's kits, each with the kit it comes from.
    func best(of kits: [WGSSession]) -> PersonBest {
        let begun = ContinuousClock.now
        defer { Self.slow("person best", since: begun) }
        let calls = haplogroupCalls(kits)
        return PersonBest(kits.map { kit in
            let card = kitCard(for: kit)
            return .init(id: kit.id, label: TestKindBadge.describe(card).text, card: card,
                         yPath: calls[kit.id.uuidString + "Y"]?.path ?? [], mtPath: calls[kit.id.uuidString + "mtDNA"]?.path ?? [])
        })
    }

    /// The last step of the first analysis: the kit's DNA, once, when no other step and no run is going.
    func readPerson(_ workspace: SessionWorkspace) {
        let id = workspace.sessionID
        if workspace.isChipSession {
            if let chip = workspace.chips.first { people.read(chip: chip, session: id, model: self) }
        } else if !runs.isBusy, haploStore.running.isEmpty, statsStore.measuring.isEmpty,
                  let source = StatsSource.all(workspace).first(where: { file in
                      !file.isPartBuild && !file.isGenomeVCF && !file.waitsForReference && file.build != nil
                          && statsStore.stats[file.id]?.coversGenome == true && HaplogroupFinder.hasIndex(file.url)
                  }) {
            people.read(source, session: id, model: self)
        }
        people.compare(id, model: self)
    }

    /// The question or the warning over Source, from the kit's DNA: never an answer by itself.
    func personProblem(_ session: WGSSession) -> SessionProblem? {
        guard let finding = people.findings[session.id] else { return nil }
        func kit(_ id: UUID) -> (session: WGSSession, card: KitCard)? {
            sessions.first { $0.id == id }.map { ($0, kitCard(for: $0)) }
        }
        func named(_ card: KitCard) -> String {
            [TestKindBadge.describe(card).text, card[.kitID]].compactMap { $0 }.joined(separator: " ")
        }
        let mine = kitCard(for: session)
        func join(_ other: (session: WGSSession, card: KitCard)) -> SessionProblem.Fix {
            if let person = other.card[.person] ?? mine[.person] {
                return .init(title: "Add to \(person)", help: "Both kits get the Person \(person) and stand together in Previous Kits; their files and results stay apart", anytime: true) { [weak self] in
                    self?.setPerson(person, for: [session.id, other.session.id])
                }
            }
            return .init(title: "Same Person…", help: "Asks for the name both kits stand under in Previous Kits; their files and results stay apart", anytime: true) { [weak self] in
                self?.namingPerson = [session.id, other.session.id]
            }
        }
        switch finding {
        case .same(let id):
            guard let other = kit(id) else { return nil }
            let who = other.card[.person] ?? other.session.name
            return SessionProblem(id: "person-same|" + id.uuidString, title: "Same person as \(who)?",
                                  detail: "This kit’s DNA matches \(named(other.card)) across the whole genome.",
                                  fix: join(other), asks: true, no: "Not the Same")
        case .yFits(let id):
            guard let other = kit(id) else { return nil }
            let who = other.card[.person] ?? other.session.name
            let isMine = mine.isYTest || mine.isYCapture
            return SessionProblem(id: "person-y|" + id.uuidString,
                                  title: isMine ? "\(TestKindBadge.describe(mine).text) fits \(who)" : "\(who)’s \(TestKindBadge.describe(other.card).text) fits this kit",
                                  detail: "The Y branch is the same. A father, a brother, or a cousin can share it, so only you know whose test this is.",
                                  fix: join(other), asks: true, no: "Someone Else")
        case .notSame(let id):
            guard let other = kit(id), let person = mine[.person] else { return nil }
            return SessionProblem(id: "person-not|" + id.uuidString, title: "Not the same DNA as \(person)’s \(named(other.card))",
                                  detail: "This kit is listed under \(person), but its DNA is another person’s. The lab may have mixed up the samples, or the name is wrong.",
                                  fix: .init(title: "Change Person…", help: "Opens Edit Session, where the kit’s Person is", anytime: true) { [weak self] in self?.showsEditSheet = true },
                                  no: "Keep")
        }
    }

    /// One Person for several kits.
    func setPerson(_ person: String, for ids: [UUID]) {
        for id in ids where sessions.first(where: { $0.id == id }).map({ kitCard(for: $0)[.person] }) != person { setFact(.person, person, for: id) }
        for id in ids { people.compare(id, model: self) }
    }
}
