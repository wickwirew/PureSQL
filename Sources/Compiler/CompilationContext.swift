//
//  CompilationContext.swift
//  PureSQL
//
//  Created by Wes Wickwire on 11/29/26.
//

/// What the SQL being compiled is for. Some things are only allowed in one or the other.
public enum CompilationContext: String, Sendable {
    case migrations
    case queries
}
