import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

struct DuplicateVectorCandidate { let fileID: Int64; let segmentID: Int64 }
struct DuplicatePair { let a: Int64; let b: Int64; let score: Float }

/// Only leader edges admit a new member. Connected-component chaining is deliberately not used.
enum DuplicateVectorScoring {
    struct Result {
        var pairs: [DuplicatePair] = []
        var peakBytes = 0
        var truncated = false
        var invalidCount = 0
    }
    static func score(rows: [DuplicateVectorCandidate], snapshot: DuplicateIndexSnapshot, threshold: Float,
                      exactMembership: [Int64: Int], checkpoint: () throws -> Void) throws -> Result {
        let tile = DuplicateScanner.tileRows, dimension = Vectors.dimension
        var result = Result()
        var counts: [Int64: Int] = [:]
        var invalid = Set<Int64>()
        // Explicit capacity makes the retained-pair memory bound observable and independent of Array growth.
        result.pairs.reserveCapacity(DuplicateScanner.pairLimit)
        var left = [Float](repeating: 0, count: tile * dimension)
        var right = [Float](repeating: 0, count: tile * dimension)
        var scores = [Float](repeating: 0, count: tile * tile)
        let fixedBytes = (left.count + right.count + scores.count) * MemoryLayout<Float>.stride
            + tile * dimension * MemoryLayout<Float16>.stride
            + result.pairs.capacity * MemoryLayout<DuplicatePair>.stride
        result.peakBytes = fixedBytes
        func load(_ start: Int, into destination: inout [Float]) throws -> Int {
            let end = min(start + tile, rows.count)
            let blobs = try snapshot.vectors(ids: rows[start..<end].map(\.segmentID))
            for (offset, row) in rows[start..<end].enumerated() {
                let base = offset * dimension
                guard let blob = blobs[row.segmentID], blob.count == dimension * 2 else {
                    invalid.insert(row.fileID)
                    for k in 0..<dimension { destination[base + k] = 0 }
                    continue
                }
                let normalized = destination.withUnsafeMutableBufferPointer { floats in
                    blob.withUnsafeBytes { bytes in
                        Self.normalizedFloats(fromHalf: bytes.bindMemory(to: Float16.self).baseAddress!,
                                              to: floats.baseAddress! + base)
                    }
                }
                guard normalized else {
                    invalid.insert(row.fileID)
                    for k in 0..<dimension { destination[base + k] = 0 }
                    continue
                }
            }
            return end - start
        }
        outer: for i in stride(from: 0, to: rows.count, by: tile) {
            try checkpoint()
            let m = try load(i, into: &left)
            for j in stride(from: i, to: rows.count, by: tile) {
                try checkpoint()
                let n = try load(j, into: &right)
                left.withUnsafeBufferPointer { a in
                    right.withUnsafeBufferPointer { b in
                        scores.withUnsafeMutableBufferPointer { c in
                            #if canImport(Accelerate)
                            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(m), Int32(n), Int32(dimension),
                                        1, a.baseAddress!, Int32(dimension), b.baseAddress!, Int32(dimension), 0, c.baseAddress!, Int32(n))
                            #else
                            for x in 0..<m { for y in 0..<n {
                                var sum: Float = 0
                                for k in 0..<dimension { sum += a[x * dimension + k] * b[y * dimension + k] }
                                c[x * n + y] = sum
                            } }
                            #endif
                        }
                    }
                }
                // Almost every score is below the threshold, so test it through the raw buffer before any lookups.
                var full = false
                scores.withUnsafeBufferPointer { c in
                    for x in 0..<m where !full {
                        let a = rows[i + x].fileID
                        guard !invalid.contains(a) else { continue }
                        // Upper triangle only: on a diagonal tile each row meets only the rows after it.
                        for y in (i == j ? x + 1 : 0)..<n where c[x * n + y] >= threshold {
                            let b = rows[j + y].fileID
                            guard !invalid.contains(b) else { continue }
                            if let group = exactMembership[a], exactMembership[b] == group { continue }
                            guard counts[a, default: 0] < DuplicateScanner.neighborLimit,
                                  counts[b, default: 0] < DuplicateScanner.neighborLimit else { result.truncated = true; continue }
                            if result.pairs.count == DuplicateScanner.pairLimit { result.truncated = true; full = true; break }
                            result.pairs.append(.init(a: a, b: b, score: c[x * n + y]))
                            counts[a, default: 0] += 1; counts[b, default: 0] += 1
                        }
                    }
                }
                if full { break outer }
            }
        }
        result.invalidCount = invalid.count
        return result
    }

    /// fp16 storage slightly perturbs length; renormalize so the dot product is the cosine, including at threshold edges.
    /// Returns false for a zero or non-finite vector.
    static func normalizedFloats(fromHalf source: UnsafePointer<Float16>, to destination: UnsafeMutablePointer<Float>) -> Bool {
        let dimension = Vectors.dimension
        Vectors.floats(fromHalf: source, count: dimension, to: destination)
        var norm: Float = 0
        #if canImport(Accelerate)
        vDSP_svesq(destination, 1, &norm, vDSP_Length(dimension))
        #else
        for k in 0..<dimension { norm += destination[k] * destination[k] }
        #endif
        guard norm.isFinite && norm > 0 else { return false }
        var scale = 1 / norm.squareRoot()
        #if canImport(Accelerate)
        vDSP_vsmul(destination, 1, &scale, destination, 1, vDSP_Length(dimension))
        #else
        for k in 0..<dimension { destination[k] *= scale }
        #endif
        return true
    }

    static func clusters(pairs: [DuplicatePair], exactMembership: [Int64: Int]) -> [[Int64]] {
        let sorted = pairs.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.a != $1.a { return $0.a < $1.a }
            return $0.b < $1.b
        }
        var groups: [[Int64]] = [], membership: [Int64: Int] = [:]
        func mayJoin(_ file: Int64, _ group: [Int64]) -> Bool {
            guard let exact = exactMembership[file] else { return true }
            return !group.contains { exactMembership[$0] == exact }
        }
        for pair in sorted {
            let ag = membership[pair.a], bg = membership[pair.b]
            if ag == nil && bg == nil {
                membership[pair.a] = groups.count; membership[pair.b] = groups.count
                groups.append([pair.a, pair.b])
            } else if let ag, bg == nil, groups[ag][0] == pair.a, mayJoin(pair.b, groups[ag]) {
                groups[ag].append(pair.b); membership[pair.b] = ag
            } else if let bg, ag == nil, groups[bg][0] == pair.b, mayJoin(pair.a, groups[bg]) {
                groups[bg].append(pair.a); membership[pair.a] = bg
            }
        }
        return groups
    }
}
