//
//  DatabasePrimitive.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/9/24.
//

import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

@usableFromInline let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A type that is mapped directly to a SQLite type.
///
/// You **should not** be conforming any of your types to this directly.
/// It will have no effect. For custom type conversion see `DatabasePrimitiveConvertible`
public protocol DatabasePrimitive: RowDecodable, FunctionResolvable {
    /// This value as an `ANY`
    var sqlAny: SQLAny? { get }
    
    /// Initialize from the row at the column `index`
    init(from cursor: OpaquePointer, at index: Int32) throws(SQLError)
    
    /// Initializes self using the `adapter`
    init<Adapter: DatabaseValueAdapter>(
        value: Adapter.Value,
        into adapter: Adapter
    ) throws(SQLError)
    
    /// Initialize from a function argument (`sqlite3_value`)
    init(sqliteValue value: OpaquePointer) throws(SQLError)
    
    /// Bind self to the statement at the given parameter index
    func bind(to statement: OpaquePointer, at index: Int32) throws(SQLError)
    
    /// Sets self as the result of a function call (`sqlite3_context`)
    func setResult(in context: OpaquePointer)
    
    /// Decode self using the `adapter`
    func decode<Adapter: DatabaseValueAdapter>(
        from adapter: Adapter
    ) throws(SQLError) -> Adapter.Value
}

public extension DatabasePrimitive {
    init(row: borrowing Row, startingAt start: Int32) throws(SQLError) {
        self = try row.value(at: start)
    }
}

extension String: DatabasePrimitive {
    /// A `NULL` will be decoded as an empty string, matching SQLite's own conversion.
    @inlinable public init(from cursor: OpaquePointer, at index: Int32) throws(SQLError) {
        guard let ptr = sqlite3_column_text(cursor, index) else {
            self = ""
            return
        }

        // Must be called after `sqlite3_column_text` so the length is of the UTF-8 text
        let count = Int(sqlite3_column_bytes(cursor, index))
        self = String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
    }
    
    /// A `NULL` will be decoded as an empty string, matching SQLite's own conversion.
    @inlinable public init(sqliteValue value: OpaquePointer) throws(SQLError) {
        guard let ptr = sqlite3_value_text(value) else {
            self = ""
            return
        }
        
        // Must be called after `sqlite3_value_text` so the length is of the UTF-8 text
        let count = Int(sqlite3_value_bytes(value))
        self = String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
    }
    
    @inlinable public func setResult(in context: OpaquePointer) {
        sqlite3_result_text(context, self, Int32(utf8.count), SQLITE_TRANSIENT)
    }

    @inlinable public func bind(to statement: OpaquePointer, at index: Int32) throws(SQLError) {
        sqlite3_bind_text(statement, index, self, Int32(utf8.count), SQLITE_TRANSIENT)
    }
    
    @inlinable public init<Adapter: DatabaseValueAdapter>(
        value: Adapter.Value,
        into adapter: Adapter
    ) throws(SQLError) {
        self = try adapter.encodeToString(value: value)
    }
    
    @inlinable public func decode<Adapter: DatabaseValueAdapter>(
        from adapter: Adapter
    ) throws(SQLError) -> Adapter.Value {
        try adapter.decode(from: self)
    }
    
    @inlinable public var sqlAny: SQLAny? { .string(self) }
}

extension Int: DatabasePrimitive {
    @inlinable public init(from cursor: OpaquePointer, at index: Int32) throws(SQLError) {
        self = Int(sqlite3_column_int64(cursor, index))
    }
    
    @inlinable public init(sqliteValue value: OpaquePointer) throws(SQLError) {
        // SQLite gives 0 for `NULL`
        self = Int(sqlite3_value_int64(value))
    }
    
    @inlinable public func setResult(in context: OpaquePointer) {
        sqlite3_result_int64(context, Int64(self))
    }

    @inlinable public func bind(to statement: OpaquePointer, at index: Int32) throws(SQLError) {
        sqlite3_bind_int64(statement, index, Int64(self))
    }
    
    @inlinable public init<Adapter: DatabaseValueAdapter>(
        value: Adapter.Value,
        into adapter: Adapter
    ) throws(SQLError) {
        self = try adapter.encodeToInt(value: value)
    }
    
    @inlinable public func decode<Adapter: DatabaseValueAdapter>(
        from adapter: Adapter
    ) throws(SQLError) -> Adapter.Value {
        try adapter.decode(from: self)
    }
    
    @inlinable public var sqlAny: SQLAny? { .int(self) }
}

extension Double: DatabasePrimitive {
    @inlinable public init(from cursor: OpaquePointer, at index: Int32) throws(SQLError) {
        self = sqlite3_column_double(cursor, index)
    }
    
    @inlinable public init(sqliteValue value: OpaquePointer) throws(SQLError) {
        // SQLite gives 0.0 for `NULL`
        self = sqlite3_value_double(value)
    }
    
    @inlinable public func setResult(in context: OpaquePointer) {
        sqlite3_result_double(context, self)
    }

    @inlinable public func bind(to statement: OpaquePointer, at index: Int32) throws(SQLError) {
        sqlite3_bind_double(statement, index, self)
    }
    
    @inlinable public init<Adapter: DatabaseValueAdapter>(
        value: Adapter.Value,
        into adapter: Adapter
    ) throws(SQLError) {
        self = try adapter.encodeToDouble(value: value)
    }
    
    @inlinable public func decode<Adapter: DatabaseValueAdapter>(
        from adapter: Adapter
    ) throws(SQLError) -> Adapter.Value {
        try adapter.decode(from: self)
    }
    
    @inlinable public var sqlAny: SQLAny? { .double(self) }
}

extension Data: DatabasePrimitive {
    /// A `NULL` or zero length blob will be decoded as empty data.
    @inlinable public init(from cursor: OpaquePointer, at index: Int32) throws(SQLError) {
        // Must get the blob before the length
        guard let bytes = sqlite3_column_blob(cursor, index) else {
            self = Data()
            return
        }
        
        self = Data(bytes: bytes, count: Int(sqlite3_column_bytes(cursor, index)))
    }
    
    /// A `NULL` or zero length blob will be decoded as empty data.
    @inlinable public init(sqliteValue value: OpaquePointer) throws(SQLError) {
        // Must get the blob before the length
        guard let bytes = sqlite3_value_blob(value) else {
            self = Data()
            return
        }
        
        self = Data(bytes: bytes, count: Int(sqlite3_value_bytes(value)))
    }
    
    @inlinable public func setResult(in context: OpaquePointer) {
        withUnsafeBytes {
            sqlite3_result_blob(context, $0.baseAddress, CInt($0.count), SQLITE_TRANSIENT)
        }
    }

    @inlinable public func bind(to statement: OpaquePointer, at index: Int32) throws(SQLError) {
        _ = withUnsafeBytes {
            sqlite3_bind_blob(statement, index, $0.baseAddress, CInt($0.count), SQLITE_TRANSIENT)
        }
    }
    
    @inlinable public init<Adapter: DatabaseValueAdapter>(
        value: Adapter.Value,
        into adapter: Adapter
    ) throws(SQLError) {
        self = try adapter.encodeToData(value: value)
    }
    
    @inlinable public func decode<Adapter: DatabaseValueAdapter>(
        from adapter: Adapter
    ) throws(SQLError) -> Adapter.Value {
        try adapter.decode(from: self)
    }
    
    @inlinable public var sqlAny: SQLAny? { .data(self) }
}

extension Optional: FunctionResolvable where Wrapped: DatabasePrimitive {}

extension Optional: DatabasePrimitive where Wrapped: DatabasePrimitive {
    @inlinable public init(from cursor: OpaquePointer, at index: Int32) throws(SQLError) {
        if sqlite3_column_type(cursor, index) == SQLITE_NULL {
            self = nil
        } else {
            self = try Wrapped(from: cursor, at: index)
        }
    }
    
    @inlinable public init(sqliteValue value: OpaquePointer) throws(SQLError) {
        if sqlite3_value_type(value) == SQLITE_NULL {
            self = nil
        } else {
            self = try Wrapped(sqliteValue: value)
        }
    }
    
    @inlinable public func setResult(in context: OpaquePointer) {
        if let value = self {
            value.setResult(in: context)
        } else {
            sqlite3_result_null(context)
        }
    }

    @inlinable public func bind(to statement: OpaquePointer, at index: Int32) throws(SQLError) {
        if let value = self {
            try value.bind(to: statement, at: index)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }
    
    @inlinable public init<Adapter: DatabaseValueAdapter>(
        value: Adapter.Value,
        into adapter: Adapter
    ) throws(SQLError) {
        self = try .some(Wrapped(value: value, into: adapter))
    }
    
    @inlinable public func decode<Adapter: DatabaseValueAdapter>(
        from adapter: Adapter
    ) throws(SQLError) -> Adapter.Value {
        guard let value = self else {
            assertionFailure("Upstream did not perform nil check")
            throw .unexpectedNil
        }
        return try value.decode(from: adapter)
    }
    
    @inlinable public var sqlAny: SQLAny? {
        self?.sqlAny
    }
}
