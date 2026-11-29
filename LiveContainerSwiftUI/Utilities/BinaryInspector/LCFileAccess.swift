//
//  LCFileAccess.swift
//  LiveContainerSwiftUI
//
//  The binary inspector helpers are written against a richer file-explorer
//  service; only its security-scope wrapper is needed here.
//

import Foundation

enum LCFileAccessError: LocalizedError {
    case securityScopeDenied

    var errorDescription: String? {
        switch self {
        case .securityScopeDenied:
            return "Access to the selected folder was denied. Re-select it and try again."
        }
    }
}

enum LCFileAccess {
    /// Runs `body` while holding security-scoped access on `rootURL` when needed.
    static func withSecurityScope<T>(
        rootURL: URL,
        needsSecurityScope: Bool,
        _ body: () throws -> T
    ) throws -> T {
        guard needsSecurityScope else {
            return try body()
        }
        guard rootURL.startAccessingSecurityScopedResource() else {
            throw LCFileAccessError.securityScopeDenied
        }
        defer { rootURL.stopAccessingSecurityScopedResource() }
        return try body()
    }
}
