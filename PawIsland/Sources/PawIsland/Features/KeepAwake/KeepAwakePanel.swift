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
                    .foregroundStyle(state.active ? Color.islandYellow : Color.dim)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(state.active ? Color.islandYellow.opacity(0.17) : Color.card))
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.active ? "Staying awake" : "Sleep as usual").font(.system(size: 13.5, weight: .semibold))
                        if state.active {
                            Text(service.timeLeft).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.islandYellow)
                            Text(state.displayToo ? "Mac and display" : "Mac only").font(.system(size: 10.5)).foregroundStyle(Color.dim)
                            PillButton(symbol: "stop.fill", title: "Turn Off") { service.turnOff() }.padding(.top, 5)
                        } else {
                            Text("Pick a time to keep awake").font(.system(size: 10.5)).foregroundStyle(Color.dim)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 190)
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 132)
            VStack(alignment: .leading, spacing: 6) {
                Text("For").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.dim)
                HStack(spacing: 5) {
                    ForEach(options, id: \.1) { option in
                        choice(selected: state.active && state.minutes == option.1) { service.start(minutes: option.1) } label: {
                            Text(option.0).font(.system(size: option.1 == 0 ? 15 : 11.5, weight: .semibold))
                        }
                        .accessibilityLabel(option.1 == 0 ? "No limit" : option.0)
                    }
                }
                Text("Stays awake").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.dim).padding(.top, 3)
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
            Text(title).font(.system(size: 11.5, weight: .semibold))
        }
    }

    private func choice<L: View>(selected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity).frame(height: 27)
                .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.islandYellow : Color.card))
                .foregroundStyle(selected ? Color.black : Color.white)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
