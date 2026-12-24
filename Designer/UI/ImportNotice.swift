import SwiftUI

/// The small glass message that floats at the top of the canvas after an import, an export or a
/// paste hint: dismissible, and gone on its own after a few seconds.
struct ImportNoticeView: View {
    let editor: Editor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let notice = editor.notice {
                toast(notice)
                    .frame(maxWidth: 480)
                    .padding(.top, DS.lg)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .id(notice.id)
            }
        }
        .animation(.snappy(duration: 0.28), value: editor.notice)
        .allowsHitTesting(editor.notice != nil)
    }

    private func toast(_ notice: EditorNotice) -> some View {
        // A size or a count goes on the line; a sentence goes under it.
        let short = notice.detail.map { $0.count <= 16 } ?? false
        return HStack(spacing: DS.md) {
            if notice.isProgress {
                ProgressView().controlSize(.small).tint(.accentColor).frame(width: 16, height: 16)
            } else if !notice.files.isEmpty {
                Image(icon: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color.accentColor, in: .rect(cornerRadius: DS.radiusXS + 0.5))
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DS.sm) {
                    Text(notice.message)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(notice.files.isEmpty ? 2 : 1)
                        .truncationMode(.middle)
                    if short, let detail = notice.detail {
                        Text(detail).font(.system(size: 12.5).monospacedDigit()).opacity(0.7).fixedSize()
                    }
                }
                if !short, let detail = notice.detail {
                    Text(detail).font(.system(size: 11)).opacity(0.8).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, short || notice.detail == nil ? 0 : DS.xs)
            if !notice.isProgress {
                HStack(spacing: DS.sm) {
                    if !notice.files.isEmpty {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(notice.files)
                            editor.dismissNotice()
                        }
                        .buttonStyle(NoticeButtonStyle())
                        .fixedSize()
                    }
                    Button { editor.dismissNotice() } label: { Image(icon: "xmark").font(.system(size: 11, weight: .semibold)) }
                        .buttonStyle(NoticeButtonStyle(isRound: true))
                        .accessibilityLabel("Dismiss")
                }
                .padding(.leading, DS.xs)
            }
        }
        .foregroundStyle(DS.accentInk(scheme))
        .frame(minHeight: 28)
        .padding(.leading, 14)
        .padding(.trailing, notice.isProgress ? 16 : 6)
        .padding(.vertical, 6)
        // A capsule on one line, and no rounder than that with more.
        // The wash keeps the text readable over bright artwork.
        .background(DS.panel.opacity(0.45), in: .rect(cornerRadius: 20))
        .glassEffect(DS.accentGlass, in: .rect(cornerRadius: 20))
    }
}

/// A soft fill of the accent colour. Glass on the toast's own glass would only get muddy.
private struct NoticeButtonStyle: ButtonStyle {
    var isRound = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, isRound ? 0 : DS.lg)
            .frame(width: isRound ? 28 : nil, height: 28)
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.28 : hovering ? 0.22 : 0.15), in: .capsule)
            .contentShape(.capsule)
            .onHover { hovering = $0 }
    }
}
