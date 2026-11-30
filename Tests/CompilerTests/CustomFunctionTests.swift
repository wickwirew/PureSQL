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

    @Test(arguments: ["join_all(1)", "join_all()"])
    func variadicWithTooFewArgumentsIsAnError(source: String) throws {
        let result = try check(source)
        #expect(!result.diagnostics.isEmpty)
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

    @Test(arguments: ["self", "definitions"])
    func reservedNames(name: String) {
        var schema = Schema()
        #expect(throws: CustomFunction.ValidationError.reservedName(name)) {
            try schema.add(function: CustomFunction(name: name, params: [], returns: .text))
        }
    }

    @Test func keywordNamesAreEscaped() throws {
        var compiler = Compiler()
        try compiler.schema.add(function: CustomFunction(name: "default", params: [.text], returns: .text))
        try compiler.schema.add(function: CustomFunction(name: "plain", params: [.text], returns: .text))

        let output = try SwiftLanguage(options: GenerationOptions(databaseName: "DB")).generate(
            migrations: [],
            queries: [],
            schema: compiler.schema
        )

        #expect(output.contains("let `default`: @Sendable (String) throws -> String"))
        #expect(output.contains("`default`: @escaping @Sendable (String) throws -> String"))
        #expect(output.contains("self.`default` = `default`"))
        #expect(output.contains("PureSQL.FunctionDefinition(name: \"default\", isDeterministic: false, `default`)"))
        #expect(output.contains("let plain: @Sendable (String) throws -> String"))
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

        let (migrations, migrationDiagnostics) = compiler.compile(migration: "CREATE TABLE foo (bar TEXT NOT NULL);")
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
                let join_all: @Sendable (Int, borrowing PureSQL.VariadicArguments<String>) throws -> String

                init(
                    levenshtein: @escaping @Sendable (String, String) throws -> Int,
                    nullable: @escaping @Sendable (String?) throws -> String?,
                    join_all: @escaping @Sendable (Int, borrowing PureSQL.VariadicArguments<String>) throws -> String
                ) {
                    self.levenshtein = levenshtein
                    self.nullable = nullable
                    self.join_all = join_all
                }

                var definitions: [PureSQL.FunctionDefinition] {
                    [
                        PureSQL.FunctionDefinition(name: "levenshtein", isDeterministic: true, levenshtein),
                        PureSQL.FunctionDefinition(name: "nullable", isDeterministic: false, nullable),
                        PureSQL.FunctionDefinition(name: "join_all", isDeterministic: false, join_all),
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

    @Test func notAllowedInMigrationsByDefault() {
        let messages = migrationDiagnostics(
            "CREATE TABLE foo (bar TEXT NOT NULL, dist INTEGER); UPDATE foo SET dist = levenshtein(bar, 'a');",
            functions: [levenshtein]
        )

        #expect(messages == [
            "Function 'levenshtein' cannot be used in migrations since its implementation can change but migrations cannot. Set 'allowInMigrations: true' on the function if it will never change",
        ])
    }

    @Test(arguments: [
        "CREATE TRIGGER t AFTER INSERT ON foo BEGIN UPDATE foo SET dist = levenshtein(bar, 'a'); END;",
        "CREATE VIEW v AS SELECT levenshtein(bar, 'a') AS d FROM foo;",
    ])
    func notAllowedInSchemaDefinedInMigrations(source: String) {
        let messages = migrationDiagnostics("CREATE TABLE foo (bar TEXT NOT NULL, dist INTEGER);" + source, functions: [levenshtein])
        #expect(messages.count == 1)
        #expect(messages.first?.contains("cannot be used in migrations") == true)
    }

    @Test func allowedInMigrationsWhenOptedIn() {
        let function = CustomFunction(
            name: "levenshtein",
            params: [.text, .text],
            returns: .integer,
            isAllowedInMigrations: true
        )

        let messages = migrationDiagnostics(
            "CREATE TABLE foo (bar TEXT NOT NULL, dist INTEGER); UPDATE foo SET dist = levenshtein(bar, 'a');",
            functions: [function]
        )

        #expect(messages.isEmpty)
    }

    @Test func allowedInQueries() throws {
        var compiler = Compiler()
        try compiler.schema.add(function: levenshtein)
        _ = compiler.compile(migration: "CREATE TABLE foo (bar TEXT NOT NULL);")

        let (_, diagnostics) = compiler.compile(queries: "SELECT levenshtein(bar, 'a') FROM foo;")

        #expect(diagnostics.isEmpty)
    }

    @Test(arguments: [
        "CREATE INDEX idx ON foo (lower_name(bar));",
        "CREATE INDEX idx ON foo (bar) WHERE lower_name(bar) = 'a';",
        "CREATE TABLE baz (qux TEXT GENERATED ALWAYS AS (lower_name('a')));",
        "CREATE TABLE baz (qux TEXT NOT NULL CHECK (lower_name(qux) = 'a'));",
        "CREATE TABLE baz (qux TEXT NOT NULL, CHECK (lower_name(qux) = 'a'));",
    ])
    func mustBeDeterministic(source: String) {
        let nonDeterministic = CustomFunction(
            name: "lower_name",
            params: [.text],
            returns: .text,
            isAllowedInMigrations: true
        )

        let messages = migrationDiagnostics("CREATE TABLE foo (bar TEXT NOT NULL);" + source, functions: [nonDeterministic])

        #expect(messages == [
            "Function 'lower_name' must be deterministic to be used in an index, generated column or CHECK constraint. Set 'deterministic: true' on the function",
        ])
    }

    @Test(arguments: [
        "CREATE INDEX idx ON foo (lower_name(bar));",
        "CREATE INDEX idx ON foo (bar) WHERE lower_name(bar) = 'a';",
        "CREATE TABLE baz (qux TEXT GENERATED ALWAYS AS (lower_name('a')));",
        "CREATE TABLE baz (qux TEXT NOT NULL CHECK (lower_name(qux) = 'a'));",
        "CREATE TABLE baz (qux TEXT NOT NULL, CHECK (lower_name(qux) = 'a'));",
    ])
    func deterministicIsAllowedEverywhere(source: String) {
        let deterministic = CustomFunction(
            name: "lower_name",
            params: [.text],
            returns: .text,
            isDeterministic: true,
            isAllowedInMigrations: true
        )

        let messages = migrationDiagnostics("CREATE TABLE foo (bar TEXT NOT NULL);" + source, functions: [deterministic])

        #expect(messages.isEmpty)
    }

    @Test(arguments: [
        "CREATE INDEX idx ON foo (bar COLLATE NOCASE);",
        "CREATE INDEX idx ON foo (json_extract(bar, '$.x'));",
        "CREATE INDEX idx ON foo (bar, dist DESC);",
    ])
    func indexExpressionsAreNotTypeChecked(source: String) {
        let messages = migrationDiagnostics("CREATE TABLE foo (bar TEXT, dist INTEGER);" + source, functions: [])
        #expect(messages.isEmpty)
    }

    @Test(arguments: [
        "CREATE INDEX idx ON foo (upper(lower_name(bar)));",
        "CREATE INDEX idx ON foo ((lower_name(bar) || 'a'));",
        "CREATE INDEX idx ON foo (CASE WHEN bar IS NULL THEN '' ELSE lower_name(bar) END);",
        "CREATE INDEX idx ON foo (CAST(lower_name(bar) AS TEXT));",
    ])
    func nestedFunctionsInIndexAreChecked(source: String) {
        let nonDeterministic = CustomFunction(name: "lower_name", params: [.text], returns: .text)

        let messages = migrationDiagnostics("CREATE TABLE foo (bar TEXT);" + source, functions: [nonDeterministic])

        #expect(messages == [
            "Function 'lower_name' cannot be used in migrations since its implementation can change but migrations cannot. Set 'allowInMigrations: true' on the function if it will never change",
            "Function 'lower_name' must be deterministic to be used in an index, generated column or CHECK constraint. Set 'deterministic: true' on the function",
        ])
    }

    @Test(arguments: [
        "SELECT levenshtein(bar, 'a') FROM foo;",
        "SELECT levenshtein(NULL, 'a');",
        "SELECT levenshtein(nullif(baz, 'a'), 'a') FROM foo;",
    ])
    func nullableArgumentForNonOptionalParamIsAnError(source: String) throws {
        let messages = try queryDiagnostics(source)

        #expect(messages == [
            "Argument may be NULL but 'levenshtein' expects 'TEXT'. Use 'coalesce' or make the parameter optional ('TEXT?')",
        ])
    }

    @Test func nullableArgumentInVariadicTailIsAnError() throws {
        let messages = try queryDiagnostics("SELECT join_all(1, 'a', bar) FROM foo;")
        #expect(messages.count == 1)
        #expect(messages.first?.contains("'join_all' expects 'TEXT'") == true)
    }

    @Test(arguments: [
        "SELECT levenshtein(baz, 'a') FROM foo;",
        "SELECT levenshtein(coalesce(bar, ''), 'a') FROM foo;",
        "SELECT levenshtein(?, 'a');",
        "SELECT nullable(bar) FROM foo;",
        "SELECT nullable(NULL);",
    ])
    func nonNullOrOptionalParamsAreAllowed(source: String) throws {
        #expect(try queryDiagnostics(source).isEmpty)
    }

    @Test func defaultDoesNotNeedToBeDeterministic() {
        let now = CustomFunction(name: "now_ms", params: [], returns: .integer, isAllowedInMigrations: true)

        let messages = migrationDiagnostics(
            "CREATE TABLE foo (created INTEGER DEFAULT (now_ms()));",
            functions: [now]
        )

        #expect(messages.isEmpty)
    }

    @Test func decodesAllowInMigrations() throws {
        let yaml = """
        name: foo
        returns: TEXT
        allowInMigrations: true
        """

        let function = try YAMLDecoder().decode(CustomFunction.self, from: yaml)
        #expect(function.isAllowedInMigrations)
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
            pragmas: [],
            context: .queries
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

    private func queryDiagnostics(_ source: String) throws -> [String] {
        var compiler = Compiler()
        try compiler.schema.add(function: levenshtein)
        try compiler.schema.add(function: nullable)
        try compiler.schema.add(function: joinAll)
        _ = compiler.compile(migration: "CREATE TABLE foo (bar TEXT, baz TEXT NOT NULL);")

        return compiler.compile(queries: source).1.map(\.message)
    }

    private func migrationDiagnostics(_ source: String, functions: [CustomFunction]) -> [String] {
        var compiler = Compiler()

        for function in functions {
            #expect(throws: Never.self) { try compiler.schema.add(function: function) }
        }

        return compiler.compile(migration: source).1.map(\.message)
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
