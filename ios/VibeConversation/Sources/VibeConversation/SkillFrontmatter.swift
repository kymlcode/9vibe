import Foundation

/// The name and description at the top of a `SKILL.md`.
public enum SkillFrontmatter {
    /// Parses top-level YAML frontmatter (`name`, `description`, including `|` / `>` multiline scalars) without letting
    /// indented nested keys (e.g. `inputs: - name: ...`) overwrite skill metadata.
    public static func parse(_ raw: String, fallbackName: String) -> (name: String, description: String) {
        let content = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var name = fallbackName
        var desc = ""
        var bodyStartIndex = 0
        let lines = content.components(separatedBy: "\n")

        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var closingIndex: Int?
            for i in 1..<lines.count where ["---", "..."].contains(lines[i].trimmingCharacters(in: .whitespaces)) {
                closingIndex = i
                break
            }
            if let endIdx = closingIndex {
                bodyStartIndex = endIdx + 1
                var i = 1
                while i < endIdx {
                    let line = lines[i]
                    let isTopLevel = !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("\t")
                    if isTopLevel {
                        if let value = parseTopLevelScalar(lines: lines, index: &i, endIdx: endIdx, key: "name") {
                            if !value.isEmpty { name = value }
                            continue
                        }
                        if let value = parseTopLevelScalar(lines: lines, index: &i, endIdx: endIdx, key: "description") {
                            if !value.isEmpty { desc = value }
                            continue
                        }
                    }
                    i += 1
                }
            }
        }

        if desc.isEmpty {
            let bodyLines = lines.dropFirst(bodyStartIndex)
            var paragraph: [String] = []
            for rawLine in bodyLines {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    if !paragraph.isEmpty { break }
                    continue
                }
                if trimmed.hasPrefix("#") || trimmed.hasPrefix("```") {
                    if !paragraph.isEmpty { break }
                    continue
                }
                paragraph.append(trimmed)
                if paragraph.joined(separator: " ").count >= 240 { break }
            }
            desc = paragraph.joined(separator: " ")
        }

        return (name, desc)
    }

    private static func parseTopLevelScalar(lines: [String], index: inout Int, endIdx: Int, key: String) -> String? {
        let line = lines[index]
        guard line.lowercased().hasPrefix("\(key):") else { return nil }
        let afterColon = String(line.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
        index += 1

        if afterColon.isEmpty || afterColon == "|" || afterColon == "|-" || afterColon == "|+" ||
           afterColon == ">" || afterColon == ">-" || afterColon == ">+" {
            var collected: [String] = []
            while index < endIdx {
                let next = lines[index]
                if next.trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                    continue
                }
                if !next.hasPrefix(" ") && !next.hasPrefix("\t") { break }
                collected.append(next.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            return collected.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var parts = [afterColon]
        while index < endIdx {
            let next = lines[index]
            if next.trimmingCharacters(in: .whitespaces).isEmpty { break }
            if !next.hasPrefix(" ") && !next.hasPrefix("\t") { break }
            parts.append(next.trimmingCharacters(in: .whitespaces))
            index += 1
        }
        return unquoteYAML(parts.joined(separator: " "))
    }

    private static func unquoteYAML(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2 && ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }
}
