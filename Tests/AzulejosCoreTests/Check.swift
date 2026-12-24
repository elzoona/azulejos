import Testing

/// `#expect` copies the values in a call, so it cannot wrap one that changes them.
func check(
  _ passed: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(passed, comment, sourceLocation: sourceLocation)
}
