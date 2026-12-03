//
//  MarkdownRenderer.swift
//  ClaudeIsland (VibeNotch Multi-Harness Fork)
//
//  Zero-dependency SwiftUI Markdown renderer (fenced code blocks, headings, lists, inline formatting)
//

import SwiftUI

struct MarkdownText: View {
    let text: String
    let baseColor: Color
    let fontSize: CGFloat

    init(_ text: String, color: Color = .white.opacity(0.9), fontSize: CGFloat = 13) {
        self.text = text
        self.baseColor = color
        self.fontSize = fontSize
    }

    private enum Block {
        case paragraph(String)
        case heading(Int, String)
        case codeBlock(String)
        case bullet(String)
        case quote(String)
        case divider
    }

    private var blocks: [Block] {
        var result: [Block] = []
        let lines = text.components(separatedBy: "\n")
        var inCode = false
        var codeLines: [String] = []
        var paraLines: [String] = []

        func flushPara() {
            let joined = paraLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                result.append(.paragraph(joined))
            }
            paraLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    result.append(.codeBlock(codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    inCode = false
                } else {
                    flushPara()
                    inCode = true
                }
                continue
            }

            if inCode {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushPara()
                continue
            }

            if trimmed == "---" || trimmed == "***" {
                flushPara()
                result.append(.divider)
            } else if trimmed.hasPrefix("### ") {
                flushPara()
                result.append(.heading(3, String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                flushPara()
                result.append(.heading(2, String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                flushPara()
                result.append(.heading(1, String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushPara()
                result.append(.bullet(String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("> ") {
                flushPara()
                result.append(.quote(String(trimmed.dropFirst(2))))
            } else {
                paraLines.append(line)
            }
        }

        if inCode && !codeLines.isEmpty {
            result.append(.codeBlock(codeLines.joined(separator: "\n")))
        }
        flushPara()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let str):
                    inlineText(str)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                case .heading(let level, let str):
                    inlineText(str)
                        .font(.system(size: level == 1 ? fontSize + 2 : (level == 2 ? fontSize + 1 : fontSize), weight: .bold))
                        .foregroundColor(level >= 3 ? baseColor.opacity(0.8) : baseColor)

                case .codeBlock(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: max(11, fontSize - 2), design: .monospaced))
                            .foregroundColor(.white.opacity(0.88))
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(6)

                case .bullet(let str):
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.system(size: fontSize))
                            .foregroundColor(baseColor.opacity(0.6))
                            .frame(width: 10, alignment: .center)
                        inlineText(str)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case .quote(let str):
                    HStack(spacing: 8) {
                        Rectangle()
                            .fill(baseColor.opacity(0.35))
                            .frame(width: 2)
                        inlineText(str)
                            .foregroundColor(baseColor.opacity(0.75))
                            .italic()
                    }
                    .padding(.vertical, 2)

                case .divider:
                    Divider()
                        .background(baseColor.opacity(0.25))
                        .padding(.vertical, 2)
                }
            }
        }
    }

    private func inlineText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
                .font(.system(size: fontSize))
                .foregroundColor(baseColor)
        }
        return Text(raw)
            .font(.system(size: fontSize))
            .foregroundColor(baseColor)
    }
}
