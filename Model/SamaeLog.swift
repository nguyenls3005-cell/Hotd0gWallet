import Foundation

final class SamaeLog {
    static let shared = SamaeLog()
    private let queue = DispatchQueue(label: "samae.log")
    private var lines: [String] = []
    private let maxLines = 500

    func append(_ s: String) {
        queue.async {
            self.lines.append(s)
            if self.lines.count > self.maxLines {
                self.lines.removeFirst(self.lines.count - self.maxLines)
            }
        }
        NSLog("[wallet] %@", s)
    }

    func snapshot() -> [String] {
        queue.sync { lines }
    }
}