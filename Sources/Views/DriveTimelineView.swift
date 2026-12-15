import SwiftUI

struct DriveTimelineView: View {
    let clips: [DriveClip]
    let currentDayMinute: Double
    let isIndexingBackground: Bool
    let onScrubToMinute: (Double) -> Void

    @State private var zoomLevel: CGFloat = 2.0
    @State private var isDragging: Bool = false
    @State private var dragMinute: Double = 0

    private let baseWidth: CGFloat = 960
    private var totalWidth: CGFloat { baseWidth * zoomLevel }
    private var displayedMinute: Double { isDragging ? dragMinute : currentDayMinute }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(red: 0.06, green: 0.73, blue: 0.51))
                        .frame(width: 8, height: 8)
                    Text(formatDayMinute(displayedMinute))
                        .font(.system(.subheadline, design: .monospaced).bold())
                        .foregroundStyle(.white)
                    if isDragging {
                        Text("(Thả tay để phát)")
                            .font(.caption2)
                            .foregroundStyle(.cyan)
                    } else if isIndexingBackground {
                        Text("• Đang nạp giờ cũ...")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach([1.0, 2.0, 4.0], id: \.self) { z in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { zoomLevel = CGFloat(z) }
                        } label: {
                            Text("\(Int(z))×")
                                .font(.caption2.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(zoomLevel == CGFloat(z) ? Color.cyan : Color.white.opacity(0.1))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 12)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.white.opacity(0.06))
                            .frame(width: totalWidth, height: 54)

                        Canvas { context, size in
                            for clip in clips {
                                let x1 = CGFloat(clip.dayStartMinute) / 1440.0 * size.width
                                let x2 = CGFloat(clip.dayEndMinute) / 1440.0 * size.width
                                let rect = CGRect(x: x1, y: 22, width: max(2.0, x2 - x1 - 0.3), height: 26)
                                context.fill(
                                    Path(roundedRect: rect, cornerRadius: 1.5),
                                    with: .color(Color(red: 0.06, green: 0.73, blue: 0.51).opacity(0.88))
                                )
                            }

                            for h in 0...24 {
                                let x = CGFloat(h) / 24.0 * size.width
                                var tick = Path()
                                tick.move(to: CGPoint(x: x, y: 0))
                                tick.addLine(to: CGPoint(x: x, y: 18))
                                context.stroke(tick, with: .color(.white.opacity(0.28)), lineWidth: 1)

                                if h < 24 {
                                    let label = Text(String(format: "%02d:00", h))
                                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.65))
                                    context.draw(label, at: CGPoint(x: x + 18, y: 10))
                                }
                            }

                            let px = CGFloat(max(0, min(1440, displayedMinute))) / 1440.0 * size.width
                            var head = Path()
                            head.move(to: CGPoint(x: px, y: 0))
                            head.addLine(to: CGPoint(x: px, y: size.height))
                            context.stroke(head, with: .color(.red), lineWidth: 2.2)

                            let knob = CGRect(x: px - 5, y: 0, width: 10, height: 10)
                            context.fill(Path(ellipseIn: knob), with: .color(.red))
                        }
                        .frame(width: totalWidth, height: 54)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    isDragging = true
                                    let ratio = max(0, min(1, value.location.x / totalWidth))
                                    dragMinute = Double(ratio) * 1440.0
                                }
                                .onEnded { value in
                                    let ratio = max(0, min(1, value.location.x / totalWidth))
                                    let target = Double(ratio) * 1440.0
                                    isDragging = false
                                    onScrubToMinute(target)
                                }
                        )

                        HStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { hour in
                                Color.clear.frame(width: totalWidth / 24.0, height: 1).id("hour_\(hour)")
                            }
                        }
                        .allowsHitTesting(false)
                    }
                    .padding(.horizontal, 12)
                }
                .onChange(of: Int(currentDayMinute / 60)) { hour in
                    if !isDragging {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo("hour_\(max(0, min(23, hour)))", anchor: .center)
                        }
                    }
                }
                .onAppear {
                    let hour = Int(currentDayMinute / 60)
                    proxy.scrollTo("hour_\(max(0, min(23, hour)))", anchor: .center)
                }
            }
        }
        .padding(.vertical, 8)
        .background(Color(red: 0.09, green: 0.11, blue: 0.15))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func formatDayMinute(_ minuteOfDay: Double) -> String {
        let clamped = max(0, min(1439.99, minuteOfDay))
        let totalSec = Int(clamped * 60)
        return String(format: "%02d:%02d:%02d", totalSec / 3600, (totalSec % 3600) / 60, totalSec % 60)
    }
}
