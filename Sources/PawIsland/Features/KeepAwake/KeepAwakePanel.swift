import PawKit
import SwiftUI

struct KeepAwakePanel: View {
    let model: AppModel
    private let options: [(String, Int)] = [("15m", 15), ("30m", 30), ("1h", 60), ("2h", 120), ("5h", 300), ("∞", 0)]

    var body: some View {
        let service = model.awake
        let state = service.state
        HStack(spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "cup.and.saucer").font(.system(size: 19, weight: .medium))
                    .foregroundStyle(state.active ? Color.caution : Color.dim)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(state.active ? Color.caution.opacity(0.17) : Color.card))
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.active ? "Staying awake" : "Sleep as usual").font(.pawHeadline)
                        if state.active {
                            Text(service.timeLeft).font(.pawControl).foregroundStyle(Color.caution)
                            Text(state.displayToo ? "Mac and display" : "Mac only").font(.pawDetail).foregroundStyle(Color.dim)
                            PillButton(symbol: "stop.fill", title: "Turn Off") { service.turnOff() }.padding(.top, 5)
                        } else {
                            Text("Pick a time to keep awake").font(.pawDetail).foregroundStyle(Color.dim)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 190)
            Rectangle().fill(Color.track).frame(width: 1, height: 132)
            VStack(alignment: .leading, spacing: 6) {
                Text("For").font(.pawCaptionStrong).foregroundStyle(Color.dim)
                HStack(spacing: 5) {
                    ForEach(options, id: \.1) { option in
                        choice(selected: state.active && state.minutes == option.1) { service.start(minutes: option.1) } label: {
                            Text(option.0).font(option.1 == 0 ? .pawTitle : .pawControl)
                        }
                        .accessibilityLabel(option.1 == 0 ? "No limit" : option.0)
                    }
                }
                Text("Stays awake").font(.pawCaptionStrong).foregroundStyle(Color.dim).padding(.top, 3)
                HStack(spacing: 5) {
                    choice(selected: state.displayToo) { service.setDisplayToo(true) } label: { option("display", "Mac and display") }
                    choice(selected: !state.displayToo) { service.setDisplayToo(false) } label: { option("laptopcomputer", "Mac only") }
                }
            }
        }
        .padding(.leading, 19).padding(.trailing, 19).padding(.bottom, 10)
    }

    private func option(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11))
            Text(title).font(.pawControl)
        }
    }

    private func choice<L: View>(selected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity).frame(height: 27)
                .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(selected ? Color.caution : Color.card))
                .foregroundStyle(selected ? Color.black : Color.white)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
