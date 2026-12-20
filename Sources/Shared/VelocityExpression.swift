import Foundation
import simd

/// Postfix instruction ABI: opcode, immediate, one-based character offset, reserved.
/// The parser proves the operand count and stack bound before GPU upload.
struct VelocityExpression: Sendable, Equatable {
    let code: [SIMD4<Float>]
    let bound: Double
    init(_ source: String) throws {
        guard source.count <= 256 else { throw PrescribedFailure("Character 257: expression too long") }
        var parser = Parser(chars:Array(source))
        try parser.expression(0)
        guard parser.peek == nil else { throw parser.error("unexpected character") }
        code = parser.code
        bound = try Self.validate(code)
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        var code: [SIMD4<Float>] = []
        var peek: Character? {
            mutating get {
                while i < chars.count && chars[i].isWhitespace { i += 1 }
                return i < chars.count ? chars[i] : nil
            }
        }
        func error(_ text: String) -> PrescribedFailure { .init("Character \(i+1): \(text)") }
        mutating func take(_ c: Character) -> Bool {
            guard peek == c else { return false }
            i += 1; return true
        }
        mutating func emit(_ op: Int, _ at: Int, _ value: Float = 0) throws {
            guard code.count < 128 else { throw error("more than 128 instructions") }
            code.append([Float(op),value,Float(at+1),0])
        }
        mutating func expression(_ depth: Int) throws {
            try product(depth)
            while let c = peek, c == "+" || c == "-" || c == "−" {
                let at = i; i += 1
                try product(depth); try emit(c == "+" ? 4 : 5,at)
            }
        }
        mutating func product(_ depth: Int) throws {
            try factor(depth)
            while let c = peek, c == "*" || c == "/" {
                let at = i; i += 1
                try factor(depth); try emit(c == "*" ? 6 : 7,at)
            }
        }
        mutating func factor(_ depth: Int) throws {
            guard depth <= 16 else { throw error("nesting exceeds 16") }
            guard let c = peek else { throw error("missing operand") }
            let at = i
            if take("-") || take("−") || take("+") {
                try factor(depth+1)
                if c != "+" { try emit(8,at) }
                return
            }
            if c.isNumber || c == "." {
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") { i += 1 }
                guard let v = Float(String(chars[at..<i])), v.isFinite else { throw error("invalid number") }
                try emit(0,at,v)
            } else {
                while i < chars.count && chars[i].isLetter { i += 1 }
                let word = String(chars[at..<i])
                switch word {
                case "pi","π": try emit(0,at,.pi)
                case "x","y","t": try emit(word == "x" ? 1 : word == "y" ? 2 : 3,at)
                case "","sin","cos","exp":
                    guard take("(") else { throw error("expected (") }
                    try expression(depth+1)
                    guard take(")") else { throw error("expected )") }
                    if !word.isEmpty { try emit(word == "sin" ? 9 : word == "cos" ? 10 : 11,at) }
                default: throw PrescribedFailure("Character \(at+1): unknown name \(word)")
                }
            }
            if take("^") {
                guard let digit = peek?.wholeNumberValue, digit <= 8 else { throw error("power must be 0…8") }
                i += 1; try emit(12,i-1,Float(digit))
            }
        }
    }

    /// Conservative interval bounds cover the entire square and time span,
    /// not only the initial cell samples. Reject uncertain denominators.
    private static func validate(_ code: [SIMD4<Float>]) throws -> Double {
        var stack: [ClosedRange<Double>] = []
        for op in code {
            let k = Int(op.x), v = Double(op.y)
            let b = k >= 4 ? stack.removeLast() : 0...0
            let a = (4...7).contains(k) ? stack.removeLast() : 0...0
            let l = b.lowerBound, r = b.upperBound
            let whereAt = "Character \(Int(op.z))"
            let range: ClosedRange<Double>
            switch k {
            case 0: range = v...v
            case 1,2: range = -1...1
            case 3: range = 0...(2 * Double.pi)
            case 4: range = (a.lowerBound+l)...(a.upperBound+r)
            case 5: range = (a.lowerBound-r)...(a.upperBound-l)
            case 6,7:
                if k == 7 && l <= 1e-7 && r >= -1e-7 { throw PrescribedFailure("\(whereAt): denominator may be zero") }
                let values = [a.lowerBound,a.upperBound].flatMap { x in [l,r].map { k == 6 ? x*$0 : x/$0 } }
                range = values.min()!...values.max()!
            case 8: range = (-r)...(-l)
            case 9,10: range = -1...1
            case 11: range = exp(l)...exp(r)
            default:
                let x = pow(l,v), y = pow(r,v)
                let low = b.contains(0) && v > 0 ? min(0,x,y) : min(x,y)
                range = low...max(x,y)
            }
            guard max(abs(range.lowerBound),abs(range.upperBound)) < 1e30, stack.count < 32 else {
                throw PrescribedFailure("\(whereAt): unsafe numeric range or stack")
            }
            stack.append(range)
        }
        let limit = max(abs(stack[0].lowerBound),abs(stack[0].upperBound))
        guard limit <= 30 else { throw PrescribedFailure("Character \(Int(code.last!.z)): may require over 64 subdivisions") }
        return limit
    }

    func evaluate(_ p: WorldPoint, _ t: Double) throws -> Double {
        var stack = [Double]()
        stack.reserveCapacity(20)
        for op in code {
            let k = Int(op.x), b = k >= 4 ? stack.removeLast() : 0
            let value: Double
            switch k {
            case 0: value = Double(op.y)
            case 1: value = p.x
            case 2: value = p.y
            case 3: value = t
            case 4: value = stack.removeLast()+b
            case 5: value = stack.removeLast()-b
            case 6: value = stack.removeLast()*b
            case 7: value = stack.removeLast()/b
            case 8: value = -b
            case 9: value = sin(b)
            case 10: value = cos(b)
            case 11: value = exp(b)
            default: value = pow(b,Double(op.y))
            }
            guard value.isFinite else { throw PrescribedFailure("Character \(Int(op.z)): nonfinite result") }
            stack.append(value)
        }
        return stack[0]
    }
}

struct CriticalPoint: Equatable, Sendable {
    let position: WorldPoint
    let kind: String
}

extension PrescribedField {
    func roots(at t: Double) throws -> [CriticalPoint] {
        let rows = Int(size.y*128)
        var previous = [WorldPoint](), result = [CriticalPoint]()
        for y in 0..<rows {
            try Task.checkCancellation()
            let row = try (0..<256).map { try velocity(centre($0,y),t) }
            defer { previous = row }
            guard y > 0 else { continue }
            for x in 1..<256 {
                let a = previous[x-1], b = previous[x], c = row[x-1], d = row[x]
                let low = simd_min(simd_min(a,b),simd_min(c,d))
                let high = simd_max(simd_max(a,b),simd_max(c,d))
                guard all(low .<= .zero), all(high .>= .zero) else { continue }
                var q = WorldPoint(0.5,0.5)
                let cross = a-b-c+d
                for _ in 0..<12 {
                    let residual = a+(b-a)*q.x+(c-a)*q.y+cross*(q.x*q.y)
                    let j = simd_double2x2(b-a+cross*q.y,c-a+cross*q.x)
                    if abs(j.determinant)<1e-18 { break }
                    q -= j.inverse*residual
                    if !all(abs(q) .<= WorldPoint(repeating:2)) { break }
                }
                guard all(q .>= .zero), all(q .<= WorldPoint(repeating:1)),
                      simd_length(a+(b-a)*q.x+(c-a)*q.y+cross*(q.x*q.y))<1e-8 else { continue }
                let p = centre(x-1,y-1)+q/128
                guard !result.contains(where:{ simd_distance($0.position,p)<1e-6 }) else { continue }
                let dx = (b-a+cross*q.y)*128, dy = (c-a+cross*q.x)*128
                let det = dx.x*dy.y-dx.y*dy.x, trace = dx.x+dy.y
                let kind: String
                if abs(det)<1e-9 { kind = "uncertain" }
                else if det<0 { kind = "saddle" }
                else if abs(trace)<1e-8 { kind = "centre" }
                else { kind = (trace<0 ? "stable " : "unstable ")+(trace*trace<4*det ? "spiral" : "node") }
                result.append(.init(position:p,kind:kind))
                if result.count == 32 { return result }
            }
        }
        return result
    }
}
