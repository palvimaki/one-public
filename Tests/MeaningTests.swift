import Foundation
import NaturalLanguage

@main
struct MeaningTests {
    static func main() {
        precondition(Intelligence.title(" \r\n\t") == "Untitled")
        precondition(Intelligence.title("\n\n  ## Autumn. In Finland  \nBody") == "Autumn. In Finland")
        precondition(Intelligence.title("Dr. Brown paid 3.14 euros. Next thought.") == "Dr. Brown paid 3.14 euros.")
        precondition(Intelligence.title("Huomenta! Nähdään pian.") == "Huomenta!")
        precondition(Intelligence.title("🌲 Metsässä\nTwo") == "🌲 Metsässä")
        precondition(Intelligence.title(String(repeating: "🙂", count: 100)).count <= 90)
        precondition(Intelligence.tags("").isEmpty)

        func score(_ query: String, _ text: String) -> Double {
            Intelligence.score(query: query, title: Intelligence.title(text), text: text, tags: Intelligence.tags(text))
        }

        let examples = [
            ("airport", "Lennon lähtöaika muuttui."),
            ("airport", "Lentokenttä"),
            ("airport", "Lentokentällä on ruuhkaa."),
            ("pyöräily", "Fix the bicycle chain."),
            ("skiing", "Tänään laskettelin rinteessä suksilla."),
            ("kokous", "Palaveri johtajan kanssa"),
            ("meeting", "Päätettiin kokouksessa eilen."),
            ("hoitava lääkäri", "A visit to the clinic"),
            ("automobile", "Repair the car."),
            ("ruoka", "Try this recipe for dinner."),
            ("kuitti", "File last week's invoice."),
            ("luonto", "Yö metsässä."),
            ("hiking", "Kävimme retkellä aamulla."),
            ("työ", "An interview for a new job"),
            ("research", "Tutkimuksen uudet tulokset.")
        ]
        for (query, text) in examples {
            precondition(score(query, text) > 0, "Missed \(query) in \(text)")
        }
        let exact = score("meeting", "Meeting")
        let inBody = score("meeting", "Agenda\nA meeting with colleagues")
        let related = score("meeting", "Uusi palaveri")
        precondition(exact > inBody && inBody > related && related > 0)
        precondition(score("  PYÖRÄ  ", "pyörä") == exact)
        precondition(score("blue curtain", "The curtain was blue.") > 0)
        precondition(score("lunch meeting", "Palaveri ja lounas") > score("lunch meeting", "Pelkkä palaveri"))
        precondition(score("doctor", "Pour the coffee.") == 0)
        precondition(score("airplane", "Invoice for a book") == 0)
        precondition(score("noSuchToken416", "Random text") == 0)
        precondition(score("vehicle", "A book on automatic differentiation") == 0)

        if let model = NLEmbedding.wordEmbedding(for: .english),
           let pair = model.neighbors(for: "rainfall", maximumCount: 6).first(where: { $0.1 <= 0.88 }) {
            precondition(score("rainfall", pair.0) > 0)
            print("Local English model matched rainfall with \(pair.0)")
        }

        let body = String(repeating: "Avaamme tänään näyttelyn. ", count: 40_000) + "lighthouse"
        let start = Date()
        let title = Intelligence.title(body)
        let tags = Intelligence.tags(body)
        print("Long note metadata, ms", Date().timeIntervalSince(start) * 1000)
        precondition(title == "Avaamme tänään näyttelyn." && tags.count <= 24)
        precondition(Intelligence.score(query: "lighthouse", title: title, text: body, tags: tags) > 0)

        let sample = String(body.prefix(1000))
        let begin = Date()
        for _ in 0..<1000 {
            precondition(Intelligence.score(query: "airplane", title: title, text: sample, tags: tags) == 0)
        }
        print("1,000 scores, ms", Date().timeIntervalSince(begin) * 1000)
        print("Meaning tests passed")
    }
}
