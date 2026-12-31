import AppKit

/// Render the in-window example and the live notice with the same glass, typography and insets.
@available(macOS 26, *)
@MainActor enum NoticeCapsule {
  private final class Clip: NSView {
    var measuredSize = NSSize.zero
    override var intrinsicContentSize: NSSize { measuredSize }
  }
  static let height: CGFloat = 58
  private static func heading(_ title: String) -> NSTextField {
    let name = NSTextField(labelWithString: title)
    name.font = .systemFont(ofSize: 14, weight: .semibold)
    name.lineBreakMode = .byTruncatingMiddle
    return name
  }
  private static func availableWidth(_ maxWidth: CGFloat, leading: CGFloat) -> CGFloat {
    max(64, min(420, maxWidth) - leading - 22)
  }
  static func fitsGroup(_ title: String, maxWidth: CGFloat) -> Bool {
    ceil(heading(title).fittingSize.width) <= availableWidth(maxWidth, leading: 22)
  }
  static func make(title: String, detail: String, icon: NSImage?, maxWidth: CGFloat) -> NSView {
    let name = heading(title)
    let permission = NSTextField(labelWithString: detail)
    permission.font = .systemFont(ofSize: 12, weight: .medium)
    permission.lineBreakMode = .byTruncatingMiddle
    permission.alphaValue = 0.73
    let leading: CGFloat = icon == nil ? 22 : 58
    let maxText = availableWidth(maxWidth, leading: leading)
    let width = min(maxText, ceil(max(name.fittingSize.width, permission.fittingSize.width)))
    let rect = NSRect(x: 0, y: 0, width: leading + width + 22, height: Self.height)

    // Keep the system's clear glass and clip just its specular edge. No stroke,
    // divider, accessory button or extra explanation is drawn.
    let rim: CGFloat = 1.5
    let clip = Clip(frame: rect)
    clip.measuredSize = rect.size
    clip.wantsLayer = true
    clip.layer?.cornerRadius = rect.height / 2
    clip.layer?.masksToBounds = true
    let glass = NSGlassEffectView(frame: rect.insetBy(dx: -rim, dy: -rim))
    glass.style = .clear
    glass.appearance = NSAppearance(named: .darkAqua)
    glass.cornerRadius = glass.bounds.height / 2
    glass.tintColor = NSColor(srgbRed: 0.015, green: 0.24, blue: 0.40, alpha: 0.53)
    let content = NSView(frame: glass.bounds)
    if let icon {
      let image = NSImageView(image: icon)
      image.imageScaling = .scaleProportionallyUpOrDown
      image.frame = NSRect(x: 11 + rim, y: 10 + rim, width: 38, height: 38)
      image.setAccessibilityElement(false)
      content.addSubview(image)
    }
    let headingHeight = ceil(name.fittingSize.height)
    let detailHeight = ceil(permission.fittingSize.height)
    let bottom = floor((Self.height - headingHeight - detailHeight - 2) / 2) + rim
    name.frame = NSRect(
      x: leading + rim, y: bottom + detailHeight + 2, width: width, height: headingHeight)
    permission.frame = NSRect(x: leading + rim, y: bottom, width: width, height: detailHeight)
    content.addSubview(name)
    content.addSubview(permission)
    glass.contentView = content
    clip.addSubview(glass)
    return clip
  }
}
