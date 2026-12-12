public import Foundation
public import LanguageServerProtocol

/// Converts between UTF-16 offsets and LSP positions for one text.
///
/// Lines end at `\n`, `\r\n` or `\r`, as the Language Server Protocol
/// defines them. Positions use UTF-16 code units, the encoding Swift-LSP
/// negotiates and the one `NSString` and TextKit use.
public struct TextLineIndex: Sendable, Hashable {
    private let starts: [Int]

    /// The UTF-16 length of the text.
    public let utf16Length: Int

    /// Indexes the lines of `text`.
    public init(_ text: String) {
        var starts = [0]
        var offset = 0
        var previousWasCR = false
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                if previousWasCR {
                    starts[starts.count - 1] = offset
                } else {
                    starts.append(offset)
                }
                previousWasCR = false
            } else if unit == 0x0D {
                starts.append(offset)
                previousWasCR = true
            } else {
                previousWasCR = false
            }
        }
        self.starts = starts
        utf16Length = offset
    }

    /// The number of lines; a text ending in a line break has an empty last
    /// line.
    public var lineCount: Int { starts.count }

    /// The position of a UTF-16 offset, clamped to the text.
    public func position(of offset: Int) -> Position {
        let clamped = min(max(0, offset), utf16Length)
        var low = 0
        var high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= clamped { low = middle } else { high = middle - 1 }
        }
        return Position(line: low, utf16index: clamped - starts[low])
    }

    /// The UTF-16 offset of a position.
    ///
    /// A character past the end of its line clamps to the line's end, as the
    /// protocol requires; a line past the end clamps to the end of the text.
    public func offset(of position: Position) -> Int {
        guard position.line >= 0 else { return 0 }
        guard position.line < starts.count else { return utf16Length }
        let start = starts[position.line]
        let end = position.line + 1 < starts.count ? starts[position.line + 1] : utf16Length
        return min(start + max(0, position.utf16index), end)
    }

    /// The UTF-16 range of an LSP range.
    public func range(of range: Range<Position>) -> NSRange {
        let start = offset(of: range.lowerBound)
        let end = max(start, offset(of: range.upperBound))
        return NSRange(location: start, length: end - start)
    }
}
