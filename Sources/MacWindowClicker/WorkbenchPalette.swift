import SwiftUI

struct WorkbenchPalette {
    let scheme: ColorScheme

    var paper: Color { color(0xfcfcfa, 0x222723) }
    var pane: Color { color(0xf4f5ef, 0x1a211f) }
    var canvas: Color { color(0xecefe8, 0x19201e) }
    var header: Color { color(0xf9faf5, 0x252c29) }
    var line: Color { color(0xd7dfd7, 0x3b4943) }
    var lifted: Color { color(0xffffff, 0x26312c) }
    var muted: Color { color(0x53635c, 0xaebdb4) }
    var accent: Color { color(0x13745f, 0x8ee1c1) }
    var action: Color { color(0x13745f, 0x216c59) }
    var selected: Color { color(0xdcece2, 0x243d32) }
    var danger: Color { color(0xa33931, 0xffb4a9) }
    var waiting: Color { color(0x7e5419, 0xf0c67d) }

    func status(_ state: RunState) -> Color {
        switch state {
        case .running, .finished: return accent
        case .paused, .countdown, .waiting, .scheduled, .reconnecting, .stopping: return waiting
        case .failed, .stopped: return danger
        case .idle: return muted
        }
    }

    private func color(_ light: UInt32, _ dark: UInt32) -> Color {
        let value = scheme == .dark ? dark : light
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
}

struct RunStatusLabel: View {
    let state: RunState
    let title: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = WorkbenchPalette(scheme: scheme).status(state)
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(title).font(.callout.weight(.semibold))
        }
        .foregroundStyle(color)
    }
}

struct RunProgressTrack: View {
    let sent: Int
    let total: Int?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let total, total > 0 {
            ProgressView(value: min(Double(sent) / Double(total), 1))
                .progressViewStyle(.linear)
                .tint(WorkbenchPalette(scheme: scheme).accent)
                .accessibilityLabel("任务进度")
        }
    }
}
