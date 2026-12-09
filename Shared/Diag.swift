import Foundation
import os

/// Non-secret diagnostics (counts, versions, short vault id prefix, status). Never logs item contents.
enum Diag {
    static let log = Logger(subsystem: "com.damediaco.vault", category: "diag")
}
