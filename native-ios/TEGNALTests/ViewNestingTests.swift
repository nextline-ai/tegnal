import XCTest

/// Guards against a crash that only an iPhone shows. Every SwiftUI modifier wraps the type of the
/// view before it, so a long chain, or a view inside a container that carries its own long chain,
/// makes a deeply nested type; building that type at runtime recursed past the device's 1 MB main
/// thread stack (`swift::SubstGenericParametersFromMetadata`) in the image viewer and the comics
/// reader. The simulator's stack is far larger, so no other test notices.
///
/// This reads the app's sources and estimates each chain's depth: the modifier calls in a run at one
/// indentation, plus the runs of the views around it. `.typeErased()` (an `AnyView`) ends a run.
/// The two views that crashed scored 54 and 60; the limit keeps every view well below that.
final class ViewNestingTests: XCTestCase {
    static let limit = 24

    func testNoViewNestsModifiersDeeplyEnoughToOverflowTheDeviceStack() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("TEGNAL")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100, "The sources are readable from the test")
        var deep: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("import SwiftUI") else { continue }
            for finding in ViewNesting.scores(text) where finding.score > Self.limit {
                deep.append("\(file.lastPathComponent):\(finding.line) scores \(finding.score)")
            }
        }
        XCTAssertTrue(deep.isEmpty, "Cut these chains with .typeErased() or move parts into their own view:\n" + deep.joined(separator: "\n"))
    }

    func testTheEstimateSeesNestingAndErasure() {
        let chain = (0..<30).map { "    .padding(\($0))" }.joined(separator: "\n")
        XCTAssertEqual(ViewNesting.scores("Text(\"a\")\n" + chain).map(\.score).max(), 30)
        let nested = "VStack {\n    Text(\"a\")\n" + (0..<10).map { _ in "        .padding().bold()" }.joined(separator: "\n") + "\n}\n" + (0..<15).map { _ in ".padding()" }.joined(separator: "\n")
        XCTAssertEqual(ViewNesting.scores(nested).map(\.score).max(), 35, "A container's chain adds to what is inside it")
        let erased = "Text(\"a\")\n" + (0..<15).map { _ in "    .padding()" }.joined(separator: "\n") + "\n    .typeErased()\n" + (0..<15).map { _ in "    .padding()" }.joined(separator: "\n")
        XCTAssertEqual(ViewNesting.scores(erased).map(\.score).max(), 15)
    }
}

/// The estimate, kept with the test: runs of modifier lines at one indentation, each scored with
/// the runs enclosing it (a run whose lines hold it, or the run after its container closes).
enum ViewNesting {
    struct Run { let start: Int; let end: Int; let indent: Int; let calls: Int }

    static func scores(_ text: String) -> [(line: Int, score: Int)] {
        let lines = text.components(separatedBy: "\n")
        let indents: [Int?] = lines.map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed.hasPrefix("//") ? nil : line.prefix { $0 == " " }.count
        }
        let runs = self.runs(lines, indents: indents)
        return runs.map { run in
            var score = run.calls
            for other in runs where other.indent < run.indent {
                if other.start <= run.start && run.start <= other.end { score += other.calls; continue }
                guard other.start > run.end else { continue }
                let between = (run.end + 1)..<other.start
                let sameBlock = between.allSatisfy { indents[$0].map { $0 >= other.indent } ?? true }
                let erased = between.contains { indents[$0] == other.indent && lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix(".typeErased()") }
                if sameBlock && !erased { score += other.calls }
            }
            return (run.start + 1, score)
        }
    }

    private static func runs(_ lines: [String], indents: [Int?]) -> [Run] {
        var runs: [Run] = []
        var open: [Int: (start: Int, calls: Int)] = [:]
        for (index, line) in lines.enumerated() {
            guard let indent = indents[index] else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isModifier = trimmed.hasPrefix(".") && trimmed.dropFirst().first.map { $0.isLetter || $0 == "_" } == true
            for (level, value) in open where level > indent || (level == indent && !isModifier) {
                runs.append(Run(start: value.start, end: index - 1, indent: level, calls: value.calls)); open[level] = nil
            }
            guard isModifier else { continue }
            if trimmed.hasPrefix(".typeErased()") {
                if let value = open.removeValue(forKey: indent) { runs.append(Run(start: value.start, end: index - 1, indent: indent, calls: value.calls)) }
                continue
            }
            let value = open[indent] ?? (index, 0)
            open[indent] = (value.start, value.calls + 1 + calls(String(trimmed.dropFirst())))
        }
        for (level, value) in open { runs.append(Run(start: value.start, end: lines.count - 1, indent: level, calls: value.calls)) }
        return runs
    }

    /// Further modifier calls on one line, outside brackets and strings.
    static func calls(_ text: String) -> Int {
        let characters = Array(text)
        var depth = 0, count = 0, inString = false
        for (index, character) in characters.enumerated() {
            if character == "\"" && (index == 0 || characters[index - 1] != "\\") { inString.toggle(); continue }
            guard !inString else { continue }
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            case "." where depth <= 0 && (index == 0 || !(characters[index - 1].isLetter || characters[index - 1].isNumber)):
                let name = characters[(index + 1)...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                let after = characters[(index + 1 + name.count)...].drop { $0 == " " }.first
                if !name.isEmpty, String(name) != "typeErased", after == "(" || after == "{" { count += 1 }
            default: break
            }
        }
        return count
    }
}
