import SwiftUI

// Floats over an open meeting whose sound was kept.
struct PlayerBar: View {
    // What lies below it can be scrolled clear of it.
    static let room: CGFloat = 104

    @ObservedObject var model: AppModel
    let library: LibraryState
    let player: RecordingPlayer

    var body: some View {
        HStack(spacing: 14) {
            Button { library.togglePlaying(in: model) } label: {
                Label(player.isPlaying ? "Pause Recording" : "Play Recording", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Color.page)
                    .frame(width: 42, height: 42)
                    .background(.primary, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(model.isCapturing)
            .opacity(model.isCapturing ? 0.4 : 1)
            .help(model.isCapturing ? "Not while something is being recorded" : player.isPlaying ? "Pause (Space)" : "Play (Space)")
            TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.1 : 3600)) { _ in
                let time = player.time
                HStack(spacing: 14) {
                    bars(until: time / player.duration)
                    Text("\(ElapsedTime.text(time)) of \(ElapsedTime.text(player.duration))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .frame(maxWidth: 760)
        .frame(height: 62)
        .background(.regularMaterial, in: .rect(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }

    private func bars(until fraction: Double) -> some View {
        GeometryReader { space in
            HStack(spacing: 3) {
                ForEach(Array(player.levels.enumerated()), id: \.offset) { index, level in
                    Capsule()
                        .fill(.primary.opacity(Double(index) < fraction * Double(player.levels.count) ? 1 : 0.2))
                        .frame(maxWidth: 5)
                        .frame(height: 4 + CGFloat(level) * 28)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(to: $0.location.x / space.size.width) })
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(ElapsedTime.text(player.time)) of \(ElapsedTime.text(player.duration))")
        .accessibilityAdjustableAction { direction in
            let step = 15 / player.duration
            player.seek(to: player.time / player.duration + (direction == .increment ? step : -step))
        }
    }
}
