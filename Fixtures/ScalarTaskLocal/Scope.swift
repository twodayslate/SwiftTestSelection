import Testing
enum Scope { @TaskLocal static var value = 0 }
struct Marker: TestTrait, SuiteTrait, TestScoping {
 var isRecursive: Bool { true }
 func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws {
  guard testCase != nil else { try await run(); return }
  try await forward(run)
 }
 private func forward(_ run: @Sendable () async throws -> Void) async throws {
  try await Scope.$value.withValue(1) { try await run() }
 }
}
@Suite(Marker()) struct Scoped { @Test func one() {} }
