//
//  ContentView.swift
//  Ideator
//
//  Created by Adam Eivy on 8/11/25.
//

import SwiftUI

struct ContentView: View {
    @State private var promptViewModel = PromptViewModel()
    @State private var ideaListViewModel = IdeaListViewModel()
    @State private var selectedTab = 0
    @State private var showingPromptSelection = false
    @State private var showingIdeaInput = false
    @State private var isEditingDraft = false
    @State private var showingOnboarding = false
    @State private var draftCount = 0
    @State private var packsVersion = 0
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    
    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(
                promptViewModel: promptViewModel,
                ideaListViewModel: ideaListViewModel,
                showingPromptSelection: $showingPromptSelection,
                showingIdeaInput: $showingIdeaInput
            )
            .id(packsVersion)
            .tabItem {
                Label("Home", systemImage: "house.fill")
                    .accessibilityIdentifier("tab.home")
            }
            .tag(0)
            
            DraftsView(
                ideaListViewModel: ideaListViewModel,
                promptViewModel: promptViewModel,
                isEditingDraft: $isEditingDraft
            )
            .tabItem {
                Label("Drafts", systemImage: "doc.text.fill")
                    .accessibilityIdentifier("tab.drafts")
            }
            .badge(draftCount > 0 ? "\(draftCount)" : nil)
            .tag(1)
            
            HistoryView(promptViewModel: promptViewModel)
                .tabItem {
                    Label("History", systemImage: "clock.fill")
                        .accessibilityIdentifier("tab.history")
                }
                .tag(2)

            InsightsView()
                .tabItem {
                    Label("Insights", systemImage: "chart.bar.fill")
                }
                .tag(3)

            SettingsView(
                promptViewModel: promptViewModel,
                onShowOnboarding: {
                    showingOnboarding = true
                }
            )
            .tabItem {
                Label("Settings", systemImage: "gear")
                    .accessibilityIdentifier("tab.settings")
            }
            .tag(4)
        }
        .onAppear {
            updateDraftCount()
            // Show onboarding for first-time users
            if !hasCompletedOnboarding {
                showingOnboarding = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .draftsChanged)) { _ in
            updateDraftCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .externalIdeasImported)) { _ in
            promptViewModel.reloadFavorites()
            promptViewModel.loadPrompts()
        }
        .onReceive(NotificationCenter.default.publisher(for: .dailyPromptTriggered)) { _ in
            startDailyPrompt()
        }
        .onOpenURL { url in
            guard url.scheme == "idealoom", url.host == "start" else { return }
            startDailyPrompt()
        }
        .onReceive(NotificationCenter.default.publisher(for: .promptsReloaded)) { _ in
            promptViewModel.loadPrompts()
            packsVersion += 1
        }
        .sheet(isPresented: $showingPromptSelection) {
            PromptSelectionView(
                promptViewModel: promptViewModel,
                ideaListViewModel: ideaListViewModel,
                showingIdeaInput: $showingIdeaInput
            )
        }
        .sheet(isPresented: $showingIdeaInput) {
            if let _ = ideaListViewModel.currentIdeaList {
                IdeaInputView(viewModel: ideaListViewModel, promptViewModel: promptViewModel)
            }
        }
        .fullScreenCover(isPresented: $showingOnboarding) {
            OnboardingView(isPresented: $showingOnboarding)
        }
    }
    
    private func startDailyPrompt() {
        guard !showingIdeaInput, !isEditingDraft, !showingPromptSelection,
              !showingOnboarding, hasCompletedOnboarding,
              let prompt = promptViewModel.getDailyPrompt() else { return }
        ideaListViewModel.startNewList(with: prompt)
        promptViewModel.markPromptAsUsed(prompt)
        selectedTab = 0
        showingIdeaInput = true
    }

    private func updateDraftCount() {
        draftCount = PersistenceManager.shared.loadDrafts().count
    }
}

#Preview {
    ContentView()
}
