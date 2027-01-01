import AVFoundation
import PawKit
import SwiftUI

struct MirrorPanel: View {
    let model: AppModel

    var body: some View {
        let service = model.mirror
        HStack(alignment: .top, spacing: 14) {
            preview
                .frame(width: 184, height: 144)
                .clipShape(RoundedRectangle(cornerRadius: PawRadius.card, style: .continuous))
                .animation(PawMotion.appear, value: service.preview == nil)
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 3) { ForEach(service.cameras) { row($0) } }
                }
                HStack(spacing: 11) {
                    PillButton(symbol: "arrow.triangle.2.circlepath", title: model.prefs.mirrored ? "Mirrored" : "Not mirrored",
                               kind: model.prefs.mirrored ? .primary : .standard) { model.prefs.mirrored.toggle() }
                    Label("Nothing is recorded", systemImage: "lock.fill").font(.pawDetail).foregroundStyle(Color.dim)
                }
            }
            .frame(height: 144)
        }
        .padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 4)
        .onAppear { if !model.isDemo { model.mirror.appear(preferred: model.prefs.cameraID, mirrored: model.prefs.mirrored) } }
        .onDisappear { if model.visibleTab != .mirror { model.mirror.stop() } }
    }

    @ViewBuilder private var preview: some View {
        let service = model.mirror
        if model.isDemo {
            ZStack(alignment: .bottomTrailing) {
                LinearGradient(colors: [Color(hex: 0x6E6257), Color(hex: 0xA89A8B)], startPoint: .bottomLeading, endPoint: .topTrailing)
                VStack(spacing: -4) {
                    Ellipse().fill(Color(hex: 0x2E2620)).frame(width: 38, height: 46)
                    Ellipse().fill(Color(hex: 0x2A231E)).frame(width: 116, height: 80)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).offset(y: 24)
                Text("Demo").font(.pawCaptionStrong).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.5))).padding(6)
            }
        } else if let layer = service.preview {
            CameraPreview(layer: layer, mirrored: model.prefs.mirrored).id(ObjectIdentifier(layer)).transition(.opacity)
        } else if service.loading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.card)
        } else if service.authorization != .authorized {
            VStack(spacing: 7) {
                Image(systemName: "web.camera").font(.system(size: 20)).foregroundStyle(Color.dim)
                PillButton(title: service.authorization == .notDetermined ? "Allow Camera" : "Open Settings", kind: .primary) { service.requestAccess() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.card)
        } else {
            Text("No camera").font(.pawDetail).foregroundStyle(Color.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.card)
        }
    }

    private func row(_ camera: CameraInfo) -> some View {
        let selected = model.mirror.selected == camera.id
        return Button {
            model.mirror.select(camera.id)
            model.prefs.cameraID = camera.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: camera.symbol).font(.system(size: 11)).frame(width: 16)
                Text(camera.name).font(.pawControl).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)) }
            }
            .foregroundStyle(selected ? Color.white : Color.dim)
            .padding(.horizontal, 10).frame(height: 25)
            .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(selected ? Color.fillSelected : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Shows a preview layer that already has its running session.
struct CameraPreview: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    let mirrored: Bool

    func makeNSView(context: Context) -> PreviewView { PreviewView(layer) }

    func updateNSView(_ view: PreviewView, context: Context) {
        guard let connection = layer.connection, connection.isVideoMirroringSupported, connection.isVideoMirrored != mirrored else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    final class PreviewView: NSView {
        private let preview: AVCaptureVideoPreviewLayer

        init(_ preview: AVCaptureVideoPreviewLayer) {
            self.preview = preview
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(preview)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds
            CATransaction.commit()
        }
    }
}
