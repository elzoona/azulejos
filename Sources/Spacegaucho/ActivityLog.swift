import SpacegauchoCore
import SwiftUI

@MainActor
final class ActivityLog: ObservableObject {
  struct Entry: Identifiable {
    let id = UUID()
    let isError: Bool
    let line: String
  }

  @Published private(set) var entries: [Entry] = []
  var latestError: String? { entries.first(where: \.isError)?.line }
  var transcript: String { entries.map(\.line).joined(separator: "\n") }

  func record(_ message: String, isError: Bool = false) {
    let time = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
    let line = "\(time)  \(isError ? "ERROR" : "INFO")  \(message)"
    entries.insert(Entry(isError: isError, line: line), at: 0)
    if entries.count > 200 { entries.removeLast() }
  }

  // Never copy arbitrary NSError descriptions, domains or userInfo into the clipboard.
  func failure(_ operation: String, target: String? = nil, _ error: Error) {
    if let error = error as? JournalError {
      return failure("\(operation) · recovery record", target: target, error.underlying)
    }
    let detail: String
    switch error {
    case let error as AccessError: detail = error.description
    case let error as MoveError: detail = error.description
    case let error as RecoveryError: detail = Manager.explain(error)
    case let error as ObservationError: detail = error.description
    default:
      let native = error as NSError
      let domain =
        [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain].contains(native.domain)
        ? native.domain : "Unexpected error of type \(type(of: error))"
      detail = "\(domain) (\(native.code))"
    }
    let subject = target.map { "\(operation) (\($0))" } ?? operation
    record("\(subject) — \(detail)", isError: true)
  }

  @Published var errorsOnly = false
  @Published private(set) var feedback = ""

  func copy(_ text: String, to board: NSPasteboard = .general) {
    board.clearContents()
    feedback = board.setString(text, forType: .string) ? "Copied" : "Copy failed"
  }

  func clear() {
    entries.removeAll()
    feedback = ""
  }
}

struct ActivityWindow: View {
  @ObservedObject var log: ActivityLog

  var body: some View {
    let rows = log.entries.filter { !log.errorsOnly || $0.isError }
    VStack(spacing: 0) {
      HStack {
        Toggle("Errors only", isOn: $log.errorsOnly)
        Spacer()
        Button("Copy latest error") {
          if let line = log.latestError { log.copy(line) }
        }.disabled(log.latestError == nil)
        Button("Copy all") { log.copy(log.transcript) }.disabled(log.entries.isEmpty)
        Button("Clear") {
          log.clear()
        }.disabled(log.entries.isEmpty)
      }.padding()
      Divider()
      List(rows) { row in
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: row.isError ? "exclamationmark.triangle.fill" : "info.circle")
            .foregroundStyle(row.isError ? Color.orange : Color.secondary)
          Text(verbatim: row.line).font(.system(.callout, design: .monospaced))
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button {
            log.copy(row.line)
          } label: {
            Image(systemName: "doc.on.doc")
          }
          .buttonStyle(.borderless).help("Copy entry").accessibilityLabel("Copy entry")
        }.padding(.vertical, 5)
      }.listStyle(.plain)
        .overlay {
          if rows.isEmpty {
            Text(log.errorsOnly ? "No errors" : "No activity yet").foregroundStyle(.secondary)
          }
        }
      Divider()
      HStack {
        Text("\(rows.count) shown · Newest first · In memory only")
        Spacer()
        Text(log.feedback)
      }.font(.caption).foregroundStyle(.secondary).padding(12)
    }.frame(minWidth: 580, minHeight: 280)
  }
}
