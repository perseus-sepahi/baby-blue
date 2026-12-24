// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// What is read aloud of text that is no plain prose: a numbered list as it streams, a comparison,
/// a placeholder in angle brackets, and powers.
struct SpeechFixTests {
    @Test func aNumberedItemsMarkIsNoSentenceOfItsOwn() {
        var text = SpeechText()
        var heard: [String] = []
        for piece in ["Here are the steps:\n\n1. Install", " the tool\n2. Run", " the build\n3. Check the output"] { heard += text.feed(piece) }
        heard += text.finish()
        let all = heard.joined(separator: " | ")
        #expect(!heard.contains { $0.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(\d+|one|two|three)[.)]?/) != nil }, "\(all)")
        #expect(all.contains("Install the tool") && all.contains("Run the build") && all.contains("Check the output"), "\(all)")
    }

    @Test func whatOnlyLooksLikeATagIsRead() {
        #expect(SpeechText.sentences(of: "Use it when x < 10 and y > 5.").joined(separator: " ").contains("10 and y"))
        #expect(SpeechText.sentences(of: "Type <your name> and press <Enter>.") == ["Type your name and press Enter."])
        #expect(SpeechText.sentences(of: "A <b>bold</b> word<br> here.") == ["A bold word here."])
    }

    @Test func aPowerIsSaidInWords() {
        #expect(SpeechText.spoken(math: "2^{10}") == "2 to the power of 10")
        #expect(SpeechText.spoken(math: "e^x") == "e to the power of x")
        #expect(SpeechText.spoken(math: #"\sqrt{2}"#) == "the square root of 2")
        #expect(SpeechText.spoken(math: "x^{2n}") == "x to the power of 2n")
        #expect(SpeechText.spoken(math: "x^2 + y^{3}") == "x squared plus y cubed")
        #expect(SpeechText.spoken(math: #"\frac{ab}{2}"#) == "a b over 2")
    }
}
