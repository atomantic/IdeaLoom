//
//  IdeatorApp.swift
//  Ideator
//
//  Created by Adam Eivy on 8/11/25.
//

import SwiftUI
import WidgetKit
import CloudKit

@main
struct IdeatorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup {
            LibraryRoot()
                .defaultAppStorage(UserDefaults.app)
        }
    }
}

private struct LibraryRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var ready = false
    @State private var failed = false
    @State private var dailyRequest = 0
    @State private var storageError = false

    var body: some View {
        Group {
            if ready {
                library
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t open your library", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Keep the app installed to preserve your local data. Check available storage and try again.")
                } actions: {
                    Button("Retry") { failed = false }
                }
            } else {
                ProgressView("Opening your library…")
                    .task {
                        // Verify upgrades off the main thread and defer full reads until needed.
                        let loaded = await Task.detached(priority: .userInitiated) {
                            do {
                                #if DEBUG
                                try AppEnvironment.seedLaunchFixture()
                                #endif
                                try PersistenceManager.shared.prepareForLaunch()
                                return true
                            } catch {
                                return false
                            }
                        }.value
                        ready = loaded
                        failed = !loaded
                    }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dailyPromptTriggered)) { _ in
            dailyRequest += 1
        }
        .onOpenURL(perform: openURL)
        #if DEBUG && targetEnvironment(simulator)
        .onReceive(NotificationCenter.default.publisher(for: .testWidgetURL)) { notification in
            guard AppEnvironment.uiTestID != nil, let url = notification.object as? URL else { return }
            openURL(url)
        }
        #endif
    }

    private func openURL(_ url: URL) {
        if url.scheme == "idealoom", url.host == "start" { dailyRequest += 1 }
    }

    private var library: some View {
        ContentView(dailyRequest: dailyRequest)
            // Becoming active is when vault edits made elsewhere show up, and
            // it keeps the scan off every storage read.
            .onChange(of: scenePhase, initial: true) { _, phase in
                guard phase == .active else { return }
                CloudSync.shared.syncNow()
                ObsidianSyncManager.shared.importExternalChangesIfNeeded()
                syncWidgetData()
            }
            .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in
                CloudSync.shared.localChange()
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                CloudSync.shared.accountChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: .libraryWriteFailed)) { _ in
                storageError = true
            }
            .alert("Couldn’t access your library", isPresented: $storageError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Changes may be unsaved. Check available storage and retry. Keep the app installed to preserve your local data.")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                syncWidgetData()
            }
            .onReceive(NotificationCenter.default.publisher(for: .promptsReloaded)) { _ in
                syncWidgetData()
            }
            .onReceive(NotificationCenter.default.publisher(for: .streakUpdated)) { _ in
                syncWidgetData()
            }
    }

    private func syncWidgetData() {
        guard AppEnvironment.uiTestID == nil else { return }
        let streakManager = StreakManager.shared
        streakManager.validateStreak()
        let snapshot = WidgetDataStore(
            streak: streakManager.currentStreak,
            lastCompletion: streakManager.lastCompletionDate,
            total: streakManager.totalCompletedLists,
            starting: Date()
        ) { date in
            guard let prompt = PromptService.shared.getDailyPrompt(for: date) else { return nil }
            return .init(text: prompt.text, category: prompt.flexibleCategory.name, icon: prompt.flexibleCategory.icon)
        }
        if snapshot.saveIfChanged() {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
