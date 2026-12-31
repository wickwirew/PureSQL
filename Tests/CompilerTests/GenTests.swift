//
//  GenTests.swift
//  PureSQL
//
//  Created by Wes Wickwire on 6/23/25.
//

import Testing
import Foundation

@testable import Compiler

@Suite
struct GenTests {
    @Test(arguments: [
        ("Swift", GenerationOptions(databaseName: "DB")),
        ("SwiftWithPattern", GenerationOptions(databaseName: "DB", tableNamePattern: "%@Record")),
        ("SwiftPublic", GenerationOptions(databaseName: "DB", isPublic: true)),
    ]) func generation(args: (outputFile: String, options: GenerationOptions)) throws {
        var compiler = Compiler()
        let migrations = try compiler.compile(migration: load(file: "Migrations"))
        let queries = try compiler.compile(queries: load(file: "Queries"))
        
        for diagnostics in migrations.1 {
            Issue.record(diagnostics)
        }
        
        for diagnostics in queries.1 {
            Issue.record(diagnostics)
        }
        
        guard migrations.1.isEmpty && queries.1.isEmpty else { return }
        
        let language = SwiftLanguage(options: args.options)
        let rawOutput = try language.generate(
            migrations: [migrations.0.map(\.sanitizedSource).joined(separator: "\n\n")],
            queries: [("Queries", queries.0)],
            schema: compiler.schema
        )

        let expected = try load(file: args.outputFile, ext: "output")
            .split(separator: "\n")
            .filter{ !$0.isEmpty }
        
        let output = rawOutput
            .split(separator: "\n")
            .filter{ !$0.isEmpty }
        
        for (expected, output) in zip(expected, output) {
            #expect(expected == output)
            
            if expected != output {
                break
            }
        }
        
        #expect(output.count == expected.count)
    }
    
    @Test func camelCaseIdentifiersLeaveSQLAndObservationNamesAlone() throws {
        var compiler = Compiler()
        let migration = "CREATE TABLE user_profile (user_id INTEGER PRIMARY KEY, display_name TEXT NOT NULL);"
        let (_, migrationDiagnostics) = compiler.compile(migration: migration)
        try #require(migrationDiagnostics.isEmpty)
        let (queries, diagnostics) = compiler.compile(queries: """
            listUsers:
            SELECT * FROM user_profile WHERE user_id IN :user_ids AND display_name = :full_name;

            listFields:
            SELECT user_id, display_name AS visible_name FROM user_profile;

            listEmbedded:
            SELECT user_profile.*, user_id AS external_id FROM user_profile;
            """)
        try #require(diagnostics.isEmpty)

        for enabled in [false, true] {
            let language = SwiftLanguage(options: GenerationOptions(
                databaseName: "DB",
                tableNamePattern: "%@Record",
                camelCaseIdentifiers: enabled
            ))
            let output = try language.generate(
                migrations: [migration],
                queries: [("User", queries)],
                schema: compiler.schema
            )
            #expect(output.contains(migration))
            #expect(output.contains("SELECT user_id, display_name AS visible_name FROM user_profile"))
            #expect(output.contains(#"watchingTables: ["user_profile"]"#))
            if enabled {
                #expect(output.contains("struct UserProfileRecord:"))
                #expect(output.contains("let displayName: String"))
                #expect(output.contains("let visibleName: String"))
                #expect(output.contains("let userProfile: UserProfileRecord"))
                #expect(output.contains("self.externalId = try row.value(at: start + 2)"))
                #expect(output.contains("func execute(userIds: [Int], fullName: String)"))
                #expect(output.contains("input.userIds.sqlQuestionMarks"))
                #expect(output.contains("for element in input.userIds"))
                #expect(output.contains("try statement.bind(value: input.fullName)"))
            } else {
                #expect(output.contains("struct User_profileRecord:"))
                #expect(output.contains("let display_name: String"))
                #expect(output.contains("input.user_ids.sqlQuestionMarks"))
                #expect(output.contains("try statement.bind(value: input.full_name)"))
            }
        }
    }

    @Test(arguments: [
        "CREATE TABLE item (user_id INTEGER, userId TEXT);",
        "CREATE TABLE line_item (id INTEGER); CREATE TABLE lineItem (id INTEGER);",
    ])
    func rejectsAmbiguousNamesAfterConversion(migration: String) throws {
        var compiler = Compiler()
        let (_, diagnostics) = compiler.compile(migration: migration)
        try #require(diagnostics.isEmpty)
        let language = SwiftLanguage(options: GenerationOptions(databaseName: "DB", camelCaseIdentifiers: true))
        #expect(throws: IdentifierCollision.self) {
            try language.assemble(queries: [], schema: compiler.schema)
        }
    }

    @Test func identifierConversionPreservesEdgeUnderscoresAndEscapesKeywords() throws {
        var compiler = Compiler()
        let (_, diagnostics) = compiler.compile(
            migration: "CREATE TABLE order_item (line__number_ INTEGER, class TEXT, alreadyCamel TEXT);"
        )
        try #require(diagnostics.isEmpty)
        let language = SwiftLanguage(options: GenerationOptions(databaseName: "DB", camelCaseIdentifiers: true))
        let output = try language.generate(migrations: [], queries: [], schema: compiler.schema)
        #expect(output.contains("struct OrderItem:"))
        #expect(output.contains("let lineNumber_:"))
        #expect("_line__number_".camelCased == "_lineNumber_")
        #expect(output.contains("let `class`:"))
        #expect(output.contains("let alreadyCamel:"))
    }

    private func load(file: String, ext: String = "sql") throws -> String {
        guard let url = Bundle.module.url(forResource: file, withExtension: ext) else {
            struct NotFound: Error {}
            throw NotFound()
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
