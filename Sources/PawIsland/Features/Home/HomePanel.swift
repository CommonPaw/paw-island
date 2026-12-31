import SwiftUI

struct HomePanel: View {
    let model: AppModel
    let select: (AppID) -> Void

    var body: some View {
        HStack(spacing: 0) {
            player.frame(width: 306, alignment: .leading)
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 136)
            week.frame(maxWidth: .infinity).padding(.leading, 17)
        }
        .padding(.leading, 18).padding(.trailing, 18).padding(.bottom, 12).padding(.top, 2)
    }

    @ViewBuilder private var player: some View {
        let media = model.media
        if let track = media.track {
            HStack(spacing: 15) {
                ArtworkView(media: media, side: 83, glow: true)
                    .onTapGesture { if model.has(.nowPlaying) { select(.nowPlaying) } }
                VStack(alignment: .leading, spacing: 0) {
                    Text(track.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(track.artist).font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(1)
                    Scrubber(media: media, showTimes: false, interactive: false).padding(.top, 5)
                    TransportControls(media: media, size: 14, spacing: 12).offset(x: -5).padding(.top, 1)
                }
                .frame(width: 196, alignment: .leading)
            }
        } else {
            HStack(spacing: 15) {
                ArtworkView(media: media, side: 83)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Nothing playing").font(.system(size: 13.5, weight: .semibold))
                    Text("Music from any player").font(.system(size: 12)).foregroundStyle(Color.dim)
                }
            }
        }
    }

    private var week: some View {
        VStack(spacing: 12) {
            HStack(spacing: 0) {
                strip
                if model.battery.state.present {
                    Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 35).padding(.horizontal, 8)
                    Button { if model.has(.battery) { select(.battery) } } label: {
                        VStack(spacing: 6) {
                            BatteryGlyph(state: model.battery.state, width: 25)
                            Text("\(model.battery.state.percent)%").font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(model.battery.state.pluggedIn ? Color.islandGreen : .white)
                        }
                        .frame(width: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            eventCard
        }
    }

    private var strip: some View {
        let cal = Foundation.Calendar.current
        let today = model.isDemo ? model.calendar.now : Date()
        let start = CalendarService.weekStart(containing: today)
        let names = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]
        return HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { offset in
                let day = cal.date(byAdding: .day, value: offset, to: start)!
                let isToday = cal.isDate(day, inSameDayAs: today)
                VStack(spacing: 3) {
                    Text(names[offset]).font(.system(size: 8.5, weight: .bold)).foregroundStyle(isToday ? Color.white : Color.dim)
                    Text("\(cal.component(.day, from: day))").font(.system(size: 13, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(isToday ? Color.islandBlue : .clear))
                    HStack(spacing: 2) {
                        ForEach(Array(colors(on: day).enumerated()), id: \.offset) { _, color in
                            Circle().fill(Color(nsColor: color)).frame(width: 3, height: 3)
                        }
                    }
                    .frame(height: 4)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func colors(on day: Date) -> [NSColor] {
        var result: [NSColor] = []
        for event in model.calendar.events where Foundation.Calendar.current.isDate(event.start, inSameDayAs: day) {
            if !result.contains(event.color) { result.append(event.color) }
            if result.count == 3 { break }
        }
        return result
    }

    @ViewBuilder private var eventCard: some View {
        let service = model.calendar
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let now = model.isDemo ? service.now : Date()
            let event = service.events.first { !$0.allDay && $0.end > now }
            HStack(spacing: 10) {
                Capsule().fill(event.map { Color(nsColor: $0.color) } ?? Color.white.opacity(0.2)).frame(width: 3, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    if let event {
                        Text(event.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text("\(event.status(now: now)) · \(Format.time(event.start))").font(.system(size: 9.5)).foregroundStyle(Color.dim)
                    } else {
                        Text(service.authorized ? "Nothing coming up" : "Calendar").font(.system(size: 11.5, weight: .semibold))
                        Text(service.authorized ? "Your week is clear" : service.denied ? "Access is off" : "Show your next event here")
                            .font(.system(size: 9.5)).foregroundStyle(Color.dim)
                    }
                }
                Spacer()
                if let url = event?.join { JoinButton(url: url) }
                else if !service.authorized { PillButton(title: service.denied ? "Settings" : "Allow") { service.requestAccess() } }
            }
            .padding(.horizontal, 9).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.card))
            .contentShape(Rectangle())
            .onTapGesture { if model.has(.upNext) { select(.upNext) } }
        }
        .frame(height: 38)
    }
}
