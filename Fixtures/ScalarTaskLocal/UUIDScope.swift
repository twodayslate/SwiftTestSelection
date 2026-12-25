import Foundation
enum Scope { @TaskLocal static var value: UUID? }
struct Marker {
 func forward(_ run: @Sendable () async throws -> Void) async throws {
  try await Scope.$value.withValue(UUID()) { try await run() }
 }
}
