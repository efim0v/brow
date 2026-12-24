// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import CryptoKit

/// Expands a leading "~" to the current user's home directory; other paths pass through unchanged.
public func expandTilde(_ path: String) -> String {
    (path as NSString).expandingTildeInPath
}

/// Filesystem-safe identity for an account's config dir: first 8 hex of
/// sha256(expanded dir, no trailing slash). Same scheme Claude Code uses to key
/// its Keychain item, so credential lookup and the transcript mirror agree on one
/// identity per account.
public func accountKey(_ configDir: String) -> String {
    var dir = (configDir as NSString).expandingTildeInPath
    if dir.count > 1 && dir.hasSuffix("/") { dir.removeLast() }
    let hex = SHA256.hash(data: Data(dir.utf8)).map { String(format: "%02x", $0) }.joined()
    return String(hex.prefix(8))
}

/// POSIX single-quote shell quoting: wraps in single quotes; an embedded
/// single quote becomes the '\'' sequence (close quote, escaped quote, reopen).
///
/// A text with control characters is written out as `$'…'` instead, which zsh and bash read:
/// the line may be typed into a terminal, and that obeys such a character before the shell sees a
/// quote. ^C and Return in the name of a folder would end the line there and run what follows.
/// Line breaks alone only go on with the open quote, in every shell, and fish has no `$'…'`.
public func shellQuote(_ s: String) -> String {
    guard s.utf8.contains(where: { isControl($0) && $0 != UInt8(ascii: "\n") }) else { return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    var quoted: [UInt8] = []
    for byte in s.utf8 {
        switch byte {
        case UInt8(ascii: "'"), UInt8(ascii: "\\"): quoted += [UInt8(ascii: "\\"), byte]
        case _ where isControl(byte): quoted += Array(String(format: "\\%03o", byte).utf8)
        default: quoted.append(byte)
        }
    }
    return "$'" + String(decoding: quoted, as: UTF8.self) + "'"
}

private func isControl(_ byte: UInt8) -> Bool { byte < 0x20 || byte == 0x7F }

/// The way back from `shellQuote`: the text that is quoted at the start of `line`, in either form.
/// nil when none is, or its quote is never closed.
public func shellUnquote(_ line: some StringProtocol) -> String? {
    let quote = UInt8(ascii: "'"), backslash = UInt8(ascii: "\\"), digits = UInt8(ascii: "0")...UInt8(ascii: "7")
    let escapes = line.utf8.starts(with: "$'".utf8)
    guard escapes || line.utf8.first == quote else { return nil }
    var rest = Array(line.utf8.dropFirst(escapes ? 2 : 1))[...], text: [UInt8] = []
    while let byte = rest.popFirst() {
        switch byte {
        case quote where !escapes && rest.starts(with: "\\''".utf8):
            text.append(quote)
            rest = rest.dropFirst(3)
        case quote:
            return String(decoding: text, as: UTF8.self)
        case backslash where escapes && rest.count >= 3 && rest.prefix(3).allSatisfy(digits.contains):
            text.append(rest.prefix(3).reduce(0) { $0 &* 8 &+ ($1 - digits.lowerBound) })
            rest = rest.dropFirst(3)
        case backslash where escapes:
            if let escaped = rest.popFirst() { text.append(escaped) }
        default:
            text.append(byte)
        }
    }
    return nil
}

extension String {
    /// Without what nobody sees: the characters a terminal obeys, the ones that turn the direction
    /// of writing round, and the ones that only hide something between the letters. For words that
    /// come from an agent and are read by the user, or by another agent. A line break and a tab
    /// stay, and so do a joiner and the two selectors of an emoji's look, where they can mean one.
    public var withoutHidden: String {
        guard unicodeScalars.contains(where: { $0.value > 0x7E || $0.value < 0x20 }) else { return self }
        var seen = UnicodeScalarView()
        // Whether a letter stands before it, or a letter and its selector.
        var (followsLetter, followsSelector) = (false, false)
        for scalar in unicodeScalars {
            let isSelector = (scalar == "\u{FE0E}" || scalar == "\u{FE0F}") && followsLetter
            let isJoiner = (scalar == "\u{200D}" || scalar == "\u{200C}") && (followsLetter || followsSelector)
            let isHidden = scalar.properties.isDefaultIgnorableCodePoint
                || scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t"
            if !isHidden || isSelector || isJoiner { seen.append(scalar) }
            (followsLetter, followsSelector) = (!isHidden, isSelector)
        }
        return String(seen)
    }
}

/// Foundation-canonical form of a path so comparisons survive macOS
/// /var -> /private/var symlinks: git and live processes report realpaths
/// (/private/var/...), resolvingSymlinksInPath() maps both forms to the
/// /var/... spelling.
public func canonicalPath(_ path: String) -> String {
    URL(fileURLWithPath: expandTilde(path)).resolvingSymlinksInPath().path
}

/// `path` with every link on the way followed, as the kernel and Claude Code spell it: `/tmp/x`
/// is `/private/tmp/x`. nil when nothing is there.
public func resolvedPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// `~/.claude` — the one config dir Claude Code treats specially. With
/// `CLAUDE_CONFIG_DIR` UNSET the CLI keeps its login in the Keychain item
/// `Claude Code-credentials`; with the variable SET — even to this very path — it
/// uses the hashed item `Claude Code-credentials-<accountKey>` instead, which is a
/// different, normally empty login. So every command for the default dir must run
/// with the variable absent, never with it pointing at `~/.claude`.
public func isDefaultClaudeDir(_ configDir: String) -> Bool {
    isDefaultClaudeDir(configDir, home: NSHomeDirectory())
}

/// The same, for the home folder `home`: the one a caller's accounts live in.
public func isDefaultClaudeDir(_ configDir: String, home: String) -> Bool {
    var dir = (configDir as NSString).expandingTildeInPath
    if dir.count > 1 && dir.hasSuffix("/") { dir.removeLast() }
    return dir == home + "/.claude"
}

/// The `.claude.json` of `configDir`: the default account keeps it in the home folder, every
/// other one inside its own.
public func claudeJSONPath(configDir: String, home: String = NSHomeDirectory()) -> String {
    (isDefaultClaudeDir(configDir, home: home) ? home : expandTilde(configDir)) + "/.claude.json"
}
