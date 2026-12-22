import SwiftUI

/// The first run's introduction: who measures first and what the serial is
/// for, a card at a time. Shown once, between boot and home; 略過 or the
/// last card's 開始 moves on. The web version's `INTRO` has the same cards.
struct IntroScreen: View {
    let model: MeterModel

    @State private var index = 0

    private static let cards: [(title: String, note: String)] = [
        ("先測的人", "按「我先開始測」，回答 3 題、按住測量，會拿到一組 SM- 開頭的序號。"),
        ("把序號傳給對方", "用分享或複製傳出去。一組序號只能用一次，24 小時內有效。"),
        ("對方輸入序號再測", "對方按「我有對方的序號」，輸入後也測一次。測完，兩邊會看到同一份配對報告。"),
    ]

    private var last: Bool { index == Self.cards.count - 1 }

    var body: some View {
        let card = Self.cards[index]
        HudScreen(preset: .intro) {
            HStack(alignment: .center, spacing: 8) {
                ReadoutChip(text: "GUIDE \(index + 1)/\(Self.cards.count)", size: .s)
                Spacer(minLength: 0)
                HudButton(title: "略過", size: .small) { model.finishIntro() }
            }

            Spacer(minLength: 0)

            HudPlate {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: "%02d", index + 1))
                        .font(IR.mono(26))
                        .foregroundStyle(IR.thermal70)
                    Text(card.title)
                        .font(IR.cjk(20, .bold))
                        .foregroundStyle(IR.onPlate)
                    Text(card.note)
                        .font(IR.cjk(12.5))
                        .lineSpacing(8)
                        .foregroundStyle(IR.onPlateVariant)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }

            HudButton(title: last ? "開始" : "下一張", role: .primary) {
                if last {
                    model.finishIntro()
                } else {
                    withAnimation(IR.uiCurve) { index += 1 }
                }
            }
        }
    }
}
