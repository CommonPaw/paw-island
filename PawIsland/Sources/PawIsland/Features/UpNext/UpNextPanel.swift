import SwiftUI

enum UpNextScope: String, CaseIterable { case next = "Next", day = "Day", week = "Week" }

struct JoinButton: View {
    let url: URL
    var title = "Join"

    var body: some View {
        PillButton(symbol: "video.fill", title: title, fill: .islandBlue, help: "Join call") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct CalendarAccessPrompt: View {
    let service: CalendarService

    var body: some View {
        EmptyState(symbol: "calendar.badge.exclamationmark",
                   title: service.denied ? "Calendar access is off" : "See your next event here",
                   detail: "Events stay on this Mac.",
                   button: service.denied ? "Open Privacy Settings" : "Allow Calendar Access") {
            service.requestAccess()
        }
    }
}

struct UpNextPanel: View {
    let model: AppModel
    @State private var scope = UpNextScope.next

    var body: some View {
        let service = model.calendar
        if !service.authorized {
            CalendarAccessPrompt(service: service)
        } else {
            VStack(spacing: 4) {
                HStack {
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach(UpNextScope.allCases, id: \.self) { s in
                            Button { scope = s } label: {
                                Text(s.rawValue).font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(scope == s ? Color.white : Color.dim)
                                    .frame(width: 42, height: 20)
                                    .background(Capsule().fill(.white.opacity(scope == s ? 0.18 : 0)))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(2).background(Capsule().fill(Color.card))
                }
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    content(service)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 18).padding(.top, 2).padding(.bottom, 10)
        }
    }

    @ViewBuilder private func content(_ service: CalendarService) -> some View {
        let now = Date()
        switch scope {
        case .next:
            if let event = service.events.first(where: { !$0.allDay && $0.end > now }) {
                HStack(spacing: 12) {
                    Capsule().fill(Color(nsColor: event.color)).frame(width: 3, height: 49)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.status(now: now).uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(Color(hex: 0x6FA2FF))
                        Text(event.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text("\(event.range) · \(event.calendar)").font(.system(size: 11.5)).foregroundStyle(Color.dim).lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 7) {
                        if let url = event.join { JoinButton(url: url, title: "Join call") }
                        PillButton(symbol: "calendar", title: "Calendar", action: openCalendar)
                    }
                }
                .frame(maxHeight: .infinity)
                .padding(.bottom, 14)
            } else {
                EmptyState(symbol: "calendar", title: "Nothing coming up")
            }
        case .day:
            list(service.events.filter { Foundation.Calendar.current.isDate($0.start, inSameDayAs: now) && $0.end > now || $0.allDay && $0.start <= now && $0.end > now }, showDay: false, empty: "Nothing else today")
        case .week:
            let limit = now.addingTimeInterval(7 * 86400)
            list(service.events.filter { $0.end > now && $0.start < limit }, showDay: true, empty: "Nothing this week")
        }
    }

    @ViewBuilder private func list(_ events: [CalEvent], showDay: Bool, empty: String) -> some View {
        if events.isEmpty {
            EmptyState(symbol: "calendar", title: empty)
        } else {
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(events) { event in
                        HStack(spacing: 9) {
                            Capsule().fill(Color(nsColor: event.color)).frame(width: 3, height: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(event.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                Text("\(showDay ? day(event.start) + " · " : "")\(event.range) · \(event.calendar)")
                                    .font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1)
                            }
                            Spacer()
                            if let url = event.join { JoinButton(url: url) }
                        }
                        .padding(.horizontal, 9).frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.card))
                    }
                }
            }
        }
    }

    private func day(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE d"
        return f.string(from: date)
    }

    private func openCalendar() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
