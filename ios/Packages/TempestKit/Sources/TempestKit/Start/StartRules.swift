import Foundation

/// What the daemon allows in each field (tempest3 `docs/companion-api.md`,
/// "What a phone cannot say"), so that a bad one is caught while it is
/// typed. The daemon checks again, and its answer is the one that counts.
///
/// Each gives what is wrong, for people, or nil.
public enum StartRules {
    /// The most a request's body may be.
    public static let mostBytes = 16 * 1024

    public static func name(_ name: String) -> String? {
        if name.hasPrefix("-") { return "A name can't start with -." }
        if name.contains(where: \.isWhitespace) {
            return "A name has no spaces. Use - between words."
        }
        guard
            name.unicodeScalars.allSatisfy({
                isAlphanumeric($0) || "-_".unicodeScalars.contains($0)
            })
        else { return "A name is letters, digits, - and _ only." }
        return name.unicodeScalars.count > 100 ? "A name is at most 100 letters." : nil
    }

    public static func title(_ title: String) -> String? {
        if title.drop(while: \.isWhitespace).hasPrefix("-") { return "A title can't start with -." }
        let unseen: (Unicode.Scalar) -> Bool = {
            $0.properties.generalCategory == .control || (0x200e...0x200f).contains($0.value)
                || (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }
        if title.unicodeScalars.contains(where: unseen) { return "A title is one line of text." }
        return title.unicodeScalars.count > 80 ? "A title is at most 80 letters." : nil
    }

    public static func branch(_ name: String) -> String? {
        if name.contains(where: \.isWhitespace) { return "A branch's name has no spaces." }
        if name.hasPrefix("-") { return "A branch's name can't start with -." }
        if name.hasPrefix("refs/") { return "Leave out refs/: only the branch's own name." }
        if name == "HEAD" || name == "@" { return "That isn't a branch's name." }
        if name.unicodeScalars.count > 200 { return "A branch's name is at most 200 letters." }
        if let odd = name.unicodeScalars.first(where: {
            !isAlphanumeric($0) && !"-_./+@#=,%".unicodeScalars.contains($0)
        }) {
            return "A branch's name can't have \(odd) in it."
        }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.contains(".."), !name.hasSuffix("."),
            parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock") })
        else { return "That isn't a name git takes for a branch." }
        return nil
    }

    public static func model(_ model: String) -> String? {
        let plain: (Unicode.Scalar) -> Bool = {
            $0.isASCII && (isAlphanumeric($0) || "._:/@+-[]".unicodeScalars.contains($0))
        }
        guard let first = model.unicodeScalars.first, first.isASCII, isAlphanumeric(first),
            model.unicodeScalars.allSatisfy(plain), !model.contains("..")
        else { return "That isn't a model's name." }
        return model.utf8.count > 100 ? "A model's name is at most 100 letters." : nil
    }

    /// Whether an agent would run a line of `prompt` in a shell, which the
    /// Mac refuses unless it allows the phone to type into shells.
    public static func runsInShell(_ prompt: String) -> Bool {
        prompt.split(whereSeparator: \.isNewline).contains { line in
            line.first { !$0.isWhitespace }.map { "!！".contains($0) } ?? false
        }
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    // MARK: A name to suggest

    /// What says nothing about the work.
    private static let filler: Set<String> = [
        "a", "an", "the", "please", "can", "could", "would", "you", "we", "i", "id", "like",
        "want", "need", "to", "hey", "hi", "hello", "ok", "okay", "so", "lets", "let", "us", "me",
        "and", "then", "now", "just", "of", "this", "that", "my", "our", "some",
    ]

    /// A worktree's name from what it is for: a title, or the prompt's
    /// first words. `taken` are the names the repository has already, in
    /// lower case: the Mac's disk may not tell upper case from lower.
    public static func suggestedName(for text: String, taken: Set<String>) -> String {
        let plain =
            (text.applyingTransform(.toLatin, reverse: false) ?? text)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { !"'’".contains($0) }
        var words: [String] = []
        for word in plain.split(whereSeparator: { !$0.isASCII || !($0.isLetter || $0.isNumber) }) {
            guard !filler.contains(String(word)) else { continue }
            guard words.count < 4, (words + [String(word)]).joined(separator: "-").count <= 32
            else {
                break
            }
            words.append(String(word))
        }
        let name = words.isEmpty ? "new-work" : words.joined(separator: "-")
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name)-\($0)" }.first { !taken.contains($0) } ?? name
    }
}
