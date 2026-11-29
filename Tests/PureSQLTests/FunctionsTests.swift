//
//  FunctionsTests.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/6/26.
//

import Foundation
@testable import PureSQL
import Testing

@Suite
struct FunctionsTests {
    struct FunctionError: Error, CustomStringConvertible {
        var description: String { "bad input" }
    }

    let reverse = FunctionDefinition(name: "reverse", argumentCount: 1, isDeterministic: true) { arguments in
        try String(arguments.value(at: 0, as: String.self).reversed())
    }

    @Test func calledFromQuery() async throws {
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [reverse])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT reverse('abc')", transaction: tx).fetchOne(of: String.self)
        }

        #expect(result == "cba")
    }

    @Test func isCaseInsensitive() async throws {
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [reverse])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT REVERSE('abc')", transaction: tx).fetchOne(of: String.self)
        }

        #expect(result == "cba")
    }

    @Test func availableToMigrations() async throws {
        let pool = try ConnectionPool(
            path: ":memory:",
            limit: 1,
            migrations: [
                "CREATE TABLE foo (bar TEXT, baz TEXT)",
                "CREATE TRIGGER rev AFTER INSERT ON foo BEGIN UPDATE foo SET baz = reverse(NEW.bar) WHERE rowid = NEW.rowid; END",
            ],
            functions: [reverse]
        )

        let result = try await pool.begin(.write) { tx in
            try Statement("INSERT INTO foo (bar) VALUES ('abc')", transaction: tx).step()
            return try Statement("SELECT baz FROM foo", transaction: tx).fetchOne(of: String.self)
        }

        #expect(result == "cba")
    }

    @Test func registeredOnEveryConnection() async throws {
        let path = FileManager.default.temporaryDirectory
            .appending(component: "\(UUID().uuidString).db")
            .path
        defer { try? FileManager.default.removeItem(atPath: path) }

        let pool = try ConnectionPool(path: path, limit: 3, migrations: [], functions: [reverse])

        // Hold connections open concurrently so the pool has to make new ones.
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    try await pool.beginNoCommit(.read) { tx in
                        try await Task.sleep(for: .milliseconds(20))
                        return try Statement("SELECT reverse('abc')", transaction: tx).fetchOne(of: String.self)
                    }
                }
            }

            for try await result in group {
                #expect(result == "cba")
            }
        }
    }

    @Test func nullableArgumentsAndResult() async throws {
        let orEmpty = FunctionDefinition(name: "or_empty", argumentCount: 1, isDeterministic: true) { arguments in
            let value = try arguments.value(at: 0, as: String?.self)
            return value == "" ? nil : value ?? ""
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [orEmpty])

        let (fromNull, fromEmpty) = try await pool.begin(.read) { tx in
            let fromNull: String? = try Statement("SELECT or_empty(NULL)", transaction: tx).fetchOne(of: String?.self)
            let fromEmpty: String? = try Statement("SELECT or_empty('')", transaction: tx).fetchOne(of: String?.self)
            return (fromNull, fromEmpty)
        }

        #expect(fromNull == "")
        #expect(fromEmpty == nil)
    }

    @Test func variadicArguments() async throws {
        let sum = FunctionDefinition(name: "sum_all", argumentCount: -1, isDeterministic: true) { arguments in
            try arguments.values(startingAt: 0, as: Int.self).reduce(0, +)
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [sum])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT sum_all(1, 2, 3, 4)", transaction: tx).fetchOne(of: Int.self)
        }

        #expect(result == 10)
    }

    @Test func allPrimitiveTypesRoundTrip() async throws {
        let identity = FunctionDefinition(name: "identity", argumentCount: 1, isDeterministic: true) { arguments in
            try arguments.value(at: 0, as: SQLAny.self)
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [identity])

        let values = try await pool.begin(.read) { tx in
            try [
                Statement("SELECT identity(1)", transaction: tx).fetchOne(of: SQLAny.self),
                Statement("SELECT identity(1.5)", transaction: tx).fetchOne(of: SQLAny.self),
                Statement("SELECT identity('a')", transaction: tx).fetchOne(of: SQLAny.self),
                Statement("SELECT identity(x'0102')", transaction: tx).fetchOne(of: SQLAny.self),
            ]
        }

        #expect(values == [.int(1), .double(1.5), .string("a"), .data(Data([1, 2]))])
    }

    @Test func thrownErrorFailsTheQuery() async throws {
        let fails = FunctionDefinition(name: "fails", argumentCount: 0, isDeterministic: false) { _ in
            throw FunctionError()
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [fails])

        await #expect {
            try await pool.begin(.read) { tx in
                try Statement("SELECT fails()", transaction: tx).fetchOne(of: Int.self)
            }
        } throws: { error in
            guard case let .sqlite(_, message) = error as? SQLError else { return false }
            return message?.contains("fails: bad input") == true
        }
    }
}
