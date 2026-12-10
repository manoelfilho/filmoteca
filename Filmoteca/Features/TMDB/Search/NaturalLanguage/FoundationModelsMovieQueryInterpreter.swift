import Foundation
import FoundationModels
import MovieDomain

/// Interpreta pedidos com o modelo de linguagem da Apple Intelligence, no próprio aparelho.
///
/// O modelo não sabe nada sobre filmes: ele só traduz o texto para `MovieSearchIntent`
/// (geração guiada com `@Generable`). Os nomes de gêneros e serviços são convertidos
/// para IDs aqui, a partir do catálogo do TMDB, e os resultados vêm sempre da API.
@available(iOS 26.0, *)
nonisolated struct FoundationModelsMovieQueryInterpreter: MovieQueryInterpreter {
    private let model: SystemLanguageModel

    init(model: SystemLanguageModel = .default) {
        self.model = model
    }

    var availability: MovieQueryInterpreterAvailability {
        switch model.availability {
        case .available:
            .available
        case .unavailable(.deviceNotEligible):
            .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled):
            .appleIntelligenceDisabled
        case .unavailable(.modelNotReady):
            .modelNotReady
        case .unavailable:
            .unavailable
        }
    }

    var diagnostics: String {
        let locale = Locale.current
        let languages = model.supportedLanguages
            .map { $0.minimalIdentifier }
            .sorted()
            .joined(separator: ", ")
        return """
        availability: \(model.availability)
        Locale.current: \(locale.identifier)
        Locale.preferredLanguages: \(Locale.preferredLanguages.joined(separator: ", "))
        supportsLocale(current): \(model.supportsLocale(locale))
        supportedLanguages: \(languages)
        """
    }

    func interpret(_ request: String, context: MovieQueryContext) async throws -> InterpretedMovieQuery {
        let availability = availability
        guard availability == .available else { throw MovieQueryInterpreterError.unavailable(availability) }

        // Uma sessão por pedido: cada busca é independente e não acumula contexto.
        let session = LanguageModelSession(model: model, instructions: Self.instructions(for: context))

        let intent: MovieSearchIntent
        do {
            intent = try await session.respond(
                to: request,
                generating: MovieSearchIntent.self,
                options: GenerationOptions(samplingMode: .greedy)
            ).content
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal:
                throw MovieQueryInterpreterError.refused
            default:
                throw MovieQueryInterpreterError.failed(error.localizedDescription)
            }
        }

        return try MovieSearchIntentMapper(context: context).map(intent)
    }

    // MARK: - Prompt

    private static func instructions(for context: MovieQueryContext) -> String {
        let year = Calendar(identifier: .gregorian).component(.year, from: context.today)
        let genres = context.genres.map(\.name).joined(separator: ", ")
        let providers = context.watchProviders.prefix(40).map(\.name).joined(separator: ", ")

        return """
        Você converte pedidos de usuários de um app de filmes em filtros de busca.
        O pedido pode estar em português ou inglês. Preencha apenas o que o usuário pediu \
        explicitamente ou deixou claro; deixe o resto vazio. Não invente títulos de filmes.

        O ano atual é \(year). "Anos 90" significa 1990 a 1999; "recentes" significa os últimos 3 anos.
        "Curto" significa até 100 minutos; "longo" não limita a duração.
        "Bem avaliado", "aclamado" ou "clássico" pedem nota mínima por volta de 7.

        Use somente estes nomes de gênero, escritos exatamente assim: \(genres).
        Use somente estes serviços de streaming, escritos exatamente assim: \(providers).
        """
    }
}

// MARK: - Saída do modelo

/// O que o modelo extrai do pedido. Os campos são opcionais: vazio = sem filtro.
@available(iOS 26.0, *)
@Generable
nonisolated struct MovieSearchIntent: Equatable {
    @Guide(description: "Gêneros pedidos, usando os nomes da lista fornecida.", .maximumCount(3))
    var genres: [String]

    @Guide(description: "Gêneros que o usuário quer evitar, usando os nomes da lista fornecida.", .maximumCount(3))
    var excludedGenres: [String]

    @Guide(description: "Primeiro ano de lançamento aceito.", .range(1900...2100))
    var fromYear: Int?

    @Guide(description: "Último ano de lançamento aceito.", .range(1900...2100))
    var toYear: Int?

    @Guide(description: "Nota mínima de 0 a 10, só se o usuário pedir filmes bem avaliados.", .range(0...10))
    var minimumRating: Int?

    @Guide(description: "Duração máxima em minutos, só se o usuário falar de duração.", .range(30...300))
    var maximumRuntimeMinutes: Int?

    @Guide(description: "Serviços de streaming citados, usando os nomes da lista fornecida.", .maximumCount(3))
    var streamingServices: [String]

    @Guide(description: "Idioma original em ISO 639-1 (ex.: pt, ko, ja), só se o usuário pedir filmes de um país ou idioma.")
    var originalLanguage: String?

    @Guide(description: "Como ordenar os resultados.")
    var sort: Sort

    @Generable
    enum Sort: Equatable {
        /// Padrão: o que está em alta.
        case popular
        case bestRated
        case newest
    }
}

// MARK: - Conversão para o domínio

/// Converte a saída do modelo em `MovieDiscoverQuery`, validando cada valor contra o catálogo.
///
/// Separado do interpretador para ser testável sem o modelo.
@available(iOS 26.0, *)
nonisolated struct MovieSearchIntentMapper {
    let context: MovieQueryContext

    func map(_ intent: MovieSearchIntent) throws -> InterpretedMovieQuery {
        var query = MovieDiscoverQuery(language: context.language)
        var summary: [String] = []

        let genres = intent.genres.compactMap(genre(named:))
        query.genreIDs = genres.map(\.id)
        // "Comédia romântica" vira dois gêneros; pedir os dois juntos é o mais fiel.
        query.genreMatch = .all
        summary += genres.map(\.name)

        let excluded = intent.excludedGenres.compactMap(genre(named:)).filter { !query.genreIDs.contains($0.id) }
        query.excludedGenreIDs = excluded.map(\.id)
        summary += excluded.map { "− \($0.name)" }

        let years = yearRange(from: intent.fromYear, to: intent.toYear)
        if let years {
            query.releasedAfter = Self.date(year: years.lowerBound, month: 1, day: 1)
            query.releasedBefore = Self.date(year: years.upperBound, month: 12, day: 31)
            summary.append(Self.label(for: years, openStart: intent.fromYear == nil))
        }

        if let rating = intent.minimumRating, rating > 0 {
            query.minimumVoteAverage = Double(min(rating, 9))
            summary.append("★ \(min(rating, 9))+")
        }

        if let runtime = intent.maximumRuntimeMinutes {
            query.maximumRuntime = runtime
            summary.append("≤ \(runtime) min")
        }

        let providers = intent.streamingServices.compactMap(provider(named:))
        if !providers.isEmpty {
            query.watchProviderIDs = providers.map(\.id)
            // Só o que está na assinatura ou grátis; aluguel e compra não respondem "está na Netflix?".
            query.watchMonetizationTypes = [.subscription, .free, .ads]
            summary += providers.map(\.name)
        }

        if let language = intent.originalLanguage?.lowercased(), language.count == 2, language.allSatisfy(\.isLetter) {
            query.originalLanguage = language
            summary.append(Locale.current.localizedString(forLanguageCode: language)?.capitalized ?? language)
        }

        switch intent.sort {
        case .popular:
            query.sort = .popularity
        case .bestRated:
            query.sort = .bestRated
        case .newest:
            query.sort = .newest
        }

        // Ordenar por nota sem mínimo de votos traz filmes obscuros com uma avaliação 10.
        if query.sort == .bestRated || query.minimumVoteAverage != nil {
            query.minimumVoteCount = 200
        }

        guard !summary.isEmpty || query.sort != .popularity else {
            throw MovieQueryInterpreterError.notUnderstood
        }
        return InterpretedMovieQuery(discover: query, summary: summary)
    }

    // MARK: - Privado

    private func genre(named name: String) -> Genre? {
        let key = Self.normalized(name)
        return context.genres.first { Self.normalized($0.name) == key }
    }

    private func provider(named name: String) -> WatchProvider? {
        let key = Self.normalized(name)
        guard !key.isEmpty else { return nil }
        // Igualdade primeiro; depois prefixo ("Prime" → "Amazon Prime Video" não, mas "Netflix" → "Netflix Standard with Ads" sim).
        return context.watchProviders.first { Self.normalized($0.name) == key }
            ?? context.watchProviders.first { Self.normalized($0.name).hasPrefix(key) }
            ?? context.watchProviders.first { Self.normalized($0.name).contains(key) }
    }

    private func yearRange(from: Int?, to: Int?) -> ClosedRange<Int>? {
        switch (from, to) {
        case let (from?, to?):
            min(from, to)...max(from, to)
        case let (from?, nil):
            from...Calendar(identifier: .gregorian).component(.year, from: context.today)
        case let (nil, to?):
            1900...to
        case (nil, nil):
            nil
        }
    }

    /// "1994", "1990–1999" ou "≤ 1999" quando o usuário só deu o limite final.
    private static func label(for years: ClosedRange<Int>, openStart: Bool) -> String {
        if openStart { return "≤ \(years.upperBound)" }
        return years.count == 1 ? "\(years.lowerBound)" : "\(years.lowerBound)–\(years.upperBound)"
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func date(year: Int, month: Int, day: Int) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}
