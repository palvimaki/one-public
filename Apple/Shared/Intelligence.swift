import Foundation
import NaturalLanguage

enum Intelligence {
    static func title(_ text: String) -> String {
        let line = text.drop(while: \.isWhitespace).prefix(512).prefix { !$0.isNewline }
        guard !line.isEmpty else { return "Untitled" }
        let first = String(line).trimmingCharacters(in: .whitespaces)
        let hashes = first.prefix(while: { $0 == "#" })
        let heading = (1...6).contains(hashes.count) && first.dropFirst(hashes.count).first?.isWhitespace == true
        let title: String
        if heading {
            title = String(first.dropFirst(hashes.count)).trimmingCharacters(in: .whitespaces)
        } else {
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = first
            title = String(first[tokenizer.tokenRange(at: first.startIndex)]).trimmingCharacters(in: .whitespaces)
        }
        if title.isEmpty { return "Untitled" }
        if title.count <= 90 { return title }
        let prefix = title.prefix(89)
        return String(prefix.dropFirst(60).lastIndex(where: \.isWhitespace).map { prefix[..<$0] } ?? prefix) + "…"
    }

    // The first two words name each topic in English and Finnish. Include common
    // changes to Finnish stems so that e.g. kokouksessa and kokous share a topic.
    private static let topics = """
    meeting kokous kokoukse palaveri tapaaminen tapaamise neuvottelu agenda conference minutes
    travel matka trip vacation holiday loma matkailu matkusta reissu tourism
    flight lento lennot lennon lennolle airport airline airplane boarding lentokenttä lentokentä lentokone
    hotel hotelli lodging accommodation majoitus yöpyminen
    car auto automobile vehicle ajoneuvo renkaat tires garage autolla
    bicycle pyörä cycling bike pyöräily polkupyörä
    train juna railway rautatie
    skiing hiihto ski skis skier hiihdo hiihdä suksi suksia laskettelu lumilauta
    hiking vaellus hike trek trekking trail polku retki retkeily retkellä patikointi patikoi
    nature luonto luonnon luonnossa metsää metsä forest woods woodland wildlife
    weather sää forecast ennuste sade sateen rain storm myrsky lumi lumen snow
    health terveys tervey doctor lääkäri physician clinic klinikka hospital sairaala medical
    dental hammas dentist teeth tooth hammaslääkäri hampaa
    medicine lääke lääkkee pharmacy apteekki prescription medication dosage
    fitness liikunta training workout exercise treeni harjoitus kuntosali gym
    sleep uni nukkuminen nuku insomnia unettomuus lepo
    money raha finance talous budget budjetti savings säästö pankki bank
    invoice lasku laskut laskun bill payment maksu receipt kuitti kuitin expense kulut
    taxes verot tax vero verotus veron
    home koti kotona kodin house asunto apartment housing talo vuokra rent
    repair remontti renovation korjaus maintenance huolto
    food ruoka ruoan recipe resepti cooking dinner meal lunch breakfast keittiö illallinen lounas
    groceries ostokset shopping kauppa ostoslista kauppalista maito milk bread leipä
    family perhe children kids lapsi lapset lasten parent äiti isä mother father
    pet lemmikki dog puppy koira pentu cat kissa
    work työ job career hiring recruitment rekrytointi työn työpaikka
    idea ajatus thought brainstorming brainstorm ajatuksia ideat suunnitelma plan
    writing kirjoitus draft luonnos essay essee article artikkeli teksti manuscript
    book kirja reading novel romaani lukeminen
    research tutkimus tutkimukse study science tiede experiment koe tutkimusta
    software ohjelmisto coding code koodi programming ohjelmointi app sovellus
    music musiikki song laulu concert konsertti guitar kitara
    photo kuva picture image photograph valokuva camera kamera
    message viesti email mail sähköposti kirje letter
    birthday syntymäpäivä synttärit gift lahja
    """.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }

    private static let lookup: [String: Int] = {
        var index = [String: Int]()
        for (i, topic) in topics.enumerated() {
            for word in topic { index[word] = i }
        }
        return index
    }()

    private static let endings = Set("""
    s es ed ing n a ä t an än en in on ön lle lla llä lta ltä sta stä ssa ssä ksi na nä ta tä
    aan ään een iin laan leen ni si mme nne kin ista istä illa illä issa issä
    """.split(whereSeparator: \.isWhitespace))

    private static func topic(_ word: String) -> Int? {
        if let match = lookup[word] { return match }
        guard word.utf8.count <= 40 else { return nil }
        // Only strip recognized endings. "Automatic" should not match Finnish "auto".
        for n in 1...4 where endings.contains(word.suffix(n)) {
            if let match = lookup[String(word.dropLast(n))] { return match }
        }
        return nil
    }

    private static let ignored = Set("""
    a an and are as at be by can do for from have how i in is it me my of on or that the this to was we what when where which who with you your
    ei että ja jos kun kuin kyllä myös minä niin nyt oli olla on ovat se sen sekä tai tämä tämän mitä missä miten minun
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func tags(_ text: String) -> [String] {
        // Bound autosave work even on imported books. Literal search still reads the whole note.
        var weights = [String: Int]()
        var order = [String]()
        func add(_ word: String, _ points: Int) {
            if weights[word] == nil { order.append(word) }
            weights[word, default: 0] += points
        }
        for word in words(String(text.prefix(12_000))) where (3...48).contains(word.utf8.count) && !ignored.contains(word) {
            add(word, 1)
            if let i = topic(word) {
                for label in topics[i].prefix(2) where label != word { add(label, 2) }
            }
        }
        return Array(order.sorted { weights[$0, default: 0] > weights[$1, default: 0] }.prefix(24))
    }

    // Expand once per query, never once per note or on the autosave path.
    // These are optional local models. No requests to install language assets.
    private static let models = [NLLanguage.english, .finnish].compactMap { NLEmbedding.wordEmbedding(for: $0) }
    private static let queries: NSCache<NSString, Query> = {
        let cache = NSCache<NSString, Query>()
        cache.countLimit = 12
        return cache
    }()

    private final class Query {
        let terms: [(word: String, related: Set<String>)]

        init(_ value: String) {
            terms = words(value).filter { !ignored.contains($0) }.prefix(8).map { term in
                if let i = topic(term) { return (term, Set(topics[i])) }
                var related = Set<String>()
                if (4...48).contains(term.utf8.count) {
                    for model in models where model.contains(term) {
                        let neighbors = model.neighbors(for: term, maximumCount: 6)
                        related.formUnion(neighbors.filter { $0.1 <= 0.88 }.map(\.0))
                    }
                }
                return (term, related)
            }
        }
    }

    static func score(query: String, title: String, text: String, tags: [String]) -> Double {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !phrase.isEmpty else { return 1 }
        let heading = title.lowercased()
        if heading == phrase { return 120 }
        if heading.contains(phrase) { return 100 }
        let body = text as NSString
        if body.range(of: phrase, options: .caseInsensitive).location != NSNotFound { return 80 }
        if tags.contains(phrase) { return 60 }
        let key = phrase as NSString
        let expanded: Query
        if let cached = queries.object(forKey: key) {
            expanded = cached
        } else {
            expanded = Query(phrase)
            queries.setObject(expanded, forKey: key)
        }
        guard !expanded.terms.isEmpty else { return 0 }
        var points = 0.0
        for (term, related) in expanded.terms {
            if term != phrase && heading.contains(term) { points += 50 }
            else if term != phrase && body.range(of: term, options: .caseInsensitive).location != NSNotFound { points += 40 }
            else if tags.contains(term) { points += 30 }
            else if !related.isDisjoint(with: tags) { points += 16 }
        }
        return points / Double(expanded.terms.count)
    }
}
