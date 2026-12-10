import Foundation
import MovieDomain

/// Transforma um pedido em linguagem natural ("suspense curto dos anos 90 na Netflix")
/// em filtros do `discover`.
///
/// A ViewModel conhece só este protocolo; a implementação com o modelo da Apple fica em
/// `FoundationModelsMovieQueryInterpreter`, e testes/previews podem usar um stub.
nonisolated protocol MovieQueryInterpreter: Sendable {
    /// Se o interpretador pode ser usado neste aparelho agora.
    var availability: MovieQueryInterpreterAvailability { get }

    /// Detalhes crus do sistema (disponibilidade, idiomas), exibidos só em builds de debug.
    var diagnostics: String { get }

    func interpret(_ request: String, context: MovieQueryContext) async throws -> InterpretedMovieQuery
}

nonisolated enum MovieQueryInterpreterAvailability: Equatable, Sendable {
    case available
    /// Aparelho sem suporte à Apple Intelligence.
    case deviceNotEligible
    /// Apple Intelligence desligada nos Ajustes.
    case appleIntelligenceDisabled
    /// Modelo ainda sendo baixado ou preparado.
    case modelNotReady
    case unavailable
}

/// O que o interpretador precisa saber do catálogo para converter nomes em IDs.
nonisolated struct MovieQueryContext: Sendable {
    var genres: [Genre]
    var watchProviders: [WatchProvider]
    var language: String?
    /// Usado para entender "este ano", "recentes" etc.
    var today: Date = .now
}

/// Resultado da interpretação: a busca pronta e um resumo do que foi entendido.
nonisolated struct InterpretedMovieQuery: Equatable, Sendable {
    var discover: MovieDiscoverQuery
    /// Rótulos curtos exibidos como chips ("Suspense", "1990–1999", "Netflix"...),
    /// para o usuário conferir o que o modelo entendeu.
    var summary: [String]
}

nonisolated enum MovieQueryInterpreterError: Error, Equatable {
    case unavailable(MovieQueryInterpreterAvailability)
    /// O pedido não tem relação com filmes ou não gerou nenhum filtro.
    case notUnderstood
    /// Conteúdo bloqueado pelas proteções do modelo.
    case refused
    case failed(String)
}

/// Usado em sistemas sem Foundation Models (antes do iOS 26): o modo IA mostra o aviso de indisponível.
nonisolated struct UnavailableMovieQueryInterpreter: MovieQueryInterpreter {
    var availability: MovieQueryInterpreterAvailability { .deviceNotEligible }
    var diagnostics: String { "Foundation Models indisponível (iOS < 26)" }

    func interpret(_ request: String, context: MovieQueryContext) async throws -> InterpretedMovieQuery {
        throw MovieQueryInterpreterError.unavailable(availability)
    }
}
