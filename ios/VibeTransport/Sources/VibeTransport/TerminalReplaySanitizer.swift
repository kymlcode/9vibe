import Foundation

/// Sanitizes replayed terminal scrollback (modeled on T3 Code `terminal/Manager.ts`):
/// 1. Strips `CSI 3 J` (`ESC[3J`, erase scrollback) embedded inside historical redraw frames so earlier
///    conversation lines survive in SwiftTerm's scrollback buffer.
/// 2. Strips terminal query/reply escape sequences (`DSR`, `CPR`, `DA1/DA2`, `DECRQM/DECRPM`, `XTVERSION`,
///    Kitty `?u`, `DCS DECRQSS/XTGETTCAP`, `OSC 10/11/12` and `OSC 4` color queries) so SwiftTerm never
///    echoes stale replies into the live PTY.
/// 3. Closes any unterminated DEC 2026 synchronized-output block (`ESC[?2026h` without `ESC[?2026l`)
///    so SwiftTerm never freezes scrolling or rendering after a replay.
public enum TerminalReplaySanitizer: Sendable {
    public static func sanitize(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let bytes = [UInt8](data)
        let n = bytes.count
        var out: [UInt8] = []
        out.reserveCapacity(n + 8)
        var i = 0
        var syncOutputOpen = false
        var modified = false

        while i < n {
            if bytes[i] != 0x1B {
                out.append(bytes[i])
                i += 1
                continue
            }
            if i + 1 >= n {
                out.append(bytes[i])
                break
            }
            let next = bytes[i + 1]

            // CSI: ESC [ ... final (0x40...0x7E)
            if next == 0x5B {
                var j = i + 2
                while j < n {
                    let b = bytes[j]
                    if (b >= 0x40 && b <= 0x7E) || b == 0x18 || b == 0x1A || b == 0x1B {
                        break
                    }
                    j += 1
                }
                if j < n && bytes[j] >= 0x40 && bytes[j] <= 0x7E {
                    let body = bytes[(i + 2)..<j]
                    let finalByte = bytes[j]
                    if isDec2026(body) {
                        if finalByte == 0x68 { syncOutputOpen = true }       // 'h'
                        else if finalByte == 0x6C { syncOutputOpen = false } // 'l'
                    }
                    if shouldStripCSI(body: body, finalByte: finalByte) {
                        modified = true
                        i = j + 1
                        continue
                    }
                    out.append(contentsOf: bytes[i...j])
                    i = j + 1
                    continue
                }
                out.append(bytes[i])
                out.append(next)
                i += 2
                continue
            }

            // OSC: ESC ] ... (BEL | ST)
            if next == 0x5D {
                var j = i + 2
                var end = -1
                var contentEnd = -1
                while j < n {
                    let b = bytes[j]
                    if b == 0x07 || b == 0x18 || b == 0x1A {
                        contentEnd = j
                        end = j + 1
                        break
                    }
                    if b == 0x1B {
                        if j + 1 < n && bytes[j + 1] == 0x5C {
                            contentEnd = j
                            end = j + 2
                            break
                        }
                        contentEnd = j
                        end = j
                        break
                    }
                    j += 1
                }
                if end != -1 {
                    let content = String(decoding: bytes[(i + 2)..<contentEnd], as: UTF8.self)
                    if shouldStripOSC(content) {
                        modified = true
                        i = end
                        continue
                    }
                    out.append(contentsOf: bytes[i..<end])
                    i = end
                    continue
                }
                out.append(bytes[i])
                out.append(next)
                i += 2
                continue
            }

            // DCS: ESC P ... ST
            if next == 0x50 {
                var j = i + 2
                var end = -1
                var contentEnd = -1
                while j < n {
                    let b = bytes[j]
                    if b == 0x18 || b == 0x1A {
                        contentEnd = j
                        end = j + 1
                        break
                    }
                    if b == 0x1B {
                        if j + 1 < n && bytes[j + 1] == 0x5C {
                            contentEnd = j
                            end = j + 2
                            break
                        }
                        contentEnd = j
                        end = j
                        break
                    }
                    j += 1
                }
                if end != -1 {
                    let content = String(decoding: bytes[(i + 2)..<contentEnd], as: UTF8.self)
                    if shouldStripDCS(content) {
                        modified = true
                        i = end
                        continue
                    }
                    out.append(contentsOf: bytes[i..<end])
                    i = end
                    continue
                }
                out.append(bytes[i])
                out.append(next)
                i += 2
                continue
            }

            out.append(bytes[i])
            out.append(next)
            i += 2
        }

        if syncOutputOpen {
            out.append(contentsOf: [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x6C])
            modified = true
        }
        return modified ? Data(out) : data
    }

    private static func isDec2026(_ body: ArraySlice<UInt8>) -> Bool {
        guard body.count == 5 else { return false }
        let idx = body.startIndex
        return body[idx] == 0x3F       // '?'
            && body[idx + 1] == 0x32   // '2'
            && body[idx + 2] == 0x30   // '0'
            && body[idx + 3] == 0x32   // '2'
            && body[idx + 4] == 0x36   // '6'
    }

    private static func shouldStripCSI(body: ArraySlice<UInt8>, finalByte: UInt8) -> Bool {
        // CSI 3 J (erase scrollback)
        if finalByte == 0x4A && body.count == 1 && body[body.startIndex] == 0x33 {
            return true
        }
        // DSR ('n')
        if finalByte == 0x6E { return true }
        // CPR ('R') with only digits / ';' / '?'
        if finalByte == 0x52 {
            return body.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3B || $0 == 0x3F }
        }
        // DA1 / DA2 ('c') with only '>' / '=' / digits / ';' / '?'
        if finalByte == 0x63 {
            return body.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3B || $0 == 0x3F || $0 == 0x3E || $0 == 0x3D }
        }
        // DECRQM / DECRPM ('$p', '$y')
        if (finalByte == 0x70 || finalByte == 0x79), let last = body.last, last == 0x24 {
            return body.dropLast().allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3B || $0 == 0x3F }
        }
        // XTVERSION ('>q')
        if finalByte == 0x71, let first = body.first, first == 0x3E {
            return body.dropFirst().allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3B }
        }
        // Kitty keyboard query/reply ('?u')
        if finalByte == 0x75, let first = body.first, first == 0x3F {
            return true
        }
        return false
    }

    private static func shouldStripDCS(_ content: String) -> Bool {
        // DECRQSS / XTGETTCAP (`$q`, `$r`, `+q`, `+r`, `0$r`, `1$r`)
        let bytes = Array(content.utf8)
        guard !bytes.isEmpty else { return false }
        var idx = 0
        if bytes[idx] == 0x30 || bytes[idx] == 0x31 { idx += 1 }
        guard idx + 1 < bytes.count else { return false }
        let mid = bytes[idx]
        let kind = bytes[idx + 1]
        return (mid == 0x24 || mid == 0x2B) && (kind == 0x71 || kind == 0x72)
    }

    private static func shouldStripOSC(_ content: String) -> Bool {
        // OSC 4;...;? palette queries
        if content.contains("?") {
            let trimmed = content.trimmingCharacters(in: .controlCharacters)
            if trimmed.hasPrefix("4;") {
                let fields = trimmed.split(separator: ";", omittingEmptySubsequences: true)
                if fields.count >= 3 && fields[0] == "4" {
                    var allQuery = true
                    for idx in stride(from: 2, to: fields.count, by: 2) {
                        if fields[idx] != "?" { allQuery = false; break }
                    }
                    if allQuery { return true }
                }
            }
        }
        // OSC 10/11/12;? or full 16-bit rgb:rrrr/gggg/bbbb color query replies
        for prefix in ["10;", "11;", "12;"] {
            if content.hasPrefix(prefix) {
                let rest = content.dropFirst(prefix.count)
                if rest.hasPrefix("?") { return true }
                if rest.lowercased().hasPrefix("rgb:") {
                    let parts = rest.dropFirst(4).split(separator: "/")
                    if parts.count == 3 && parts.allSatisfy({ $0.count == 4 && $0.allSatisfy(\.isHexDigit) }) {
                        return true
                    }
                }
            }
        }
        return false
    }
}
