//
//  FileLocationRowView.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import AppKit
import SwiftUI

enum FileRevealHelper {
    static func expandPath(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    static func displayPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    @MainActor
    static func revealInFinder(path: String) {
        let expanded = expandPath(path)
        let fm = FileManager.default
        if fm.fileExists(atPath: expanded) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)])
            return
        }
        // Fallback: open nearest existing parent directory when target file is missing
        var current = URL(fileURLWithPath: expanded).deletingLastPathComponent()
        while current.path.count > 1 {
            if fm.fileExists(atPath: current.path) {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: current.path)
                return
            }
            current = current.deletingLastPathComponent()
        }
    }

    @MainActor
    static func copyToPasteboard(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}

/// Compact row displaying an exact disk path with Reveal-in-Finder and Copy buttons.
struct FileLocationBadgeRow: View {
    let iconName: String
    let roleLabel: String
    let path: String
    var exists: Bool = true

    @State private var didCopy = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(exists ? Color.secondary : Color.red)
                .frame(width: 13)

            Text(roleLabel)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()

            Text(FileRevealHelper.displayPath(path))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(exists ? Color.secondary : Color.red)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)

            if !exists {
                Text(NSLocalizedString("Missing", comment: ""))
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.red.opacity(0.15), in: Capsule())
                    .foregroundStyle(.red)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            Button {
                FileRevealHelper.revealInFinder(path: path)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .medium))
                    Text(NSLocalizedString("Reveal", comment: ""))
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .help(NSLocalizedString("Reveal in Finder", comment: ""))

            Button {
                FileRevealHelper.copyToPasteboard(path)
                didCopy = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    didCopy = false
                }
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(didCopy ? Color.green : Color.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help(NSLocalizedString("Copy file path", comment: ""))
        }
    }
}
