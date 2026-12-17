/// Placeholder body for interfaces declared in step 2 (docs/plugin-system.html,
/// section 17) and filled in during step 3. Every use is deleted by the end of
/// step 3; `scripts/plugin-coverage.sh` fails while any remain.
///
/// It traps, so a test that reaches unimplemented code fails loudly. The test
/// targets run each test class in its own process (`swift test --parallel`), so
/// one trap does not hide the results of the others.
public func unimplemented(_ function: StaticString = #function,
                          file: StaticString = #fileID, line: UInt = #line) -> Never {
    fatalError("not implemented yet: \(function)", file: file, line: line)
}
