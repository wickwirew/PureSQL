//
//  CustomFunctionUsageChecker.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/29/26.
//

/// Validates any custom functions called in an expression are allowed
/// to be used there, without fully type checking it.
///
/// Used for index expressions, which aren't type checked since SQLite allows
/// things there the type checker doesn't support yet, like `COLLATE` and any
/// builtin function missing from `Builtins`.
struct CustomFunctionUsageChecker: ExprSyntaxVisitor {
    let schema: Schema
    let context: CompilationContext
    let requiresDeterministic: Bool
    private(set) var diagnostics = Diagnostics()

    init(schema: Schema, context: CompilationContext, requiresDeterministic: Bool) {
        self.schema = schema
        self.context = context
        self.requiresDeterministic = requiresDeterministic
    }

    mutating func check(_ expr: any ExprSyntax) {
        expr.accept(visitor: &self)
    }

    mutating func visit(_ expr: FunctionExprSyntax) {
        if let function = schema.functions[expr.name.value.lowercased()[...]] {
            diagnostics.merge(function.usageDiagnostics(
                in: context,
                requiresDeterministic: requiresDeterministic,
                at: expr.name.location
            ))
        }

        for arg in expr.args {
            check(arg)
        }
    }

    mutating func visit(_ expr: PrefixExprSyntax) {
        check(expr.rhs)
    }

    mutating func visit(_ expr: InfixExprSyntax) {
        check(expr.lhs)
        check(expr.rhs)
    }

    mutating func visit(_ expr: PostfixExprSyntax) {
        check(expr.lhs)
    }

    mutating func visit(_ expr: BetweenExprSyntax) {
        check(expr.value)
        check(expr.lower)
        check(expr.upper)
    }

    mutating func visit(_ expr: CastExprSyntax) {
        check(expr.expr)
    }

    mutating func visit(_ expr: CaseWhenThenExprSyntax) {
        if let caseExpr = expr.case {
            check(caseExpr)
        }

        for whenThen in expr.whenThen {
            check(whenThen.when)
            check(whenThen.then)
        }

        if let elseExpr = expr.else {
            check(elseExpr)
        }
    }

    mutating func visit(_ expr: GroupedExprSyntax) {
        for inner in expr.exprs {
            check(inner)
        }
    }

    mutating func visit(_ expr: LiteralExprSyntax) {}

    mutating func visit(_ expr: BindParameterSyntax) {}

    mutating func visit(_ expr: ColumnExprSyntax) {}

    // Subqueries are not allowed in index expressions, SQLite will reject them.
    mutating func visit(_ expr: SelectExprSyntax) {}

    mutating func visit(_ expr: ExistsExprSyntax) {}

    mutating func visit(_ expr: InvalidExprSyntax) {}
}
