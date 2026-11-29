//
//  LCTweakConcurrency.swift
//  LiveContainerSwiftUI
//
//  Import work (archive unpacking, Mach-O patching, file copies) must not run on
//  the main actor, but its closures are written against plain synchronous code.
//

import Foundation

func lcRunOffMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated, operation: work).value
}
