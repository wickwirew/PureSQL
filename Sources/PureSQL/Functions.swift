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
    /// Decodes the arguments, calls the function and sets the result on the context
    let invoke: @Sendable (FunctionArguments, OpaquePointer) throws -> Void

    /// Each parameter is decoded from the SQL arguments in order. Use a
    /// `VariadicArguments` as the last parameter to accept any number of trailing arguments.
    public init<each Argument: FunctionResolvable, Result: DatabasePrimitive>(
        name: String,
        isDeterministic: Bool = false,
        _ body: @escaping @Sendable (repeat borrowing each Argument) throws -> Result
    ) {
        var count: Int32 = 0
        var isVariadic = false

        for argument in repeat (each Argument).self {
            precondition(!isVariadic, "A variadic argument must be the last parameter")
            isVariadic = argument.isVariadic
            count += 1
        }

        self.name = name
        self.argumentCount = isVariadic ? -1 : count
        self.isDeterministic = isDeterministic
        self.invoke = { arguments, context in
            var index = 0
            let result = try body(repeat (each Argument).resolve(from: arguments, at: &index))
            result.setResult(in: context)
        }
    }
}

/// A type that can be decoded from the arguments of a function call.
public protocol FunctionResolvable {
    /// Whether this consumes every remaining argument
    static var isVariadic: Bool { get }

    /// Decodes self starting at `index`, advancing it past every argument used
    static func resolve(from arguments: FunctionArguments, at index: inout Int) throws(SQLError) -> Self
}

extension FunctionResolvable {
    public static var isVariadic: Bool { false }
}

extension DatabasePrimitive {
    @inlinable public static func resolve(
        from arguments: FunctionArguments,
        at index: inout Int
    ) throws(SQLError) -> Self {
        defer { index += 1 }
        return try arguments[index]
    }
}

/// The arguments a function was called with.
/// Only valid for the duration of the function call.
public struct FunctionArguments {
    @usableFromInline let values: UnsafeMutablePointer<OpaquePointer?>?
    public let count: Int

    init(values: UnsafeMutablePointer<OpaquePointer?>?, count: Int32) {
        self.values = values
        self.count = Int(count)
    }

    /// Decodes the argument at the `index`
    @inlinable public subscript<Value: DatabasePrimitive>(
        index: Int,
        as type: Value.Type = Value.self
    ) -> Value {
        get throws(SQLError) {
            guard index < count, let value = values?[index] else {
                throw .noMoreColumns
            }

            return try Value(sqliteValue: value)
        }
    }
}

/// The trailing arguments of a variadic function. Each one is only
/// decoded when accessed. Only valid for the duration of the function call.
public struct VariadicArguments<Element: DatabasePrimitive>: FunctionResolvable {
    @usableFromInline let arguments: FunctionArguments
    @usableFromInline let start: Int

    public static var isVariadic: Bool { true }

    public var count: Int { arguments.count - start }

    public var isEmpty: Bool { count == 0 }

    public static func resolve(
        from arguments: FunctionArguments,
        at index: inout Int
    ) throws(SQLError) -> VariadicArguments {
        let start = min(index, arguments.count)
        index = arguments.count
        return VariadicArguments(arguments: arguments, start: start)
    }

    @inlinable public subscript(index: Int) -> Element {
        get throws(SQLError) {
            guard index >= 0, index < count else { throw .noMoreColumns }
            return try arguments[start + index]
        }
    }

    /// The first element matching the `predicate`. Stops decoding once found.
    public func first(where predicate: (Element) throws -> Bool) throws -> Element? {
        for index in 0..<count {
            let element = try self[index]

            if try predicate(element) {
                return element
            }
        }

        return nil
    }

    public func forEach(_ body: (Element) throws -> Void) throws {
        for index in 0..<count {
            try body(self[index])
        }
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
            try definition.invoke(arguments, context)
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
