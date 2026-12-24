import SwiftUI
import UIKit

/// Lightweight local actions under a finished answer: copy, read aloud (on-device TTS),
/// share. Deliberately icon-only and low-contrast so the answer stays the main content;
/// thumbs-up/down are omitted until the host has a real feedback channel.
struct AnswerActionsView: View {
    let text: String
    @State private var copied = false
    @State private var showShare = false
    @StateObject private var speech = AnswerSpeechController()
    @State private var copyReset: DispatchWorkItem?

    var body: some View {
        HStack(spacing: 2) {
            actionButton(icon: copied ? "checkmark" : "doc.on.doc",
                         label: copied ? L10n.t("已复制") : L10n.t("复制回答"),
                         value: copied ? "已复制" : "",
                         identifier: "answer.copy",
                         active: copied) {
                copy()
            }
            actionButton(icon: speech.speaking ? "stop.fill" : "speaker.wave.2",
                         label: speech.speaking ? L10n.t("停止朗读") : L10n.t("朗读回答"),
                         value: speech.speaking ? "朗读中" : "",
                         identifier: "answer.readAloud",
                         active: speech.speaking) {
                speech.toggle(text)
            }
            actionButton(icon: "square.and.arrow.up",
                         label: L10n.t("分享回答"),
                         value: "",
                         identifier: "answer.share",
                         active: false) {
                showShare = true
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answer.actions")
        .sheet(isPresented: $showShare) {
            ActivityView(items: [text])
        }
        .onDisappear {
            copyReset?.cancel()
            speech.stop()
        }
    }

    private func actionButton(icon: String, label: String, value: String, identifier: String,
                              active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(Font.dshScaled(size: 13, weight: .medium))
                .foregroundStyle(active ? Palette.accentInk : Palette.faint)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    private func copy() {
        UIPasteboard.general.string = text
        Haptics.light()
        copied = true
        copyReset?.cancel()
        let work = DispatchWorkItem { copied = false }
        copyReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }
}
