// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct LicenseView: View {
  static let windowID = "open-source"
  private enum Document: String, CaseIterable {
    case credits = "CREDITS.txt"
    case license = "LICENSE"
    case notice = "NOTICE"

    var title: String {
      switch self {
      case .credits: return "项目与致谢"
      case .license: return "GPL v3"
      case .notice: return "NoLive 声明"
      }
    }

    var contents: String {
      guard let file = Bundle.main.url(forResource: rawValue, withExtension: nil),
        let text = try? String(contentsOf: file, encoding: .utf8)
      else { return "未找到随附文件 " + rawValue }
      return text
    }
  }
  @State private var document = Document.credits

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
        VStack(alignment: .leading, spacing: 3) {
          Text("ByePill").font(.title2.bold())
          Text("MacZhang  ·  GPL-3.0-only").foregroundStyle(.secondary)
        }
        Spacer()
        Link("NoLive ↗", destination: URL(string: "https://github.com/syscl/NoLive")!)
          .help("访问上游项目")
      }
      Picker("开源文件", selection: $document) {
        ForEach(Document.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .labelsHidden().pickerStyle(.segmented)
      ScrollView {
        Text(verbatim: document.contents)
          .font(document == .credits ? .body : .system(size: 12, design: .monospaced))
          .lineSpacing(4).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(16)
      }
      .id(document)
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
    .padding(22)
    .frame(minWidth: 570, idealWidth: 670, minHeight: 380, idealHeight: 495)
  }
}
