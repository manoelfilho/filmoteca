import DesignSystem
import FactoryKit
import MovieDomain
import SwiftUI

struct TMDBSearchView: View {
    /// Busca por título (a cada tecla) ou por pedido em linguagem natural (ao enviar).
    enum Mode: Hashable {
        case title
        case smart
    }

    @InjectedObservable(\.tmdbSearchViewModel) private var viewModel
    @InjectedObservable(\.tmdbSmartSearchViewModel) private var smartViewModel
    @InjectedObservable(\.tmdbGenreCatalog) private var genres

    @State private var mode: Mode = .title
    /// Incrementado a cada envio no modo IA; reinicia a tarefa mesmo se o texto não mudou.
    @State private var smartSubmission = 0

    var body: some View {
        Group {
            switch mode {
            case .title: content
            case .smart: smartContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DSColor.background)
        .searchable(text: $viewModel.query, prompt: Text(String(localized: searchPromptKey)))
        .searchScopes($mode, activation: .onSearchPresentation) {
            Text(String(localized: "tmdb_search_mode_title")).tag(Mode.title)
            Label(String(localized: "tmdb_search_mode_smart"), systemImage: "sparkles").tag(Mode.smart)
        }
        .autocorrectionDisabled(mode == .title)
        .onSubmit(of: .search) {
            if mode == .smart { smartSubmission += 1 }
        }
        .tmdbTopBar {
            if mode == .title, !viewModel.results.isEmpty {
                TMDBGenreChips(genres: genres.genres(in: viewModel.results), selection: genreSelection)
                    .padding(.bottom, DSSpacing.xs)
            } else if mode == .smart, !smartViewModel.summary.isEmpty, smartViewModel.state != .interpreting {
                TMDBSmartSearchSummary(labels: smartViewModel.summary)
                    .padding(.bottom, DSSpacing.xs)
            }
        }
        // Cada mudança do texto cancela a busca anterior e agenda uma nova (com debounce).
        // No modo IA a busca por título fica parada: o texto é um pedido, não um título.
        .task(id: TitleSearchKey(query: viewModel.query, mode: mode)) {
            if mode == .title { await viewModel.queryChanged() }
        }
        .task(id: smartSubmission) {
            guard smartSubmission > 0 else { return }
            await smartViewModel.submit(viewModel.query)
        }
        .onChange(of: viewModel.query) { _, query in
            if query.isEmpty { smartViewModel.reset() }
        }
        .navigationDestination(for: Movie.self) { movie in
            TMDBMovieDetailView(movie: movie)
        }
    }

    private var searchPromptKey: String.LocalizationValue {
        mode == .title ? "tmdb_search_prompt" : "tmdb_search_smart_prompt"
    }

    // MARK: - Busca por título

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .idle:
            ContentUnavailableView(
                String(localized: "tmdb_search_empty_title"),
                systemImage: "magnifyingglass",
                description: Text(String(localized: "tmdb_search_empty_description"))
            )
        case .loading:
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel(Text(String(localized: "tmdb_loading")))
        case .failed(let error):
            errorView(error.localizedMessage, systemImage: "wifi.exclamationmark") {
                Task { await viewModel.retry() }
            }
        case .loaded where viewModel.results.isEmpty:
            ContentUnavailableView.search(text: viewModel.searchText)
        case .loaded:
            results
        }
    }

    private var genreSelection: Binding<Genre.ID?> {
        Binding(
            get: { viewModel.activeGenreID },
            set: { viewModel.selectedGenreID = $0 }
        )
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DSSpacing.md) {
                TMDBSectionHeader(
                    title: String(localized: "tmdb_search_results_title \(viewModel.searchText)"),
                    eyebrow: String(localized: "tmdb_search_results_count \(viewModel.totalResults)")
                ) {
                    if viewModel.isSearching {
                        ProgressView()
                    }
                }

                TMDBMovieGrid(movies: viewModel.visibleResults)

                if viewModel.hasNextPage {
                    // Aparece ao chegar no fim da lista e dispara a próxima página.
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DSSpacing.md)
                        .task(id: viewModel.results.count) { await viewModel.loadNextPage() }
                }
            }
            .padding(DSSpacing.md)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: - Busca com IA

    @ViewBuilder
    private var smartContent: some View {
        if let message = smartViewModel.availability.unavailableMessage {
            ContentUnavailableView {
                Label(String(localized: "tmdb_smart_unavailable_title"), systemImage: "apple.intelligence")
            } description: {
                Text(message)
            } actions: {
                #if DEBUG
                Text(smartViewModel.diagnostics)
                    .font(.caption2.monospaced())
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                #endif
            }
            .task { await smartViewModel.monitorAvailability() }
        } else {
            switch smartViewModel.state {
            case .idle:
                ContentUnavailableView(
                    String(localized: "tmdb_smart_empty_title"),
                    systemImage: "sparkles",
                    description: Text(String(localized: "tmdb_smart_empty_description"))
                )
            case .interpreting:
                ProgressView(String(localized: "tmdb_smart_interpreting"))
                    .controlSize(.large)
            case .loading:
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel(Text(String(localized: "tmdb_loading")))
            case .failed(let failure):
                errorView(failure.message, systemImage: "exclamationmark.triangle") { smartSubmission += 1 }
            case .loaded where smartViewModel.results.isEmpty:
                ContentUnavailableView(
                    String(localized: "tmdb_smart_no_results_title"),
                    systemImage: "film.stack",
                    description: Text(String(localized: "tmdb_smart_no_results_description"))
                )
            case .loaded:
                smartResults
            }
        }
    }

    private var smartResults: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DSSpacing.md) {
                TMDBSectionHeader(
                    title: smartViewModel.request ?? "",
                    eyebrow: String(localized: "tmdb_search_results_count \(smartViewModel.totalResults)")
                ) {
                    EmptyView()
                }

                TMDBMovieGrid(movies: smartViewModel.results)

                if smartViewModel.hasNextPage {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DSSpacing.md)
                        .task(id: smartViewModel.results.count) { await smartViewModel.loadNextPage() }
                }
            }
            .padding(DSSpacing.md)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: - Erro

    private func errorView(_ message: String, systemImage: String, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(String(localized: "tmdb_error_title"), systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button(String(localized: "common_retry"), action: retry)
                .buttonStyle(.ds(.primary))
                .frame(maxWidth: 240)
        }
    }
}

private struct TitleSearchKey: Hashable {
    let query: String
    let mode: TMDBSearchView.Mode
}

/// Chips só de leitura com o que o modelo entendeu do pedido.
private struct TMDBSmartSearchSummary: View {
    let labels: [String]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: DSSpacing.xs) {
                Image(systemName: "sparkles")
                    .foregroundStyle(DSColor.primary)
                    .accessibilityHidden(true)
                ForEach(labels, id: \.self) { label in
                    Text(label)
                        .font(DSFont.callout.weight(.semibold))
                        .foregroundStyle(DSColor.textPrimary)
                        .padding(.horizontal, DSSpacing.sm)
                        .padding(.vertical, DSSpacing.xs)
                        .background(DSColor.surface, in: Capsule())
                        .overlay { Capsule().strokeBorder(DSColor.border) }
                }
            }
            .padding(.vertical, DSSpacing.xxs)
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, DSSpacing.md, for: .scrollContent)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(String(localized: "tmdb_smart_summary_label \(labels.formatted(.list(type: .and)))")))
    }
}

private extension MovieQueryInterpreterAvailability {
    var unavailableMessage: String? {
        switch self {
        case .available: nil
        case .deviceNotEligible: String(localized: "tmdb_smart_unavailable_device")
        case .appleIntelligenceDisabled: String(localized: "tmdb_smart_unavailable_disabled")
        case .modelNotReady: String(localized: "tmdb_smart_unavailable_not_ready")
        case .unavailable: String(localized: "tmdb_smart_unavailable_generic")
        }
    }
}

private extension TMDBSmartSearchViewModel.Failure {
    var message: String {
        switch self {
        case .unavailable(let availability):
            availability.unavailableMessage ?? String(localized: "tmdb_smart_unavailable_generic")
        case .notUnderstood:
            String(localized: "tmdb_smart_not_understood")
        case .refused:
            String(localized: "tmdb_smart_refused")
        case .interpretation:
            String(localized: "tmdb_smart_failed")
        case .data(let error):
            error.localizedMessage
        }
    }
}

#Preview {
    NavigationStack {
        TMDBSearchView()
            .navigationTitle(String(localized: "tmdb_tab_search"))
    }
}
