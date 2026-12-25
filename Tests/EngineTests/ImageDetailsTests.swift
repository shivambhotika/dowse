import Testing
@testable import Engine

@Test func pictureDetailsAreNotShown() {
    #expect(ImageDetails.readable("color:pink orientation:landscape dimensions:960x600") == "")
    #expect(ImageDetails.readable("color:blue beach sky orientation:portrait dimensions:3024x4032 camera:iphone 17 pro") == "beach sky")
    #expect(ImageDetails.readable("Total paid 84.00\ncolor:light orientation:square dimensions:10x10") == "Total paid 84.00")
    // Ordinary files keep their words, code included.
    #expect(ImageDetails.readable("a { color:#fff }") == "a { color:#fff }")
    #expect(ImageDetails.readable("page orientation: landscape") == "page orientation: landscape")
}
