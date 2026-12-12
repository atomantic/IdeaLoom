# Development Plan

## Release checks

1. Validate a signed distribution export containing both Idea Loom and its widget. Confirm both profiles grant `group.net.shadowpuppet.ideator` and check widget sharing, deep links, StoreKit restore and Files bookmarks on hardware.
2. Run the [cold launch checks](Tools/LibraryBenchmark/README.md) on a signed phone for [#18](https://github.com/atomantic/IdeaLoom/issues/18). Compare initial migration, later launches and the return to History on the same device.
3. Keep private library sync disabled for a local-only release. Before enabling it, complete the [signed two-device checks](docs/iCloud.md) for [#14](https://github.com/atomantic/IdeaLoom/issues/14).
4. Verify the latest version and build in App Store Connect before changing the project version. Update both targets together only when ready for the TestFlight upload that a version-changing merge triggers.

## Next Up

1. **Reduce-motion guards** — wrap unguarded `withAnimation` calls in HomeView.swift:55, OnboardingView.swift:474/485, IdeaListDetailView.swift:74

## Backlog

- [ ] HomeView decomposition — file has grown to 956 lines; extract sections (Best Ideas, Seasonal, Prompt of the Day, Streaks) like the prior HistoryView split

## Future / Ideas

- Extract reusable empty-state component — DraftsView, HistoryView, and InsightsView duplicate the same icon+title+subtitle layout
- New pack themes — professional-development, humor/comedy-writing, cooking/food
