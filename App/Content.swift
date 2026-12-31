import SwiftUI

struct CreatorLink: View {
  let channel: CGImage
  static let target = URL(string: "https://maczhang.com/")!
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false
  var body: some View {
    Link(destination: Self.target) {
      HStack(spacing: 9) {
        HStack(spacing: 4) {
          Text(verbatim: "by").font(.system(size: 13, weight: .regular)).foregroundStyle(
            .white.opacity(0.68))
          Text(verbatim: "MacZhang").font(.system(size: 13.5, weight: .bold)).foregroundStyle(
            .white.opacity(0.97))
        }
        Image(sample: channel)
          .frame(width: 32, height: 32).background(.white).clipShape(Circle())
          .scaleEffect(hovered && !reduceMotion ? 1.045 : 1)
          .shadow(color: .black.opacity(0.23), radius: 2, y: 1)
      }
      .padding(.vertical, 4).padding(.horizontal, 6)
      .background(.white.opacity(hovered ? 0.08 : 0), in: Capsule())
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("访问 MacZhang 的分享中心")
    .onHover { over in
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { hovered = over }
    }
    .accessibilityLabel("by MacZhang，打开 maczhang.com")
    .accessibilityIdentifier("channel")
  }
}

struct ActionStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let tint: Action.Tint
  @State private var hovering = false

  private var colors: [Color] {
    switch tint {
    case .green: return [Color(rgb: 0x21be72), Color(rgb: 0x08a565), Color(rgb: 0x008e54)]
    case .blue: return [Color(rgb: 0x1497ff), Color(rgb: 0x0078ff), Color(rgb: 0x0061f5)]
    case .gray: return [Color(rgb: 0x5f606a), Color(rgb: 0x50515b)]
    }
  }

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(maxWidth: .infinity).frame(height: 52)
      .foregroundStyle(.white.opacity(tint == .gray ? 0.82 : 1))
      .background(
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom),
        in: RoundedRectangle(cornerRadius: 21, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 21, style: .continuous)
          .strokeBorder(
            LinearGradient(
              colors: [.white.opacity(0.48), .white.opacity(0.04), .clear],
              startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
      )
      .shadow(color: .black.opacity(0.17), radius: 7, y: 3)
      .brightness(configuration.isPressed ? -0.085 : (hovering ? 0.045 : 0))
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.986 : 1)
      .contentShape(RoundedRectangle(cornerRadius: 21))
      .onHover { hovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovering)
  }
}

struct MainPane: View {
  @ObservedObject var model: AppModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    let info = model.presentation
    let hidden =
      model.state?.activitiesHidden == true && (model.state?.canRestore == true || model.state?.menu == .hidden)
      && model.supported && !model.failed && !model.blocked
      && (model.state?.journal.saved.session == nil || model.monitoring)
    let confirmed = info.confirmedHidden
    VStack(spacing: 0) {
      DesktopPreview(hidden: hidden)
        .overlay(alignment: .topTrailing) {
          if #available(macOS 26, *), info.showsNoticeControls {
            NoticePreview(
              enabled: Binding(get: { model.showNotices }, set: { model.setNotices($0) }))
          }
        }
      HStack(spacing: 10) {
        Text("干掉烦人的")
          .font(.system(size: 29, weight: .semibold))
          .tracking(0.7).foregroundStyle(.white)
        Image(sample: Artwork.example)
          .frame(width: 65.5, height: 30).clipShape(Capsule())
          .accessibilityHidden(true)
        Spacer()
        Text(info.badge)
          .font(.system(size: 15, weight: .medium))
          .padding(.horizontal, 13).frame(minWidth: 73).frame(height: 29)
          .foregroundStyle(Color(rgb: confirmed ? 0x94ead1 : 0x9ddafb))
          .background(Color(rgb: confirmed ? 0x233d40 : 0x243955), in: Capsule())
          .accessibilityIdentifier("preview-status")
      }
      .frame(height: 38)
      .padding(.leading, 29).padding(.trailing, 25)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("系统与 App 保护覆盖提示，" + info.badge)
      Text("隐藏macOS 27.3新增的系统与App保护覆盖提示")
        .font(.system(size: 17, weight: .regular)).tracking(0.35)
        .foregroundStyle(Color(rgb: 0xc3c3cc))
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 25).padding(.leading, 30).padding(.top, 4)
      Spacer(minLength: 10)
      Button(action: model.primary) {
        HStack(spacing: 9) {
          if info.action == .running {
            ProgressView().controlSize(.small).frame(width: 32)
          } else if !info.symbol.isEmpty {
            Image(systemName: info.symbol).font(.system(size: 22, weight: .medium)).frame(width: 32)
          }
          Text(info.label).font(.system(size: 21, weight: .semibold)).tracking(0.6)
        }
      }
      // A visually muted help button must still react to Return and VoiceOver.
      .buttonStyle(ActionStyle(tint: info.action.tint(canRestore: model.state?.canRestore == true)))
      .disabled(info.action == .running)
      .keyboardShortcut(.defaultAction)
      .accessibilityIdentifier("main-action")
      .help(
        model.supported
          ? "启用后，退出主程序不会停止助手。助手会处理新增实时活动和唤醒后重现的图标。「恢复显示」可停止助手。App 的控制权限不变。"
          : Platform.oldExplanation)
      .padding(.horizontal, 25).padding(.bottom, 25)
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: hidden)
    .padding(.top, 2)
    .frame(width: 594, height: 388)
    .background { GlassBackdrop() }
    .toolbar {
      if let channel = Artwork.channel {
        if #available(macOS 26, *) {
          ToolbarSpacer(.flexible, placement: .primaryAction)
          ToolbarItem(placement: .primaryAction) {
            CreatorLink(channel: channel).padding(.trailing, 10)
          }.sharedBackgroundVisibility(.hidden)
        } else {
          ToolbarItem(placement: .primaryAction) {
            CreatorLink(channel: channel).padding(.trailing, 10)
          }
        }
      }
    }
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .preferredColorScheme(.dark)
  }
}
