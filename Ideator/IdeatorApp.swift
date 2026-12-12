//
//  IdeatorApp.swift
//  Ideator
//
//  Created by Adam Eivy on 8/11/25.
//

import SwiftUI
import WidgetKit

@main
struct IdeatorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .defaultAppStorage(UserDefaults.app)
                // Becoming active is when vault edits made elsewhere show up, and
                // it keeps the scan off every storage read.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard phase == .active else { return }
                    ObsidianSyncManager.shared.importExternalChangesIfNeeded()
                    syncWidgetData()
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
