import SwiftUI
import LoopTuneKit

/// Sidebar editor for the time blocks suggested when Loop has one all-day ISF
/// or carb ratio: a preset menu, one removable chip per block start, and a
/// menu to add a start hour.
struct ScheduleBlocksEditor: View {
    @Binding var blocks: ScheduleBlocks

    private static let presets: [(name: String, blocks: ScheduleBlocks)] = [
        ("Meals (06, 10, 14)", .meals),
        ("Every 4 hours", .every(4)),
        ("Every 6 hours", .sixHours),
        ("Every 8 hours", .every(8)),
        ("Whole day", ScheduleBlocks(startHours: [0])),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Blocks") {
                Menu(presetName) {
                    ForEach(Self.presets, id: \.name) { preset in
                        Button(preset.name) { blocks = preset.blocks }
                    }
                }
                .fixedSize()
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(blocks.startHours, id: \.self) { hour in
                    chip(hour)
                }
                addMenu
            }

            Text(blocks.rangesSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("Time blocks for ISF and carb ratio when Loop has one all-day value. Time blocks you already have in Loop are kept.")
    }

    private var presetName: String {
        Self.presets.first { $0.blocks == blocks }?.name ?? "Custom (\(blocks.count))"
    }

    private func chip(_ hour: Int) -> some View {
        HStack(spacing: 3) {
            Text(Self.time(hour))
                .monospacedDigit()
            if blocks.count > 1 {
                Button {
                    blocks = ScheduleBlocks(startHours: blocks.startHours.filter { $0 != hour })
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove the block starting at \(Self.time(hour))")
            }
        }
        .font(.callout)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.quinary, in: Capsule())
    }

    private var addMenu: some View {
        Menu {
            ForEach((0..<24).filter { !blocks.startHours.contains($0) }, id: \.self) { hour in
                Button(Self.time(hour)) { blocks = ScheduleBlocks(startHours: blocks.startHours + [hour]) }
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Add a block starting at another hour")
    }

    private static func time(_ hour: Int) -> String { String(format: "%02d:00", hour) }
}
