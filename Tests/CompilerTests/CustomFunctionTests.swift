//
//  CustomFunctionTests.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/6/26.
//

import Foundation
import Testing
import Yams

@testable import Compiler

@Suite
struct CustomFunctionTests {
    let levenshtein = CustomFunction(
        name: "levenshtein",
        params: [.text, .text],
        returns: .integer,
        isDeterministic: true
    )

    let nullable = CustomFunction(
        name: "nullable",
        params: [.optionalText],
        returns: .optionalText
    )

    let joinAll = CustomFunction(
        name: "join_all",
        params: [.integer, .text],
        returns: .text,
        isVariadic: true
    )

    @Test func returnTypeIsInferred() throws {
        #expect(try check("levenshtein('a', 'b')").type == .integer)
    }

    @Test func lookupIsCaseInsensitive() throws {
        #expect(try check("LEVENSHTEIN('a', 'b')").type == .integer)
    }

    @Test func parameterTypesAreInferred() throws {
        let result = try check("levenshtein(?, 'b')")
        #expect(result.parameterTypes == [.text])
    }

    @Test func nullableParameterAndResult() throws {
        let result = try check("nullable(?)")
        #expect(result.type == .optional(.text))
        #expect(result.parameterTypes == [.optional(.text)])
    }

    @Test func variadicRepeatsLastParameter() throws {
        let result = try check("join_all(1, 'a', ?, ?)")
        #expect(result.type == .text)
        #expect(result.parameterTypes == [.text, .text])
        #expect(result.diagnostics.isEmpty)
    }

    @Test func unknownFunctionIsStillAnError() throws {
        let result = try check("not_a_function('a')")
        #expect(!result.diagnostics.isEmpty)
    }

    @Test(arguments: ["upper", "UPPER", "Coalesce"])
    func cannotShadowBuiltin(name: String) {
        var schema = Schema()
        #expect(throws: CustomFunction.ValidationError.shadowsBuiltin(name)) {
            try schema.add(function: CustomFunction(name: name, params: [.text], returns: .text))
        }
    }

    @Test func cannotDefineTwice() throws {
        var schema = Schema()
        try schema.add(function: levenshtein)

        let renamed = CustomFunction(name: "Levenshtein", params: [], returns: .integer)
        #expect(throws: CustomFunction.ValidationError.duplicate("Levenshtein")) {
            try schema.add(function: renamed)
        }
    }

    @Test(arguments: ["", "1abc", "foo-bar", "foo bar"])
    func invalidNames(name: String) {
        var schema = Schema()
        #expect(throws: CustomFunction.ValidationError.invalidName(name)) {
            try schema.add(function: CustomFunction(name: name, params: [], returns: .text))
        }
    }

    @Test func variadicNeedsParameters() {
        var schema = Schema()
        #expect(throws: CustomFunction.ValidationError.variadicWithoutParameters("empty")) {
            try schema.add(function: CustomFunction(name: "empty", params: [], returns: .text, isVariadic: true))
        }
    }

    @Test func decodesFromConfig() throws {
        let yaml = """
        queries: Queries
        migrations: Migrations
        functions:
          - name: levenshtein
            params: [TEXT, text]
            returns: INTEGER
            deterministic: true
          - name: nullable
            params: [TEXT?]
            returns: TEXT?
          - name: now_ms
            returns: INTEGER
        """

        let config = try YAMLDecoder().decode(Config.self, from: yaml)

        #expect(config.functions == [
            levenshtein,
            nullable,
            CustomFunction(name: "now_ms", params: [], returns: .integer),
        ])
    }

    @Test func invalidTypeFailsToDecode() {
        let yaml = """
        name: foo
        params: [STRING]
        returns: TEXT
        """

        #expect(throws: DecodingError.self) {
            try YAMLDecoder().decode(CustomFunction.self, from: yaml)
        }
    }

    @Test func generatesFunctionsStruct() throws {
        var compiler = Compiler()
        try compiler.schema.add(function: levenshtein)
        try compiler.schema.add(function: nullable)
        try compiler.schema.add(function: joinAll)

        let (migrations, migrationDiagnostics) = compiler.compile(migration: "CREATE TABLE foo (bar TEXT);")
        let (queries, queryDiagnostics) = compiler.compile(
            queries: "distance: SELECT levenshtein(bar, ?) AS distance FROM foo;"
        )
        #expect(migrationDiagnostics.isEmpty)
        #expect(queryDiagnostics.isEmpty)

        let output = try SwiftLanguage(options: GenerationOptions(databaseName: "DB")).generate(
            migrations: migrations.map(\.sanitizedSource),
            queries: [("Foo", queries)],
            schema: compiler.schema
        )

        let expected = """
            struct Functions: PureSQL.Functions {
                let levenshtein: @Sendable (String, String) throws -> Int
                let nullable: @Sendable (String?) throws -> String?
                let join_all: @Sendable (Int, [String]) throws -> String

                init(
                    levenshtein: @escaping @Sendable (String, String) throws -> Int,
                    nullable: @escaping @Sendable (String?) throws -> String?,
                    join_all: @escaping @Sendable (Int, [String]) throws -> String
                ) {
                    self.levenshtein = levenshtein
                    self.nullable = nullable
                    self.join_all = join_all
                }

                var definitions: [PureSQL.FunctionDefinition] {
                    [
                        PureSQL.FunctionDefinition(name: "levenshtein", argumentCount: 2, isDeterministic: true) { arguments in
                            try self.levenshtein(arguments.value(at: 0), arguments.value(at: 1))
                        },
                        PureSQL.FunctionDefinition(name: "nullable", argumentCount: 1, isDeterministic: false) { arguments in
                            try self.nullable(arguments.value(at: 0))
                        },
                        PureSQL.FunctionDefinition(name: "join_all", argumentCount: -1, isDeterministic: false) { arguments in
                            try self.join_all(arguments.value(at: 0), arguments.values(startingAt: 1))
                        },
                    ]
                }
            }
        """

        #expect(normalized(output).contains(normalized(expected)))
    }

    @Test func noFunctionsStructWhenNoneDefined() throws {
        var compiler = Compiler()
        let (migrations, _) = compiler.compile(migration: "CREATE TABLE foo (bar TEXT);")

        let output = try SwiftLanguage(options: GenerationOptions(databaseName: "DB")).generate(
            migrations: migrations.map(\.sanitizedSource),
            queries: [],
            schema: compiler.schema
        )

        #expect(!output.contains("Functions"))
    }

    struct Result {
        let type: Type
        let parameterTypes: [Type]
        let diagnostics: Diagnostics
    }

    private func check(_ source: String) throws -> Result {
        var schema = Schema()
        try schema.add(function: levenshtein)
        try schema.add(function: nullable)
        try schema.add(function: joinAll)

        let (expr, _) = try Parsers.parse(
            source: source,
            parser: { try Parsers.expr(state: &$0) }
        )

        var typeChecker = ExprTypeChecker(
            inferenceState: InferenceState(),
            env: Environment(),
            schema: schema,
            ctes: [:],
            pragmas: []
        )
        let type = typeChecker.typeCheck(expr)
        let parameterTypes = typeChecker.inferenceState
            .parameterSolutions(defaultIfTyVar: true)
            .sorted { $0.index < $1.index }
            .map(\.type)

        return Result(
            type: typeChecker.inferenceState.solution(for: type),
            parameterTypes: parameterTypes,
            diagnostics: typeChecker.diagnostics.merging(typeChecker.inferenceState.diagnostics)
        )
    }

    /// Strips indentation and blank lines so the comparison only checks the content
    private func normalized(_ source: String) -> String {
        source
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

extension CustomFunction.TypeName {
    static let text = CustomFunction.TypeName("TEXT")!
    static let optionalText = CustomFunction.TypeName("TEXT?")!
    static let integer = CustomFunction.TypeName("INTEGER")!
}
