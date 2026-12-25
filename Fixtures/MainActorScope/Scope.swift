func hook() {}
@MainActor func forward(_ run: @Sendable () async throws -> Void) async throws {
    defer { hook() }
    try await run()
}
