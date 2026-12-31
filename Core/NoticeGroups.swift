// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A group belongs to one update. Never restart another group's three-second
/// lifetime or attribute one app's access to an app with different evidence.
struct NoticeGroup: Equatable {
  let detail: String
  var clients: [Client]
  var title: String { clients.map(\.name).joined(separator: "、") }

  static func make(
    _ clients: [Client], visible: Set<String>, fits: (String) -> Bool = { _ in true },
    subtitle: (Client) -> String
  ) -> [Self] {
    var seen = visible
    var indices = [String: Int]()
    var result = [Self]()
    for client in clients where seen.insert(client.id).inserted {
      let text = subtitle(client)
      if let index = indices[text], fits(result[index].title + "、" + client.name) {
        result[index].clients.append(client)
      } else {
        indices[text] = result.count
        result.append(Self(detail: text, clients: [client]))
      }
    }
    return result
  }
}
