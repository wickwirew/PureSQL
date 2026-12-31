//
//  String+Extensions.swift
//  PureSQL
//
//  Created by Wes Wickwire on 2/15/25.
//

extension String {
    /// Keep leading and trailing underscores, and leave existing Swift spellings alone.
    var camelCased: String {
        let words = split(separator: "_")
        guard words.count > 1, let first = words.first, let last = words.last else { return self }
        let rest = words.dropFirst().map { $0.lowercased().capitalizedFirst }.joined()
        return "\(self[..<first.startIndex])\(first.lowercased())\(rest)\(self[last.endIndex...])"
    }
}

extension StringProtocol {
    public var capitalizedFirst: String {
        guard !isEmpty else { return self.description }
        let first = self[startIndex]
        let rest = self[index(after: startIndex)..<endIndex]
        return "\(first.uppercased())\(rest)"
    }

    public var lowercaseFirst: String {
        guard !isEmpty else { return self.description }
        let first = self[startIndex]
        let rest = self[index(after: startIndex)..<endIndex]
        return "\(first.lowercased())\(rest)"
    }
}
