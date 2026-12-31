import ImageIO
import SwiftUI

enum Artwork {
  // One continuous 2× viewport from the supplied Mac composite. Coordinates are
  // source pixels, with the origin in the upper left. No synthesized display rim.
  static let viewport = CGRect(x: 1978, y: 176, width: 1188, height: 454)
  private static let display = image("MacDisplay")
  static let screen = crop(display, viewport)
  // Center the magnified image on the same point as the original. The adjacent
  // menu items stay at their normal size outside the glass.
  static let capsuleCenter = CGPoint(x: 2552.5, y: 277)
  static let loupe = crop(display, CGRect(x: 2499, y: 223, width: 108, height: 108))
  static let example = crop(image("Menu"), CGRect(x: 608, y: 8, width: 97, height: 44))
  // The optional creator badge is supplied only by branded builds.
  static let channel = loadImage("Channel")

  // In the hidden state only the few pixels occupied by the capsule change.
  // The picture, camera perspective, metal, menu icons and time remain stationary.
  static let patch = CGRect(x: 2497, y: 254, width: 112, height: 56)
  static let leftSky = crop(display, CGRect(x: 2484, y: 254, width: 27, height: 56))
  static let rightSky = crop(display, CGRect(x: 2594, y: 254, width: 26, height: 56))
  static let lowerSky = crop(display, CGRect(x: 2497, y: 298, width: 112, height: 22))

  private static func loadImage(_ name: String) -> CGImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return image
  }
  private static func image(_ name: String) -> CGImage {
    guard let image = loadImage(name) else { preconditionFailure("Missing image resource: " + name) }
    return image
  }
  private static func crop(_ source: CGImage, _ rect: CGRect) -> CGImage {
    guard let area = source.cropping(to: rect) else {
      preconditionFailure("Invalid display artwork")
    }
    return area
  }
}
extension Image {
  init(sample: CGImage) {
    self = Image(decorative: sample, scale: 2).resizable().interpolation(.high)
  }
}
extension Color {
  init(rgb: Int) {
    self.init(
      .sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
      blue: Double(rgb & 255) / 255, opacity: 1)
  }
}

struct GlassBackdrop: View {
  var body: some View {
    ZStack {
      Rectangle().fill(.ultraThinMaterial)
      LinearGradient(
        colors: [
          Color(rgb: 0x393145), Color(rgb: 0x212238), Color(rgb: 0x212637), Color(rgb: 0x302b3d),
        ],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ).opacity(0.88)
      RadialGradient(
        colors: [Color(rgb: 0xc57596).opacity(0.12), .clear],
        center: .bottomLeading, startRadius: 0, endRadius: 330)
    }.ignoresSafeArea()
  }
}

struct DesktopPreview: View {
  let hidden: Bool
  private let area = Artwork.viewport
  private let patch = Artwork.patch
  var body: some View {
    Image(sample: Artwork.screen)
      .frame(width: area.width / 2, height: area.height / 2)
      .overlay(alignment: .topLeading) {
        ZStack {
          Image(sample: Artwork.leftSky).scaleEffect(x: -1)
          Image(sample: Artwork.rightSky).scaleEffect(x: -1)
            .mask(
              LinearGradient(
                colors: [.clear, .black], startPoint: UnitPoint(x: 0.11, y: 0.5),
                endPoint: UnitPoint(x: 0.89, y: 0.5)))
          Image(sample: Artwork.lowerSky)
            .scaleEffect(y: -1)
            .blur(radius: 0.55, opaque: true)
            .mask(
              LinearGradient(
                stops: [
                  .init(color: .clear, location: 0.24), .init(color: .black, location: 0.84),
                ], startPoint: .top, endPoint: .bottom))
        }
        .compositingGroup()
        .frame(width: patch.width / 2, height: patch.height / 2)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0), .init(color: .black, location: 0.12),
              .init(color: .black, location: 0.87), .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        )
        .mask(
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0), .init(color: .black, location: 0.06),
              .init(color: .black, location: 0.77), .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        .opacity(hidden ? 1 : 0)
        .offset(x: (patch.minX - area.minX) / 2, y: (patch.minY - area.minY) / 2)
      }
      .compositingGroup()
      .mask(
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .black.opacity(0.09), location: 0.055),
            .init(color: .black.opacity(0.50), location: 0.14),
            .init(color: .black.opacity(0.9), location: 0.23),
            .init(color: .black, location: 0.31),
            .init(color: .black, location: 0.85),
            .init(color: .black.opacity(0.94), location: 0.91),
            .init(color: .black.opacity(0.58), location: 0.96),
            .init(color: .clear, location: 1),
          ], startPoint: .leading, endPoint: .trailing)
      )
      .mask(
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .black.opacity(0.72), location: 0.066),
            .init(color: .black, location: 0.15),
            .init(color: .black, location: 0.46),
            .init(color: .black.opacity(0.93), location: 0.56),
            .init(color: .black.opacity(0.56), location: 0.72),
            .init(color: .black.opacity(0.13), location: 0.90),
            .init(color: .clear, location: 1),
          ], startPoint: .top, endPoint: .bottom)
      )
      .overlay(alignment: .topLeading) {
        if !hidden {
          CapsuleLoupe()
            .position(
              x: (Artwork.capsuleCenter.x - area.minX) / 2,
              y: (Artwork.capsuleCenter.y - area.minY) / 2
            )
            .transition(
              .opacity.combined(with: .scale(scale: 0.86, anchor: UnitPoint(x: 0.485, y: 0.222))))
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(hidden ? "效果预览，实时活动已隐藏" : "效果预览，菜单栏正在显示提示")
  }
}

// The loupe belongs to the in-app illustration only, never to the actual menu bar.
private struct CapsuleLoupe: View {
  var body: some View {
    ZStack {
      Image(sample: Artwork.loupe)
        .frame(width: 108, height: 108)
        .clipShape(Circle())
      Circle().fill(
        RadialGradient(
          stops: [
            .init(color: .clear, location: 0.76),
            .init(color: .black.opacity(0.08), location: 0.88),
            .init(color: .white.opacity(0.12), location: 0.96),
            .init(color: .white.opacity(0.24), location: 1),
          ], center: .center, startRadius: 0, endRadius: 54))
      Circle().strokeBorder(
        LinearGradient(
          stops: [
            .init(color: .white.opacity(0.95), location: 0),
            .init(color: .white.opacity(0.48), location: 0.23),
            .init(color: .white.opacity(0.18), location: 0.56),
            .init(color: .white.opacity(0.64), location: 1),
          ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.4)
      Circle().inset(by: 2.2)
        .strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.33), .clear, .black.opacity(0.22)],
            startPoint: .top, endPoint: .bottom), lineWidth: 0.65)
    }
    .frame(width: 108, height: 108)
    .compositingGroup()
    .shadow(color: .black.opacity(0.26), radius: 8, y: 5)
    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

// A static illustration inside the display photograph. Never show actual client
// history here or launch the background helper just to preview a preference.
@available(macOS 26, *)
private struct ExampleNotice: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView {
    NoticeCapsule.make(
      title: "示例 App", detail: "正在访问键盘和鼠标", icon: NSApp.applicationIconImage, maxWidth: 220)
  }
  func updateNSView(_ view: NSView, context: Context) {}
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
    nsView.intrinsicContentSize
  }
}

@available(macOS 26, *)
struct NoticePreview: View {
  @Binding var enabled: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    VStack(alignment: .trailing, spacing: 9) {
      ZStack(alignment: .topTrailing) {
        if enabled {
          ExampleNotice()
            .scaleEffect(0.87, anchor: .topTrailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
      }
      .frame(width: 195, height: 51, alignment: .topTrailing)
      HStack(spacing: 7) {
        Image(systemName: enabled ? "bell.fill" : "bell.slash.fill")
          .font(.system(size: 12, weight: .medium)).frame(width: 15)
          .foregroundStyle(enabled ? Color.white : .white.opacity(0.7))
          .accessibilityHidden(true)
        Text("3 秒提示")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.white.opacity(0.94))
          .accessibilityHidden(true)
        Toggle("3 秒提示", isOn: $enabled)
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.small)
          .tint(.green)
          .accessibilityLabel("新增 App 的 3 秒权限提示")
          .accessibilityIdentifier("notice-toggle")
      }
      .padding(.leading, 12).padding(.trailing, 9).frame(height: 31)
      .background(.black.opacity(0.24), in: Capsule())
      .help("持续隐藏时，新增 App 触发实时活动后显示 3 秒提示。此开关不影响后台处理。")
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: enabled)
    .padding(.top, 77).padding(.trailing, 62)
  }
}
