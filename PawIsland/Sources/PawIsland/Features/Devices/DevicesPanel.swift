import SwiftUI

struct DevicesPanel: View {
    let model: AppModel

    var body: some View {
        let service = model.devices
        if !model.isDemo && !model.prefs.bluetoothAllowed && !DevicesService.alreadyAuthorized {
            EmptyState(symbol: "headphones", title: "Show Bluetooth devices", detail: "macOS will ask for Bluetooth access.", button: "Allow Bluetooth") {
                model.prefs.bluetoothAllowed = true
            }
        } else if !model.isDemo && DevicesService.authorizationDenied {
            EmptyState(symbol: "headphones", title: "Bluetooth access is off", button: "Open Privacy Settings") {
                openSettingsPane("com.apple.preference.security?Privacy_Bluetooth")
            }
        } else if service.devices.isEmpty {
            EmptyState(symbol: "headphones", title: "No devices connected", detail: "Connected Bluetooth devices show up here.")
        } else {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 6) { ForEach(service.devices) { row($0) } }.padding(.top, 10)
            }
            .padding(.horizontal, 18).padding(.bottom, 12)
        }
    }

    private func row(_ device: DeviceInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.symbol).font(.system(size: 12.5))
                .frame(width: 25, height: 25).background(Circle().fill(.white.opacity(0.11)))
            VStack(alignment: .leading, spacing: 0) {
                Text(device.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(device.kind).font(.system(size: 10)).foregroundStyle(Color.dim)
            }
            Spacer()
            if device.batteries.isEmpty {
                Text("No battery reading").font(.system(size: 10.5)).foregroundStyle(Color.dim)
            }
            ForEach(device.batteries, id: \.label) { battery in
                HStack(spacing: 4) {
                    if !battery.label.isEmpty { Text(battery.label).font(.system(size: 10.5)).foregroundStyle(Color.dim) }
                    BatteryGlyph(state: BatteryState(present: true, percent: battery.percent), width: 18)
                    Text("\(battery.percent)%").font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                }
                .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 8).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.card))
    }
}
