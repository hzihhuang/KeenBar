import SwiftUI

/// An anchor follows scrolling, column changes and window resizing without storing global coordinates.
struct LibraryOrigin: PreferenceKey {
    struct Source {
        let bounds: Anchor<CGRect>
        let thumbnail: CGImage?
    }
    static let defaultValue: Source? = nil
    static func reduce(value: inout Source?, nextValue: () -> Source?) {
        if let source = nextValue() { value = source }
    }
}

private struct LibraryZoom: AnimatableModifier {
    let start: CGRect
    let end: CGRect
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
        // Resize the container, not the pixels. Wide screenshots keep their aspect ratio.
        return content
            .frame(width: mix(start.width, end.width), height: mix(start.height, end.height))
            .clipShape(RoundedRectangle(cornerRadius: mix(6, 11), style: .continuous))
            .position(x: mix(start.midX, end.midX), y: mix(start.midY, end.midY))
            .opacity(min(1, progress * 7))
    }
}

struct LibraryPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var formatHighlight
    let id: String
    let history: ScreenshotHistory
    let color: SampledColors.Swatch?
    let format: SampledColors.Format
    let thumbnail: CGImage?
    let origin: CGRect?
    let size: CGSize
    let shown: Bool
    @State private var loaded: (id: String, image: CGImage)?
    @State private var failedID: String?

    private var source: CGRect {
        if let origin, origin.intersects(CGRect(origin: .zero, size: size)) { return origin }
        return CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.18, dy: size.height * 0.18)
    }

    private var destination: CGRect {
        CGRect(x: 26, y: 24, width: max(1, size.width - 52),
               height: max(1, size.height - (color == nil ? 66 : 91)))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(shown ? 0.17 : 0)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .paper).opacity(0.96))
                .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                .padding(10).opacity(shown ? 1 : 0)
            ZStack {
                media.id(id).transition(.opacity)
            }
            .animation(reduceMotion || !shown ? nil : .easeInOut(duration: 0.16), value: id)
            .modifier(LibraryZoom(start: source, end: destination, progress: shown ? 1 : 0))
            details.padding(.bottom, 20).opacity(shown ? 1 : 0)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .smooth(duration: 0.30), value: shown)
        .task(id: shown ? id : nil) {
            if !shown {
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                loaded = nil
                return
            }
            failedID = nil
            guard let uuid = UUID(uuidString: id), loaded?.id != id else { return }
            let entry = await history.entry(id: uuid, includeRecall: false)
            guard !Task.isCancelled else { return }
            if let entry { loaded = (id, entry.image) }
            else { failedID = id; loaded = nil }
        }
    }

    @ViewBuilder private var media: some View {
        if let color {
            color.color
        } else if failedID == id {
            Text(L("这张截图已不可用")).foregroundStyle(.secondary)
        } else if let image = loaded?.id == id ? loaded?.image : thumbnail {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else if shown {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder private var details: some View {
        if let color {
            HStack(spacing: 5) {
                ForEach(SampledColors.Format.allCases, id: \.self) { kind in
                    Text(color.value(kind)).lineLimit(1).minimumScaleFactor(0.75)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(kind == format ? Color(nsColor: .violet) : Color.secondary)
                        .padding(.horizontal, 8).frame(height: 36)
                        .background {
                            if kind == format {
                                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .selectedWash))
                                    .matchedGeometryEffect(id: "format", in: formatHighlight)
                            }
                        }
                }
            }
            .padding(.horizontal, 18)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: format)
        } else if let loaded, loaded.id == id {
            Text("\(loaded.image.width) × \(loaded.image.height)").font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
