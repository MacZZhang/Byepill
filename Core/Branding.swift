import Foundation

enum Branding {
  static var displayName: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "ByePill"
  }
}
