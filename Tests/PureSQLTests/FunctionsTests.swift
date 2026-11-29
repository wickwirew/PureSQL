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

    let reverse = FunctionDefinition(name: "reverse", isDeterministic: true) { (value: String) in
        String(value.reversed())
    }

    @Test func argumentCountComesFromParameters() {
        let none = FunctionDefinition(name: "none") { 1 }
        let two = FunctionDefinition(name: "two") { (a: Int, b: String?) in a }
        let variadic = FunctionDefinition(name: "variadic") { (a: Int, rest: borrowing VariadicArguments<Int>) in a }

        #expect(none.argumentCount == 0)
        #expect(two.argumentCount == 2)
        #expect(variadic.argumentCount == -1)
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
        let orEmpty = FunctionDefinition(name: "or_empty", isDeterministic: true) { (value: String?) -> String? in
            value == "" ? nil : value ?? ""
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
        let sum = FunctionDefinition(name: "sum_all", isDeterministic: true) { (values: borrowing VariadicArguments<Int>) in
            var total = 0
            try values.forEach { total += $0 }
            return total
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [sum])

        let (all, none) = try await pool.begin(.read) { tx in
            let all = try Statement("SELECT sum_all(1, 2, 3, 4)", transaction: tx).fetchOne(of: Int.self)
            let none = try Statement("SELECT sum_all()", transaction: tx).fetchOne(of: Int.self)
            return (all, none)
        }

        #expect(all == 10)
        #expect(none == 0)
    }

    @Test func variadicAfterFixedArguments() async throws {
        let containsAny = FunctionDefinition(name: "contains_any") { (needle: String, haystack: borrowing VariadicArguments<String>) in
            try haystack.first { $0 == needle } != nil ? 1 : 0
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [containsAny])

        let (found, missing, empty) = try await pool.begin(.read) { tx in
            let found = try Statement("SELECT contains_any('b', 'a', 'b', 'c')", transaction: tx).fetchOne(of: Int.self)
            let missing = try Statement("SELECT contains_any('z', 'a', 'b')", transaction: tx).fetchOne(of: Int.self)
            let empty = try Statement("SELECT contains_any('z')", transaction: tx).fetchOne(of: Int.self)
            return (found, missing, empty)
        }

        #expect(found == 1)
        #expect(missing == 0)
        #expect(empty == 0)
    }

    @Test func variadicOnlyDecodesWhatIsAccessed() async throws {
        // `SQLAny` cannot decode a NULL so it would throw if it was reached
        let first = FunctionDefinition(name: "first_of") { (values: borrowing VariadicArguments<SQLAny>) in
            try values[0]
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [first])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT first_of(7, NULL)", transaction: tx).fetchOne(of: Int.self)
        }

        #expect(result == 7)
    }

    @Test func nullForNonOptionalArgumentsIsADefaultValue() async throws {
        let describe = FunctionDefinition(name: "describe") { (int: Int, double: Double, string: String, data: Data) in
            "\(int)|\(double)|\(string)|\(data.count)"
        }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [describe])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT describe(NULL, NULL, NULL, NULL)", transaction: tx).fetchOne(of: String.self)
        }

        #expect(result == "0|0.0||0")
    }

    @Test func emptyBlobArgumentIsEmptyData() async throws {
        let count = FunctionDefinition(name: "byte_count") { (data: Data) in data.count }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [count])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT byte_count(x'')", transaction: tx).fetchOne(of: Int.self)
        }

        #expect(result == 0)
    }

    @Test func stringsKeepEmbeddedNulAndUnicode() async throws {
        let identity = FunctionDefinition(name: "identity") { (value: String) in value }
        let pool = try ConnectionPool(path: ":memory:", limit: 1, migrations: [], functions: [identity])

        let result = try await pool.begin(.read) { tx in
            try Statement("SELECT identity('héllo 👋' || char(0) || 'after')", transaction: tx).fetchOne(of: String.self)
        }

        #expect(result == "héllo 👋\u{0}after")
    }

    @Test func allPrimitiveTypesRoundTrip() async throws {
        let identity = FunctionDefinition(name: "identity", isDeterministic: true) { (value: SQLAny) in value }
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
        let fails = FunctionDefinition(name: "fails") { () throws -> Int in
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
