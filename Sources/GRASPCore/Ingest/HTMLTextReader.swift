import Foundation

/// Turns an HTML page into plain lines for the rest of the import: headings,
/// paragraphs and list items each on a line of their own, list items marked
/// with a bullet, table cells side by side. A saved web page of a study
/// guide then reads like the PDF of the same guide. No scripts are run and
/// nothing is fetched.
public enum HTMLTextReader {
    /// `html` as plain text, or nil when it has no readable text.
    public static func text(from html: String) -> String? {
        var s = html
        // Whole elements that are never document text.
        for pattern in [
            "<!--.*?-->", "<head\\b.*?</head>", "<script\\b.*?</script>", "<style\\b.*?</style>",
            "<noscript\\b.*?</noscript>", "<svg\\b.*?</svg>", "<math\\b.*?</math>",
            // A reading tool's own toolbar and credit line, as in a Beeline copy.
            "<header\\b[^>]*data-beeline-skip[^>]*>.*?</header>",
            "<footer\\b[^>]*>\\s*<a\\b[^>]*>\\s*<span\\b[^>]*beeline-logo.*?</footer>",
        ] {
            // (?s): a dot also matches a line break, so a block spanning lines goes whole.
            s = s.replacingOccurrences(of: "(?s)" + pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = tablesAsRows(s)
        // List items become bullets; the other block ends become line breaks.
        s = s.replacingOccurrences(of: "<li\\b[^>]*>", with: "\n• ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</t[dh]\\s*>", with: "  ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(
            of: "<br\\s*/?>|</?(p|div|h[1-6]|ul|ol|li|tr|table|thead|tbody|section|article|header|footer|nav|main|details|summary|blockquote|pre|dl|dt|dd|figure|figcaption)\\b[^>]*>",
            with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = decodeEntities(s)

        let lines = s.components(separatedBy: .newlines).map { line -> String in
            line.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && $0 != "•" }
        let result = lines.joined(separator: "\n")
        return result.isEmpty ? nil : result
    }

    /// Each table row as one line, `| cell | cell |`, so a worked example
    /// that says "use the cottage table" can carry the table with it rather
    /// than a run of cells with nothing between them.
    static func tablesAsRows(_ html: String) -> String {
        guard let table = try? NSRegularExpression(pattern: "(?s)<table\\b.*?</table\\s*>", options: .caseInsensitive),
              let row = try? NSRegularExpression(pattern: "(?s)<tr\\b.*?</tr\\s*>", options: .caseInsensitive),
              let cell = try? NSRegularExpression(pattern: "(?s)<t[dh]\\b[^>]*>(.*?)</t[dh]\\s*>", options: .caseInsensitive)
        else { return html }
        let ns = html as NSString
        var out = "", last = 0
        for match in table.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let body = ns.substring(with: match.range)
            let bodyNS = body as NSString
            var rows: [String] = []
            for r in row.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                let rowText = bodyNS.substring(with: r.range)
                let rowNS = rowText as NSString
                let cells = cell.matches(in: rowText, range: NSRange(location: 0, length: rowNS.length)).map { c -> String in
                    let inner = rowNS.substring(with: c.range(at: 1))
                        .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                    return decodeEntities(inner)
                        .replacingOccurrences(of: "[\\s\\u{00A0}]+", with: " ", options: .regularExpression)
                        .replacingOccurrences(of: "|", with: "/")
                        .trimmingCharacters(in: .whitespaces)
                }
                if !cells.isEmpty {
                    rows.append("| " + cells.joined(separator: " | ") + " |")
                    // A divider under the header, as markdown has, so two
                    // tables in a row stay two tables.
                    if rows.count == 1 { rows.append("|" + String(repeating: " --- |", count: cells.count)) }
                }
            }
            out += "\n" + rows.joined(separator: "\n") + "\n"
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    static func decodeEntities(_ text: String) -> String {
        var s = text
        let named: [String: String] = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'",
            "&#39;": "'", "&ndash;": "–", "&mdash;": "—", "&hellip;": "…", "&middot;": "·",
            "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“", "&times;": "×", "&minus;": "−",
        ]
        for (entity, value) in named where entity != "&amp;" { s = s.replacingOccurrences(of: entity, with: value) }
        // Numeric references: &#8212; and &#x2014;.
        if let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
            let ns = s as NSString
            var out = "", last = 0
            for match in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let code = ns.substring(with: match.range(at: 1))
                let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
                if let value, let scalar = Unicode.Scalar(value) { out.unicodeScalars.append(scalar) }
                last = match.range.location + match.range.length
            }
            s = out + ns.substring(from: last)
        }
        return s.replacingOccurrences(of: "&amp;", with: "&")
    }
}
