import GenACGTKit
import SwiftUI

/// Make: what can be made from the kit's files, as three tiles under Source in the order the files flow
/// (Source → Make → Run → Results): FASTQ (the reads as files), BAM (a genome on GRCh37, GRCh38, or T2T), and Export
/// (the files to send or keep: YFull's cut, microarray files, VCFs, a CRAM). A tile says what the kit has of its kind
/// and opens its sheet (`FASTQSheet`, `BuildSheet`, `ExportSheet`), where the choice is made and the run starts:
/// Make › Make FASTQ…, Build BAM…, Export… (Command-1, -2, -3).
struct MakeSection: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let session: WGSSession
    @AppStorage("make.open") private var open = true
    /// Read so the Health Report tile comes and goes with Settings › Health.
    @AppStorage(HealthModule.key) private var healthEnabled = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { open.toggle() }
            } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).imageScale(.small).foregroundStyle(.secondary)
                    Image(systemName: "hammer").foregroundStyle(.tint)
                    Text("Make").font(.subheadline.weight(.semibold))
                    Text("FASTQ, a BAM, and files to send, from this kit").font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    Spacer(minLength: 0)
                    if model.runs.isBusy { Text("One run at a time: wait for this one").font(.caption).foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(Space.sm)
            .accessibilityLabel(open ? "Hide Make" : "Show Make")
            if open, workspace.isBigYVCFSession {
                Divider()
                Text("A Big Y VCF holds calls, not reads: there is nothing to build or cut. YFull takes the Big Y BAM, which FTDNA sells apart; with it here, GenACGT reads the Y from the reads.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(Space.sm)
            } else if open, workspace.isChipSession {
                Divider()
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text("A chip test has no reads: there is no genome to build, cut, or export. Upload its raw data to GEDmatch, MyHeritage, or FTDNA as it is.")
                        .font(.callout).foregroundStyle(.secondary)
                    if model.convertibleChipVCF != nil {
                        Button("Convert to 23andMe v5…") { model.convertChipVCFToV5() }
                            .disabled(model.runs.isBusy)
                            .help("Write Genotek’s VCF as 23andMe v5 raw data for GEDmatch, MyHeritage, or FTDNA (⌃⌥⌘V). SNPs the VCF holds no line for stay --.")
                    }
                }
                .padding(Space.sm)
            } else if open {
                Divider()
                HStack(alignment: .center, spacing: Space.sm) {
                    tile(.fastq, help: "Make FASTQ… (Command-1): join the lab’s lanes, put a pair in step, or turn a BAM or CRAM back into reads")
                    tile(.bam, help: "Build BAM… (Command-2): align the reads to GRCh37, GRCh38, or T2T; choose the aligner and see this Mac’s time")
                    tile(.export, help: "Export… (Command-3): the Y and MT cut for YFull, microarray files, VCFs, a CRAM; several at once")
                }
                .padding(Space.sm)
                Divider()
                oneClick.padding(Space.sm)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .gridProbe("make", area: "session", edge: "set-in")
        .padding(.leading, Space.xl)
    }

    // MARK: One click

    /// The two goals a newcomer comes for: every run they need, in order, with what they read with fetched on the way
    /// (`Goals.swift`). While one goes, the line under them says what it is doing.
    private var oneClick: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("In one click").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: Space.sm) {
                goalTile(.yfull, help: "The file YFull takes, with every step this kit still lacks (⌃⌥⌘Y): T2T with minibwa, the Y and MT reads picked from it, those aligned with bwa mem, then the Y and MT cut. Genomes and indexes are downloaded on the way; what is made already is not made again.")
                // Only once the person turned Health Reports on (Settings › Health; 9 December 2026, the person's
                // rule), and never for a Y test: a Y capture or Big Y holds no genome to read for health.
                if healthEnabled || HealthModule.isOn, !model.kitCard(for: session).isYTest {
                    goalTile(.health, help: "A health report, with every step this kit still lacks (⌃⇧⌘H): the person’s consent first, then ClinVar, PharmCAT, and AlphaMissense downloaded while a GRCh38 build runs when the kit has none, then the reading. Not a diagnosis.")
                }
            }
            if let goal = model.goal, goal.session == session.id {
                HStack(spacing: Space.sm) {
                    ProgressView().controlSize(.small)
                    Text("\(goal.kind.title): \(goal.step)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Stop") { model.stopGoal() }
                        .controlSize(.small)
                        .help("Stop going on to the next step; a run going now goes on (Run › Cancel Run stops it)")
                }
            } else if let done = model.goalDone {
                Label(done, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func goalTile(_ kind: KitGoal, help: String) -> some View {
        Button { model.startGoal(kind) } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: kind.symbol).foregroundStyle(.tint)
                Text(kind.title).font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .center)
        }
        .buttonStyle(TileButtonStyle())
        .disabled(model.runs.isBusy || model.goal != nil)
        .help(help)
        .accessibilityLabel(kind.title)
        .accessibilityHint(help)
    }

    // MARK: Tiles

    /// A tile: its kind, centred, and nothing else; what it does is in its help and its sheet. The whole tile is the button.
    private func tile(_ sheet: MakeSheet, help: String) -> some View {
        Button { model.openMake(sheet) } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: sheet.symbol).foregroundStyle(.tint)
                Text(sheet.task + "…").font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .center)
        }
        .buttonStyle(TileButtonStyle())
        .help(help)
        .accessibilityLabel(sheet.task)
        .accessibilityHint(help)
    }
}

/// A tile that opens a sheet: a quiet card that lifts under the pointer and dims while pressed. Custom because a
/// bordered button holds one line; three tiles sit side by side, each one centred title.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration) }

    private struct Tile: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .padding(Space.sm)
                .background(RoundedRectangle(cornerRadius: 8).fill(configuration.isPressed ? AnyShapeStyle(.quaternary) : hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.quinary)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hovering ? AnyShapeStyle(.tint.opacity(0.6)) : AnyShapeStyle(.separator)))
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { hovering = $0 }
        }
    }
}
