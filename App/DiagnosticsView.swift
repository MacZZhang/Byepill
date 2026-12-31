// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

struct DiagnosticsView: View {
  static let windowID = "diagnostics"
  let capture: () -> DiagnosticSnapshot
  @State private var report: DiagnosticSnapshot?
  @State private var copyStatus: Bool?

  var body: some View {
    VStack(spacing: 0) {
      if let report {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
              Image(nsImage: NSApp.applicationIconImage).resizable()
                .frame(width: 48, height: 48).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "ByePill " + report.version).font(.headline)
                Text(verbatim: report.system).foregroundStyle(.secondary)
              }
              Spacer()
              Button("更新快照", systemImage: "arrow.clockwise", action: update)
                .help("读取运行信息和主程序已有的检查结果，不重新申请权限")
            }
            section("运行信息", fields: report.runtime)
            section("设置与实测", fields: report.settings)
            HStack {
              Text(verbatim: "快照时间 · " + DiagnosticSnapshot.time(report.captured))
              Spacer()
              Text("仅汇总已有检查结果")
            }
            .font(.callout).foregroundStyle(.secondary)
          }
          .padding(20)
          .textSelection(.enabled)
        }
        Divider()
        HStack(spacing: 10) {
          Label("摘要不含 App 名单或路径，仅复制到本机。", systemImage: "lock")
            .font(.callout).foregroundStyle(.secondary)
          Spacer()
          Button {
            let pasteboard = NSPasteboard.general
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            copyStatus = pasteboard.setString(report.summary, forType: .string)
          } label: {
            switch copyStatus {
            case true: Label("已复制", systemImage: "checkmark")
            case false: Label("复制失败，重试", systemImage: "exclamationmark.circle")
            case nil: Label("复制摘要", systemImage: "doc.on.doc")
            }
          }
          .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
      }
    }
    .frame(minWidth: 490, idealWidth: 538, minHeight: 420, idealHeight: 590)
    .onAppear(perform: update)
  }

  private func section(_ title: String, fields: [DiagnosticSnapshot.Field]) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
      GroupBox {
        VStack(spacing: 10) {
          ForEach(fields, id: \.title) { field in
            HStack(alignment: .firstTextBaseline, spacing: 5) {
              Text(verbatim: field.title).foregroundStyle(.secondary).fixedSize()
              Spacer(minLength: 8)
              if field.attention {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange).accessibilityLabel("需留意")
              }
              Text(verbatim: field.value).monospacedDigit().multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
          }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
      }
    }
  }

  private func update() {
    report = capture()
    copyStatus = nil
  }
}
