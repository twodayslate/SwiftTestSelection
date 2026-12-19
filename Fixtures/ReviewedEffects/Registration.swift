// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing

struct Flag: SuiteTrait {
    let value: Int
}

func seed() -> Int { 4 }
func flag() -> Int { seed() }

@Suite(Flag(value: flag()))
struct Registered {
    @Test func check() { #expect(true) }
}
