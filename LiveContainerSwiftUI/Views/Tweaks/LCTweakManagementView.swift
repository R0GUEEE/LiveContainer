//
//  LCTweakManagementView.swift
//  LiveContainerSwiftUI
//
//  Fork-only tweak management workflow. Keep this separate from the upstream
//  LCTweakFolderView so upstream tweak-screen changes remain easy to merge.

import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UIKit

private extension Notification.Name {
    static let lcTweakManagementDidChange = Notification.Name("LC.TweakManagementDidChange")
}

private enum LCTweakTransferOperation: Sendable {
    case copy
    case move
}

private struct LCTweakTransferRequest: Identifiable, Sendable {
    let id = UUID()
    let sourceURL: URL
    let operation: LCTweakTransferOperation
}

private struct LCTweakInspectTarget: Identifiable, Hashable, Sendable {
    var id: String { executableURL.path }
    let executableURL: URL
    let bundleURL: URL?
    let title: String
}

private struct LCTweakBrowseTarget: Identifiable, Hashable, Sendable {
    var id: String { folderURL.path }
    let folderURL: URL
    let title: String
}

private struct LCTweakShareURL: Identifiable {
    var id: String { url.path }
    let url: URL
}

private struct LCTweakDestinationMode {
    let onClose: () -> Void
    let onSelect: (URL) -> Void
}

@MainActor
private final class LCTweakManagementContext: ObservableObject {
    @Published var draggingItemURL: URL?

    func beginDrag(_ url: URL) {
        draggingItemURL = url
    }

    func clearDrag() {
        draggingItemURL = nil
    }
}

private struct LCManagedTweakItem: Hashable, Sendable {
    let fileURL: URL
    let isFolder: Bool
    let isFramework: Bool
    let isTweak: Bool
    let isEnabled: Bool

    var displayName: String {
        let name = fileURL.lastPathComponent
        return isEnabled ? name : String(name.dropLast(Self.disabledSuffix.count))
    }

    static let disabledSuffix = ".disabled"
}

private struct LCManagedTweakFolderView: View {
    @State private var baseURL: URL
    @State private var tweakItems: [LCManagedTweakItem]
    private let isRoot: Bool
    private let destinationMode: LCTweakDestinationMode?

    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var managementContext: LCTweakManagementContext

    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var choosingTweak = false
    @State private var isTweakSigning = false
    @State private var isImportingTweaks = false
    @State private var pendingImportSession: LCTweakInspectionSession?
    @State private var transferRequest: LCTweakTransferRequest?
    @State private var inspectedTweakTarget: LCTweakInspectTarget?
    @State private var browsedFolderTarget: LCTweakBrowseTarget?
    @State private var sharedTweakURL: URL?

    @StateObject private var newFolderInput = InputHelper()
    @StateObject private var renameFileInput = InputHelper()
    @StateObject private var downloadUrlInput = InputHelper()

    init(baseURL: URL, isRoot: Bool, destinationMode: LCTweakDestinationMode? = nil) {
        _baseURL = State(initialValue: baseURL)
        _tweakItems = State(initialValue: Self.loadTweakItems(baseURL))
        self.isRoot = isRoot
        self.destinationMode = destinationMode
    }

    private var isDestinationMode: Bool {
        destinationMode != nil
    }

    var body: some View {
        tweakList
            .modifier(LCTweakLifecycleModifier(onReload: reloadAll))
            .navigationTitle(navigationTitleText)
            .toolbar { toolbarContent }
            .modifier(LCTweakAlertModifier(errorShow: $errorShow, errorInfo: errorInfo))
            .modifier(LCTweakInputModifiers(newFolder: newFolderInput,
                                            rename: renameFileInput,
                                            onNewFolder: { newFolderInput.close(result: $0) },
                                            onRename: { renameFileInput.close(result: $0) }))
            .modifier(LCTweakSheetModifier(transferRequest: $transferRequest,
                                           sharedTweakURL: $sharedTweakURL,
                                           inspectedTarget: $inspectedTweakTarget,
                                           browsedFolder: $browsedFolderTarget,
                                           onTransferClose: { transferRequest = nil },
                                           onTransferSelect: performTransfer))
    }

    private var navigationTitleText: String {
        isRoot ? "lc.tabView.tweaks".loc : baseURL.lastPathComponent
    }

    private var tweakList: some View {
        List {
            Section {
                ForEach(tweakItems, id: \.self) { tweakItem in
                    row(for: tweakItem)
                }
                .onDelete(perform: deleteTweakItems)
            } footer: {
                footerLabel
            }
        }
    }

    private var footerLabel: some View {
        let key = isRoot ? "lc.tweakView.globalFolderDesc" : "lc.tweakView.appFolderDesc"
        return Text(key.loc)
            .foregroundStyle(.gray)
            .font(.system(size: 12))
    }

    private func reloadAll() {
        reloadTweakItems()
        syncRootTweakFoldersIfNeeded()
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if let destinationMode, isRoot {
                Button("lc.common.close".loc, action: destinationMode.onClose)
            }
        }

        ToolbarItem(placement: .navigationBarTrailing) {
            if let destinationMode {
                Button("Select Here") {
                    destinationMode.onSelect(baseURL)
                }
            } else if !(isTweakSigning || isImportingTweaks) && LCSharedUtils.certificatePassword() != nil {
                Button {
                    Task { await signAllTweaks() }
                } label: {
                    Label("sign".loc, systemImage: "signature")
                }
            }
        }

        ToolbarItem(placement: .navigationBarTrailing) {
            if !isDestinationMode {
                if !(isTweakSigning || isImportingTweaks) {
                    Menu {
                        Button {
                            choosingTweak = true
                        } label: {
                            Label("lc.tweakView.importTweak".loc, systemImage: "square.and.arrow.down")
                        }

                        Button {
                            Task { await downloadTweakFromURL() }
                        } label: {
                            Label("Download from URL", systemImage: "link.badge.plus")
                        }

                        Button {
                            Task { await createNewFolder() }
                        } label: {
                            Label("lc.tweakView.newFolder".loc, systemImage: "folder.badge.plus")
                        }
                    } label: {
                        Label("add", systemImage: "plus")
                    }
                } else {
                    ProgressView().progressViewStyle(.circular)
                }
            }
        }
    }

    @ViewBuilder
    private func row(for tweakItem: LCManagedTweakItem) -> some View {
        HStack {
            Group {
                if tweakItem.isFolder && !tweakItem.isFramework {
                    ZStack {
                        NavigationLink {
                            LCManagedTweakFolderView(
                                baseURL: tweakItem.fileURL,
                                isRoot: false,
                                destinationMode: destinationMode
                            )
                            .environmentObject(managementContext)
                        } label: {
                            EmptyView()
                        }
                        .opacity(0)

                        HStack {
                            Label(tweakItem.displayName, systemImage: "folder.fill")
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                } else if tweakItem.isFramework {
                    Button {
                        if !isDestinationMode {
                            openBinaryInspector(for: tweakItem)
                        }
                    } label: {
                        HStack {
                            Label(tweakItem.displayName, systemImage: "shippingbox.fill")
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else if tweakItem.isTweak {
                    Button {
                        if !isDestinationMode {
                            openBinaryInspector(for: tweakItem)
                        }
                    } label: {
                        HStack {
                            Label(tweakItem.displayName, systemImage: "building.columns.fill")
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Label(tweakItem.displayName, systemImage: "document.fill")
                    Spacer()
                }
            }
            .opacity(tweakItem.isEnabled ? 1 : 0.4)

            if !isDestinationMode && tweakItem.displayName != "TweakLoader.dylib" {
                Toggle("", isOn: Binding(
                    get: { tweakItem.isEnabled },
                    set: { setTweakEnabled(tweakItem, enabled: $0) }
                ))
                .labelsHidden()
            }
        }
        .onDrag {
            managementContext.beginDrag(tweakItem.fileURL)
            return NSItemProvider(object: tweakItem.fileURL.path as NSString)
        }
        .onDrop(of: [.text], isTargeted: nil) { _ in
            dropDraggedItem(into: tweakItem)
        }
        .contextMenu {
            if !isDestinationMode {
                if tweakItem.isTweak || tweakItem.isFramework {
                    Button {
                        openBinaryInspector(for: tweakItem)
                    } label: {
                        Label("Inspect & Dump Binary", systemImage: "cpu.fill")
                    }
                }

                if tweakItem.isFolder {
                    Button {
                        browsedFolderTarget = LCTweakBrowseTarget(
                            folderURL: tweakItem.fileURL,
                            title: tweakItem.displayName
                        )
                    } label: {
                        Label(tweakItem.isFramework ? "Browse Framework Files" : "Browse Folder", systemImage: "folder.fill")
                    }
                }

                if (tweakItem.isTweak || tweakItem.isFramework) && LCSharedUtils.certificatePassword() != nil {
                    Button {
                        Task { await signAllTweaks() }
                    } label: {
                        Label("Re-sign", systemImage: "signature")
                    }
                }

                if !tweakItem.isFolder {
                    Button {
                        sharedTweakURL = tweakItem.fileURL
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }

                Divider()

                Button {
                    transferRequest = LCTweakTransferRequest(sourceURL: tweakItem.fileURL, operation: .copy)
                } label: {
                    Label("Copy to...", systemImage: "doc.on.doc")
                }

                Button {
                    transferRequest = LCTweakTransferRequest(sourceURL: tweakItem.fileURL, operation: .move)
                } label: {
                    Label("lc.common.move".loc, systemImage: "folder")
                }
            }

            Button {
                Task { await renameTweakItem(tweakItem) }
            } label: {
                Label("lc.common.rename".loc, systemImage: "pencil")
            }

            Button(role: .destructive) {
                deleteTweakItem(tweakItem)
            } label: {
                Label("lc.common.delete".loc, systemImage: "trash")
            }
        }
    }

    private func openBinaryInspector(for tweakItem: LCManagedTweakItem) {
        if let execURL = LCBoundedFileReader.resolveMachOExecutableURL(for: tweakItem.fileURL) {
            inspectedTweakTarget = LCTweakInspectTarget(
                executableURL: execURL,
                bundleURL: tweakItem.isFramework ? tweakItem.fileURL : nil,
                title: tweakItem.displayName
            )
        } else {
            show("Unable to locate a valid Mach-O binary inside '\(tweakItem.displayName)'.")
        }
    }

    private func dropDraggedItem(into tweakItem: LCManagedTweakItem) -> Bool {
        guard tweakItem.isFolder && !tweakItem.isFramework,
              let sourceURL = managementContext.draggingItemURL else {
            return false
        }
        managementContext.clearDrag()
        moveTweakItem(from: sourceURL, toFolder: tweakItem.fileURL)
        return true
    }

    private func performTransfer(request: LCTweakTransferRequest, destinationURL: URL) {
        transferRequest = nil

        if request.operation == .move {
            moveTweakItem(from: request.sourceURL, toFolder: destinationURL)
        } else {
            copyTweakItem(from: request.sourceURL, toFolder: destinationURL)
        }
    }

    private func setTweakEnabled(_ tweakItem: LCManagedTweakItem, enabled: Bool) {
        guard tweakItem.isEnabled != enabled else {
            return
        }

        let newName = enabled ? tweakItem.displayName : tweakItem.displayName + LCManagedTweakItem.disabledSuffix
        let newURL = baseURL.appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: tweakItem.fileURL, to: newURL)
            reloadTweakItems()
            postChange()
        } catch {
            show(error)
        }
    }

    private func deleteTweakItems(at offsets: IndexSet) {
        do {
            for index in offsets {
                try FileManager.default.removeItem(at: tweakItems[index].fileURL)
            }
            reloadTweakItems()
            syncRootTweakFoldersIfNeeded()
            postChange()
        } catch {
            show(error)
        }
    }

    private func deleteTweakItem(_ tweakItem: LCManagedTweakItem) {
        do {
            try FileManager.default.removeItem(at: tweakItem.fileURL)
            reloadTweakItems()
            syncRootTweakFoldersIfNeeded()
            postChange()
        } catch {
            show(error)
        }
    }

    private func renameTweakItem(_ tweakItem: LCManagedTweakItem) async {
        guard let newName = await renameFileInput.open(initVal: tweakItem.displayName), !newName.isEmpty else {
            return
        }

        let newFileName = tweakItem.isEnabled ? newName : newName + LCManagedTweakItem.disabledSuffix
        let newURL = baseURL.appendingPathComponent(newFileName)
        do {
            try FileManager.default.moveItem(at: tweakItem.fileURL, to: newURL)
            reloadTweakItems()
            syncRootTweakFoldersIfNeeded()
            postChange()
        } catch {
            show(error)
        }
    }

    private func downloadTweakFromURL() async {
        guard let rawUrlStr = await downloadUrlInput.open() else {
            return
        }
        let trimmed = rawUrlStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            show("Enter a valid http:// or https:// download URL.")
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                show("Download failed: HTTP \(http.statusCode).")
                return
            }
            var fileName = response.suggestedFilename
            if fileName == nil || fileName?.isEmpty == true {
                fileName = url.lastPathComponent
            }
            guard let fileName, !fileName.isEmpty else {
                show("Download failed: no file name.")
                return
            }
            let destination = baseURL.appendingPathComponent(fileName)
            try data.write(to: destination, options: .atomic)
            reloadTweakItems()
            syncRootTweakFoldersIfNeeded()
            postChange()
        } catch {
            show(error)
        }
    }

    private func createNewFolder() async {
        guard let name = await newFolderInput.open(), !name.isEmpty else {
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: baseURL.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: false
            )
            reloadTweakItems()
            syncRootTweakFoldersIfNeeded()
            postChange()
        } catch {
            show(error)
        }
    }

    private func installTweaks(_ urls: [URL]) async {
        guard !isImportingTweaks, !urls.isEmpty else {
            return
        }
        isImportingTweaks = true
        let tempRootPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        defer {
            for url in urls where url.isFileURL {
                let stdPath = url.standardizedFileURL.path
                if stdPath.hasPrefix(tempRootPath) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }

        do {
            for url in urls where !url.isFileURL {
                throw "lc.tweakView.notFileError %@".localizeWithFormat(url.lastPathComponent)
            }

            let session = try await LCTweakInstallService.inspectSources(urls, destinationFolder: baseURL)
            isImportingTweaks = false

            if session.requiresReview {
                pendingImportSession = session
                return
            }

            defer { session.cleanup() }
            let selectedIDs = session.defaultSelectedIDs
            let result = try await LCTweakInstallService.installSelectedPayloads(
                from: session,
                selectedIDs: selectedIDs,
                destinationFolder: baseURL,
                conflictPolicy: .overwrite
            )
            finalizeTweakImportResult(result)
        } catch {
            isImportingTweaks = false
            show(error)
        }
    }

    private func finalizeTweakImportResult(_ result: LCTweakImportResult) {
        reloadTweakItems()
        syncRootTweakFoldersIfNeeded()
        postChange()
        if let signingWarning = result.signingWarning {
            show(signingWarning)
        } else if result.installedNames.isEmpty && !result.warnings.isEmpty {
            show(result.warnings.joined(separator: "\n"))
        }
    }

    private func signAllTweaks() async {
        isTweakSigning = true
        defer { isTweakSigning = false }
        do {
            try await LCUtils.signTweaks(tweakFolderUrl: baseURL, force: true) { _ in }
        } catch {
            show(error)
        }
    }

    private func moveTweakItem(from sourceURL: URL, toFolder destinationFolderURL: URL) {
        let sourceFolderURL = sourceURL.deletingLastPathComponent()
        guard sourceFolderURL != destinationFolderURL else {
            return
        }
        guard sourceURL != destinationFolderURL,
              !destinationFolderURL.path.hasPrefix(sourceURL.path + "/") else {
            show("lc.tweakView.error.cannotMoveIntoSelf".loc)
            return
        }

        let destinationURL = destinationFolderURL.appendingPathComponent(sourceURL.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            show("lc.tweakView.error.destinationExists %@".localizeWithFormat(sourceURL.lastPathComponent))
            return
        }

        do {
            try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
            postChange()
            reloadTweakItems()
            syncRootTweakFoldersIfNeeded()
        } catch {
            show(error)
        }
    }

    private func copyTweakItem(from sourceURL: URL, toFolder destinationFolderURL: URL) {
        guard sourceURL != destinationFolderURL,
              !destinationFolderURL.path.hasPrefix(sourceURL.path + "/") else {
            show("lc.tweakView.error.cannotMoveIntoSelf".loc)
            return
        }

        let proposedURL = destinationFolderURL.appendingPathComponent(sourceURL.lastPathComponent)
        let destinationURL = nextAvailableCopyURL(for: proposedURL)
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            postChange()
            reloadTweakItems()
        } catch {
            show(error)
        }
    }

    private func nextAvailableCopyURL(for proposedURL: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: proposedURL.path) else {
            return proposedURL
        }

        let ext = proposedURL.pathExtension
        let base = proposedURL.deletingPathExtension().lastPathComponent
        let parent = proposedURL.deletingLastPathComponent()
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            let candidate = parent.appendingPathComponent(name, isDirectory: ext.lowercased() == "framework")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private func reloadTweakItems() {
        tweakItems = Self.loadTweakItems(baseURL)
    }

    private static func loadTweakItems(_ folderURL: URL) -> [LCManagedTweakItem] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folderURL.path) else {
            return []
        }

        return names.compactMap { name in
            guard name != "TweakInfo.plist" else {
                return nil
            }
            let fileURL = folderURL.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDirectory) else {
                return nil
            }
            let isEnabled = !name.hasSuffix(LCManagedTweakItem.disabledSuffix)
            let baseName = isEnabled ? name : String(name.dropLast(LCManagedTweakItem.disabledSuffix.count))
            return LCManagedTweakItem(
                fileURL: fileURL,
                isFolder: isDirectory.boolValue,
                isFramework: isDirectory.boolValue && baseName.hasSuffix(".framework"),
                isTweak: !isDirectory.boolValue && baseName.hasSuffix(".dylib"),
                isEnabled: isEnabled
            )
        }
        .sorted {
            if $0.isFolder != $1.isFolder {
                return $0.isFolder && !$1.isFolder
            }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    private func syncRootTweakFoldersIfNeeded() {
        guard isRoot else {
            return
        }
        let folders = Self.loadTweakItems(LCPath.tweakPath)
            .filter { $0.isFolder && !$0.isFramework && $0.displayName != "TweakLoader.dylib" }
            .map(\.displayName)
        if sharedModel.tweakFolderNames != folders {
            sharedModel.tweakFolderNames = folders
        }
    }

    private func postChange() {
        NotificationCenter.default.post(name: .lcTweakManagementDidChange, object: nil)
    }

    private func show(_ error: Error) {
        show(error.localizedDescription)
    }

    private func show(_ message: String) {
        errorInfo = message
        errorShow = true
    }
}

private struct LCTweakDestinationView: View {
    let onClose: () -> Void
    let onSelect: (URL) -> Void
    @StateObject private var managementContext = LCTweakManagementContext()

    var body: some View {
        NavigationView {
            LCManagedTweakFolderView(
                baseURL: LCPath.tweakPath,
                isRoot: true,
                destinationMode: LCTweakDestinationMode(onClose: onClose, onSelect: onSelect)
            )
            .environmentObject(managementContext)
            .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

struct LCTweaksCopyDestinationView: View {
    let onClose: () -> Void
    let onCopyHere: (URL) -> Void

    var body: some View {
        LCTweakDestinationView(onClose: onClose, onSelect: onCopyHere)
    }
}

struct LCTweakManagementRootView: View {
    @StateObject private var managementContext = LCTweakManagementContext()

    var body: some View {
        LCManagedTweakFolderView(baseURL: LCPath.tweakPath, isRoot: true)
            .environmentObject(managementContext)
    }
}

// MARK: - Lightweight binary + folder inspection

/// Minimal Mach-O summary for a tweak's executable. The full inspector is a
/// separate feature branch; this reports what the importer needs to be useful.
private struct LCTweakBinarySummaryView: View {
    let executableURL: URL
    let title: String
    @Environment(\.dismiss) private var dismiss

    @State private var rows: [(String, String)] = []
    @State private var loadError: String?

    var body: some View {
        NavigationView {
            List {
                Section("File") {
                    metricRow("Name", executableURL.lastPathComponent)
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: executableURL.path),
                       let size = attrs[.size] as? NSNumber {
                        metricRow("Size", ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file))
                    }
                }
                if let loadError {
                    Section("Error") {
                        Text(loadError).foregroundColor(.red)
                    }
                }
                if !rows.isEmpty {
                    Section("Mach-O") {
                        ForEach(rows, id: \.0) { row in
                            metricRow(row.0, row.1)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
        .onAppear(perform: load)
    }

    private func metricRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key).foregroundColor(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .font(.system(.footnote, design: .monospaced))
        }
    }

    private func load() {
        do {
            let reader = try LCBoundedFileReader(url: executableURL)
            let slices = try LCMachOParser.enumerateSlices(reader: reader)
            var out: [(String, String)] = []
            out.append(("Slices", "\(slices.count)"))
            for slice in slices {
                out.append((slice.architectureName, slice.is64Bit ? "64-bit" : "32-bit"))
            }
            let context = try LCMachOParser.parseSliceContext(at: executableURL)
            let header = context.overview.header
            out.append(("CPU", header.architectureName))
            out.append(("Type", header.fileTypeName))
            out.append(("Load commands", "\(header.numberOfCommands)"))
            out.append(("Encrypted", header.isEncrypted ? "yes" : "no"))
            out.append(("PIE", header.isPIE ? "yes" : "no"))
            if let minOS = header.minOSVersion {
                out.append(("Minimum OS", minOS))
            }
            rows = out
        } catch {
            loadError = error.localizedDescription
        }
    }
}

/// Flat folder browser for a tweak bundle: name, size, modification date.
private struct LCTweakFolderBrowserView: View {
    let folderURL: URL
    let title: String
    @Environment(\.dismiss) private var dismiss

    private struct Entry: Identifiable {
        let id: String
        let name: String
        let isDirectory: Bool
        let size: Int64
    }

    private var entries: [Entry] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: folderURL,
                                                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                                options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url -> Entry? in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return Entry(id: url.path,
                         name: url.lastPathComponent,
                         isDirectory: values?.isDirectory ?? false,
                         size: Int64(values?.fileSize ?? 0))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationView {
            List(entries) { entry in
                HStack {
                    Image(systemName: entry.isDirectory ? "folder" : "doc")
                        .foregroundColor(entry.isDirectory ? .accentColor : .secondary)
                    Text(entry.name)
                    Spacer()
                    if !entry.isDirectory {
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

/// Runs the folder's reload hooks when the view appears and whenever an import
/// elsewhere (deb side-load, IPA harvest) changes tweak folders.
private struct LCTweakLifecycleModifier: ViewModifier {
    let onReload: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: onReload)
            .onReceive(NotificationCenter.default.publisher(for: .lcTweakManagementDidChange)) { _ in
                onReload()
            }
    }
}

// MARK: - Composable modifiers
//
// body is deliberately a chain of these: a single expression holding the list,
// title, toolbar, alerts, text-field prompts and four sheets is beyond what the
// SwiftUI type checker will resolve in a reasonable time.

private struct LCTweakAlertModifier: ViewModifier {
    @Binding var errorShow: Bool
    let errorInfo: String

    func body(content: Content) -> some View {
        content
            .alert("lc.common.error".loc, isPresented: $errorShow) {
                Button("lc.common.ok".loc) {}
            } message: {
                Text(errorInfo)
            }
    }
}

private struct LCTweakInputModifiers: ViewModifier {
    @ObservedObject var newFolder: InputHelper
    @ObservedObject var rename: InputHelper
    let onNewFolder: (String?) -> Void
    let onRename: (String?) -> Void

    func body(content: Content) -> some View {
        content
            .textFieldAlert(
                isPresented: $newFolder.show,
                title: "lc.common.enterNewFolderName".loc,
                text: $newFolder.initVal,
                placeholder: "",
                action: { onNewFolder($0) },
                actionCancel: { _ in onNewFolder("") }
            )
            .textFieldAlert(
                isPresented: $rename.show,
                title: "lc.common.enterNewName".loc,
                text: $rename.initVal,
                placeholder: "",
                action: { onRename($0) },
                actionCancel: { _ in onRename("") }
            )
    }
}

private struct LCTweakSheetModifier: ViewModifier {
    @Binding var transferRequest: LCTweakTransferRequest?
    @Binding var sharedTweakURL: URL?
    @Binding var inspectedTarget: LCTweakInspectTarget?
    @Binding var browsedFolder: LCTweakBrowseTarget?

    let onTransferClose: () -> Void
    let onTransferSelect: (LCTweakTransferRequest, URL) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $transferRequest) { request in
                LCTweakDestinationView(
                    onClose: onTransferClose,
                    onSelect: { onTransferSelect(request, $0) }
                )
            }
            .sheet(item: shareItem, content: shareSheet)
            .sheet(item: $inspectedTarget) { target in
                LCTweakBinarySummaryView(executableURL: target.executableURL, title: target.title)
            }
            .sheet(item: $browsedFolder) { target in
                LCTweakFolderBrowserView(folderURL: target.folderURL, title: target.title)
            }
    }

    /// URL is not Identifiable; the wrapper keeps the sheet driven by identity.
    private var shareItem: Binding<LCTweakShareURL?> {
        Binding(
            get: { sharedTweakURL.map { LCTweakShareURL(url: $0) } },
            set: { if $0 == nil { sharedTweakURL = nil } }
        )
    }

    private func shareSheet(_ item: LCTweakShareURL) -> some View {
        ActivityViewController(activityItems: [item.url])
    }
}
