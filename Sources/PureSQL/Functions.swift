//
//  Functions.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/6/26.
//

import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// The implementations of the user defined functions declared in the config.
/// The generated database will create a `Functions` struct conforming to this
/// if any functions are declared.
public protocol Functions: Sendable {
    /// Every function to register on each connection.
    var definitions: [FunctionDefinition] { get }
}

/// The default type for functions when the database has none.
public struct NoFunctions: Functions {
    public init() {}

    public var definitions: [FunctionDefinition] { [] }
}

/// A scalar function that is registered on each SQLite connection.
public struct FunctionDefinition: Sendable {
    public let name: String
    /// The number of arguments, `-1` if variadic.
    public let argumentCount: Int32
    public let isDeterministic: Bool
    let body: @Sendable (FunctionArguments) throws -> any DatabasePrimitive

    public init(
        name: String,
        argumentCount: Int32,
        isDeterministic: Bool,
        body: @escaping @Sendable (FunctionArguments) throws -> any DatabasePrimitive
    ) {
        self.name = name
        self.argumentCount = argumentCount
        self.isDeterministic = isDeterministic
        self.body = body
    }
}

/// The arguments a function was called with.
/// Only valid for the duration of the function call.
public struct FunctionArguments {
    private let values: UnsafeMutablePointer<OpaquePointer?>?
    public let count: Int

    init(values: UnsafeMutablePointer<OpaquePointer?>?, count: Int32) {
        self.values = values
        self.count = Int(count)
    }

    /// Decodes the argument at the `index`
    public func value<Value: DatabasePrimitive>(
        at index: Int,
        as type: Value.Type = Value.self
    ) throws(SQLError) -> Value {
        guard index < count, let value = values?[index] else {
            throw .noMoreColumns
        }

        return try Value(sqliteValue: value)
    }

    /// Decodes every argument from `index` onward. Used for variadic functions.
    public func values<Value: DatabasePrimitive>(
        startingAt index: Int,
        as type: Value.Type = Value.self
    ) throws(SQLError) -> [Value] {
        guard index < count else { return [] }

        var result: [Value] = []
        result.reserveCapacity(count - index)

        for argumentIndex in index..<count {
            try result.append(value(at: argumentIndex))
        }

        return result
    }
}

/// Retained as the function's user data so the C callback can reach the Swift closure.
final class FunctionBox {
    let definition: FunctionDefinition

    init(_ definition: FunctionDefinition) {
        self.definition = definition
    }

    func call(
        context: OpaquePointer?,
        argumentCount: Int32,
        values: UnsafeMutablePointer<OpaquePointer?>?
    ) {
        guard let context else { return }

        do {
            let arguments = FunctionArguments(values: values, count: argumentCount)
            let result = try definition.body(arguments)
            result.setResult(in: context)
        } catch {
            sqlite3_result_error(context, "\(definition.name): \(error)", -1)
        }
    }
}

extension SQLiteConnection {
    /// Registers the function so it can be called from SQL on this connection.
    func register(function: FunctionDefinition) throws(SQLError) {
        let box = Unmanaged.passRetained(FunctionBox(function)).toOpaque()
        let flags = function.isDeterministic
            ? SQLITE_UTF8 | SQLITE_DETERMINISTIC
            : SQLITE_UTF8

        // SQLite calls the destroy callback on failure too, so the box never leaks.
        try throwing(
            sqlite3_create_function_v2(
                sqliteConnection,
                function.name,
                function.argumentCount,
                flags,
                box,
                { context, argumentCount, values in
                    guard let context, let box = sqlite3_user_data(context) else { return }
                    Unmanaged<FunctionBox>.fromOpaque(box)
                        .takeUnretainedValue()
                        .call(context: context, argumentCount: argumentCount, values: values)
                },
                nil,
                nil,
                { box in
                    guard let box else { return }
                    Unmanaged<FunctionBox>.fromOpaque(box).release()
                }
            ),
            connection: sqliteConnection
        )
    }
}
