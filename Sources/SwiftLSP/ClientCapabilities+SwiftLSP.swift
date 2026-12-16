public import LanguageServerProtocol

extension ClientCapabilities {
    /// The capabilities Swift-LSP implements: UTF-16 positions, incremental
    /// document sync, semantic tokens (full, delta and range, relative
    /// format) with every standard type and modifier, published
    /// diagnostics, hierarchical document symbols for outlines, and quick-fix
    /// code actions with edits.
    public static var swiftLSP: ClientCapabilities {
        ClientCapabilities(
            textDocument: TextDocumentClientCapabilities(
                synchronization: .init(didSave: false),
                documentSymbol: .init(hierarchicalDocumentSymbolSupport: true),
                codeAction: .init(codeActionLiteralSupport: .init(codeActionKind: .init(valueSet: [.quickFix]))),
                publishDiagnostics: .init(),
                semanticTokens: .init(
                    requests: .init(range: .bool(true), full: .value(.init(delta: true))),
                    tokenTypes: SemanticTokenTypes.all.map(\.name),
                    tokenModifiers: SemanticTokenModifiers.all.compactMap(\.name),
                    formats: [.relative],
                    overlappingTokenSupport: false,
                    multilineTokenSupport: false
                )
            ),
            general: GeneralClientCapabilities(positionEncodings: [.utf16])
        )
    }
}
