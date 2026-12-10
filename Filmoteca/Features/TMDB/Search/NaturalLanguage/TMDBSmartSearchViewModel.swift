import Foundation
import MovieDomain
import Observation

/// Busca em linguagem natural: o pedido vira filtros (`MovieQueryInterpreter`) e os
/// filtros viram resultados do `discover` do TMDB.
///
/// Diferente da busca por título, roda só ao enviar o texto: o modelo leva alguns
/// segundos e não faz sentido chamá-lo a cada tecla.
@Observable
final class TMDBSmartSearchViewModel {
    enum State: Equatable {
        case idle
        /// O modelo está interpretando o pedido.
        case interpreting
        /// Filtros prontos, buscando no TMDB.
        case loading
        case loaded
        case failed(Failure)
    }

    enum Failure: Equatable {
        case unavailable(MovieQueryInterpreterAvailability)
        case notUnderstood
        case refused
        case interpretation(String)
        case data(DataSourceError)
    }

    private(set) var state: State = .idle
    private(set) var results: [Movie] = []
    private(set) var totalResults = 0
    /// O que o modelo entendeu, para exibir como chips.
    private(set) var summary: [String] = []
    /// Pedido dos resultados exibidos.
    private(set) var request: String?
    private(set) var isLoadingNextPage = false

    var hasNextPage: Bool { nextPage != nil }

    /// Guardada (e não calculada) para a tela reagir quando o modelo fica pronto.
    private(set) var availability: MovieQueryInterpreterAvailability
    var diagnostics: String { interpreter.diagnostics }

    @ObservationIgnored private let interpreter: any MovieQueryInterpreter
    @ObservationIgnored private let discoverMovies: any DiscoverMovies
    @ObservationIgnored private let listGenres: any ListGenres
    @ObservationIgnored private let listWatchProviders: any ListWatchProviders
    @ObservationIgnored private let language: String?
    @ObservationIgnored private var context: MovieQueryContext?
    @ObservationIgnored private var discoverQuery: MovieDiscoverQuery?
    @ObservationIgnored private var nextPage: Int?

    init(
        interpreter: any MovieQueryInterpreter,
        discoverMovies: any DiscoverMovies,
        listGenres: any ListGenres,
        listWatchProviders: any ListWatchProviders,
        language: String?
    ) {
        self.interpreter = interpreter
        self.discoverMovies = discoverMovies
        self.listGenres = listGenres
        self.listWatchProviders = listWatchProviders
        self.language = language
        self.availability = interpreter.availability
    }

    /// Consulta o sistema de novo enquanto o modelo não está disponível
    /// (ex.: Apple Intelligence terminando o download). Termina quando fica disponível.
    func monitorAvailability() async {
        while !Task.isCancelled {
            let current = interpreter.availability
            if current != availability { availability = current }
            if current == .available { return }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func submit(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            reset()
            return
        }

        state = .interpreting
        do {
            let interpreted = try await interpreter.interpret(text, context: try await loadContext())
            guard !Task.isCancelled else { return }

            summary = interpreted.summary
            request = text
            state = .loading

            var query = interpreted.discover
            query.page = 1
            let page = try await discoverMovies.discoverMovies(query)
            guard !Task.isCancelled else { return }

            discoverQuery = query
            results = page.items
            totalResults = page.totalResults
            nextPage = page.nextPage
            state = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            totalResults = 0
            nextPage = nil
            discoverQuery = nil
            state = .failed(Self.failure(from: error))
        }
    }

    func loadNextPage() async {
        guard !isLoadingNextPage, let page = nextPage, let current = discoverQuery else { return }

        isLoadingNextPage = true
        defer { isLoadingNextPage = false }

        var query = current
        query.page = page
        // Descarta a página se outro pedido substituiu este enquanto ela carregava.
        guard let result = try? await discoverMovies.discoverMovies(query),
              !Task.isCancelled,
              discoverQuery == current
        else { return }

        let knownIDs = Set(results.map(\.id))
        results += result.items.filter { !knownIDs.contains($0.id) }
        nextPage = result.nextPage
        totalResults = result.totalResults
    }

    func reset() {
        state = .idle
        results = []
        totalResults = 0
        summary = []
        request = nil
        nextPage = nil
        discoverQuery = nil
    }

    // MARK: - Privado

    /// Gêneros e serviços da região, buscados uma vez e reaproveitados nos pedidos seguintes.
    private func loadContext() async throws -> MovieQueryContext {
        if let context { return context }

        async let genres = listGenres.listGenres(GenreListQuery(language: language))
        // Sem a lista de serviços a busca ainda funciona, só não filtra por streaming.
        async let providers = try? listWatchProviders.listWatchProviders(WatchProviderListQuery(language: language))

        let loaded = MovieQueryContext(
            genres: try await genres,
            watchProviders: (await providers ?? []).sorted { $0.displayPriority < $1.displayPriority },
            language: language
        )
        context = loaded
        return loaded
    }

    private static func failure(from error: any Error) -> Failure {
        switch error {
        case let error as MovieQueryInterpreterError:
            switch error {
            case .unavailable(let availability): .unavailable(availability)
            case .notUnderstood: .notUnderstood
            case .refused: .refused
            case .failed(let message): .interpretation(message)
            }
        case let error as DataSourceError:
            .data(error)
        default:
            .data(.unknown(String(describing: error)))
        }
    }
}
