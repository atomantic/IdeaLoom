import SwiftUI

struct BestIdeasFullView: View {
    @Binding var bestIdeas: [BestIdea]
    @State private var showingShareSheet = false

    var body: some View {
        Group {
            if bestIdeas.isEmpty {
                ContentUnavailableView(
                    "No Best Ideas Yet",
                    systemImage: "star",
                    description: Text("Star your favorite ideas in History to collect them here.")
                )
            } else {
                List {
                    ForEach(bestIdeas, id: \.key) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.prompt.flexibleCategory.icon)
                                .font(.body)
                                .foregroundColor(item.prompt.flexibleCategory.colorValue)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.ideaText)
                                    .font(.body)

                                Text(item.prompt.formattedTitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                unstar(key: item.key)
                            } label: {
                                Image(systemName: "star.fill")
                                    .font(.body)
                                    .foregroundColor(.yellow)
                            }
                            .buttonStyle(PlainButtonStyle())
                            .accessibilityLabel("Remove from Best Ideas")
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Best Ideas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !bestIdeas.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share Best Ideas")
                }
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            let exportItems = bestIdeas.map { (
                ideaText: $0.ideaText,
                promptText: $0.prompt.formattedTitle,
                categoryName: $0.prompt.flexibleCategory.name
            ) }
            let text = ExportManager.shared.exportBestIdeas(exportItems)
            ShareSheet(activityItems: [text])
        }
    }

    private func unstar(key: String) {
        var starredKeys = PersistenceManager.shared.loadStarredIdeaKeys()
        starredKeys.remove(key)
        PersistenceManager.shared.saveStarredIdeaKeys(starredKeys)
    }
}
