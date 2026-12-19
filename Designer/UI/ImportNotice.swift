import SwiftUI

/// The small message that floats at the top of the canvas after an import or a paste hint:
/// quiet, dismissible, and gone on its own after a few seconds.
struct ImportNoticeView: View {
    let editor: Editor

    var body: some View {
        ZStack {
            if let notice = editor.notice {
                HStack(alignment: .firstTextBaseline, spacing: DS.md) {
                    if notice.isProgress {
                        ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 14, height: 14)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.message)
                            .font(DS.bodyFont.weight(.medium))
                            .foregroundStyle(.primary)
                        if let detail = notice.detail {
                            Text(detail)
                                .font(DS.captionFont)
                                .foregroundStyle(DS.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !notice.isProgress {
                        Button { editor.dismissNotice() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(DS.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                    }
                }
                .padding(.horizontal, DS.lg)
                .padding(.vertical, DS.md)
                .frame(maxWidth: 420, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous).strokeBorder(DS.hairline, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
                .padding(.top, DS.xl)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(notice.id)
            }
        }
        .animation(.snappy(duration: 0.22), value: editor.notice)
        .allowsHitTesting(editor.notice != nil)
    }
}
