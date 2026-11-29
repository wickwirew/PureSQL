//
//  CustomFunction.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/6/26.
//

import Foundation

/// A user defined function declared in the config. The compiler only
/// knows its signature, the implementation is supplied at runtime.
public struct CustomFunction: Codable, Sendable, Equatable {
    public let name: String
    public let params: [TypeName]
    public let returns: TypeName
    /// Whether the function always returns the same output for the same input.
    /// Lets SQLite use it in indexes and optimize calls.
    public let isDeterministic: Bool
    /// Whether the last parameter can be repeated indefinitely.
    public let isVariadic: Bool
    /// Whether it can be called from migrations. Once it is, the
    /// function should never change or be removed.
    public let isAllowedInMigrations: Bool

    /// A SQLite storage type with an optional `?` suffix for nullability. e.g. `TEXT?`
    public struct TypeName: Codable, Sendable, Equatable, CustomStringConvertible {
        public let name: String
        public let isOptional: Bool

        public init?(_ description: String) {
            let trimmed = description.trimmingCharacters(in: .whitespaces)
            let isOptional = trimmed.hasSuffix("?")
            let name = (isOptional ? String(trimmed.dropLast()) : trimmed).uppercased()

            guard Type.validTypeNames.contains(name[...]) else { return nil }

            self.name = name
            self.isOptional = isOptional
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let description = try container.decode(String.self)

            guard let typeName = TypeName(description) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid type '\(description)'. Expected one of TEXT, INTEGER, INT, REAL, BLOB or ANY, optionally followed by '?'"
                )
            }

            self = typeName
        }

        public var description: String {
            isOptional ? "\(name)?" : name
        }

        var type: Type {
            let nominal: Type = .nominal(name[...])
            return isOptional ? .optional(nominal) : nominal
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(description)
        }
    }

    public enum ValidationError: Error, CustomStringConvertible, Equatable {
        case invalidName(String)
        case reservedName(String)
        case duplicate(String)
        case shadowsBuiltin(String)
        case variadicWithoutParameters(String)

        public var description: String {
            switch self {
            case .invalidName(let name):
                "Function name '\(name)' must only contain letters, numbers and underscores and cannot start with a number"
            case .reservedName(let name):
                "Function name '\(name)' is reserved by the generated Swift code"
            case .duplicate(let name):
                "Function '\(name)' is defined more than once"
            case .shadowsBuiltin(let name):
                "Function '\(name)' has the same name as a builtin SQLite function"
            case .variadicWithoutParameters(let name):
                "Variadic function '\(name)' must have at least one parameter"
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case params
        case returns
        case isDeterministic = "deterministic"
        case isVariadic = "variadic"
        case isAllowedInMigrations = "allowInMigrations"
    }

    /// Names that would produce invalid Swift in the generated `Functions` struct, even escaped
    private static let reservedNames: Set<String> = ["self", "definitions"]

    public init(
        name: String,
        params: [TypeName],
        returns: TypeName,
        isDeterministic: Bool = false,
        isVariadic: Bool = false,
        isAllowedInMigrations: Bool = false
    ) {
        self.name = name
        self.params = params
        self.returns = returns
        self.isDeterministic = isDeterministic
        self.isVariadic = isVariadic
        self.isAllowedInMigrations = isAllowedInMigrations
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.params = try container.decodeIfPresent([TypeName].self, forKey: .params) ?? []
        self.returns = try container.decode(TypeName.self, forKey: .returns)
        self.isDeterministic = try container.decodeIfPresent(Bool.self, forKey: .isDeterministic) ?? false
        self.isVariadic = try container.decodeIfPresent(Bool.self, forKey: .isVariadic) ?? false
        self.isAllowedInMigrations = try container.decodeIfPresent(Bool.self, forKey: .isAllowedInMigrations) ?? false
    }

    /// The type signature used during type checking
    var signature: Function {
        Function(
            params: params.map(\.type),
            returning: returns.type,
            variadic: isVariadic
        )
    }

    /// Key used for lookups. SQLite function names are case insensitive.
    var lookupName: Substring {
        name.lowercased()[...]
    }

    /// Custom functions can change, so make sure they are only used where that is safe
    func usageDiagnostics(
        in context: CompilationContext,
        requiresDeterministic: Bool,
        at location: SourceLocation
    ) -> Diagnostics {
        var diagnostics = Diagnostics()

        if context == .migrations && !isAllowedInMigrations {
            diagnostics.add(.customFunctionNotAllowedInMigrations(name, at: location))
        }

        if requiresDeterministic && !isDeterministic {
            diagnostics.add(.customFunctionMustBeDeterministic(name, at: location))
        }

        return diagnostics
    }

    /// Non optional parameters cannot be given a value that might be `NULL`.
    /// At runtime a `NULL` is converted to a default value, so this keeps
    /// that from silently happening for any SQL we compiled.
    func nullabilityDiagnostics(
        arguments: [any ExprSyntax],
        types: [Type]
    ) -> Diagnostics {
        var diagnostics = Diagnostics()

        for (index, (argument, type)) in zip(arguments, types).enumerated() {
            guard type.isOptional, let param = param(at: index), !param.isOptional else { continue }
            diagnostics.add(.customFunctionArgumentMayBeNull(name, param: param, at: argument.location))
        }

        return diagnostics
    }

    /// The parameter the argument at the `index` is passed to
    private func param(at index: Int) -> TypeName? {
        if index < params.count {
            return params[index]
        }

        return isVariadic ? params.last : nil
    }

    func validate() throws(ValidationError) {
        guard let first = name.first,
              !first.isNumber,
              name.allSatisfy(identifierCharacters.contains) else {
            throw .invalidName(name)
        }

        guard !Self.reservedNames.contains(name) else {
            throw .reservedName(name)
        }

        guard Builtins.functions[lookupName] == nil else {
            throw .shadowsBuiltin(name)
        }

        guard !isVariadic || !params.isEmpty else {
            throw .variadicWithoutParameters(name)
        }
    }
}
