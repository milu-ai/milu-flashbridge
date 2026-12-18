import Foundation
import NaturalLanguage

/// Extractive scoring uses local sentence boundaries, term frequencies and
/// diversity. No source text leaves this process or goes to a language service.
public struct Extract:Equatable,Sendable {
    public let keywords:[String]
    public let sentences:[String]
    public let actions:[String]
    public let total:Int
    public var text:String {
        var blocks = ["关键词\n"+keywords.joined(separator:" · "),"原文摘录\n"+sentences.joined(separator:"\n")]
        if !actions.isEmpty { blocks.append("含待办词的句子\n"+actions.joined(separator:"\n")) }
        return blocks.joined(separator:"\n\n")
    }
    private static let stop = Set("的是 以及 这个 那个 其中 然后 还有 我们 你们 他们 可以 有了 自己 进行 需要 使用 不会 通过 因为 所以 一个 确定 这些 那些 当前 已经 正在 本次 关于 的话 一个 它们 时候 什么 我们 我 你 您 他 她 它 是 要 可以 需要 a an are as at but be by for from or the to this that they then of on in is it no so we you he she with and can will had has have not which than when there their these".split(separator:" ").map(String.init))

    public static func analyze(_ raw:String,maxSentences:Int = 5) throws -> Self {
        let input = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !input.isEmpty,input.utf8.count <= 1_048_576 else { throw BridgeError("请提供不超过 1 MB 的原文") }
        let tokenizer = NLTokenizer(unit:.sentence), words = NLTokenizer(unit:.word)
        tokenizer.string = input
        var lines = [String](),tokens = [Set<String>](), totals = [String:Int](), labels = [String:String]()
        var seen = Set<String>()
        tokenizer.enumerateTokens(in:input.startIndex..<input.endIndex) { range,_ in
            let sentence = input[range].trimmingCharacters(in:.whitespacesAndNewlines)
            guard !sentence.isEmpty,seen.insert(sentence).inserted else { return true }
            words.string = sentence
            var terms = Set<String>()
            words.enumerateTokens(in:sentence.startIndex..<sentence.endIndex) { termRange,_ in
                let label = String(sentence[termRange])
                let term = label.lowercased()
                if (2...40).contains(term.count),!Self.stop.contains(term),term.contains(where:\.isLetter) {
                    terms.insert(term);totals[term,default:0] += 1
                    if labels[term] == nil { labels[term] = label }
                }
                return true
            }
            lines.append(sentence);tokens.append(terms)
            return true
        }
        if lines.isEmpty { lines = [input];tokens = [Set<String>()] }
        let top = totals.keys.sorted { a,b in
            let x = totals[a]!,y = totals[b]!
            return x == y ? a < b : x > y
        }.prefix(10).compactMap { labels[$0] }
        var weight = [Double]()
        for (i,terms) in tokens.enumerated() {
            let sum = terms.reduce(0.0) { $0+log(1+Double(totals[$1] ?? 0)) }
            let penalty = pow(max(1,Double(terms.count)),0.78)
            weight.append(sum / penalty + (i == 0 ? 0.32:0))
        }
        let desired = min(max(1,maxSentences),12,max(1,(lines.count+1)/2))
        var chosen = [Int](), used = Set<String>()
        for _ in 0..<desired {
            var best = -Double.infinity, index = 0
            for i in lines.indices where !chosen.contains(i) {
                let overlap = Double(tokens[i].intersection(used).count)/Double(max(1,tokens[i].count))
                let score = weight[i]*(1-0.54*overlap)
                if score > best { best = score;index = i }
            }
            chosen.append(index);used.formUnion(tokens[index])
        }
        let markers = ["待办","截止","负责","下周","明天","需要","请在","todo","deadline","action item","follow up"]
        let actions = lines.lazy.filter { sentence in
            let lower = sentence.lowercased()
            return markers.contains { lower.contains($0) }
        }.prefix(16)
        return Extract(keywords:top,sentences:chosen.sorted().map { lines[$0] },actions:Array(actions),total:lines.count)
    }
}
