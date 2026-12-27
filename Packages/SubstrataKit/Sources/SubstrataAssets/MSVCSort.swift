/// `std::sort` as the Microsoft STL implements it (github.com/microsoft/STL: `_Sort_unchecked`
/// and the functions it calls), line for line, so that elements that compare equal end up in
/// the same order as in code built with Visual Studio. Substrata's lightmapper bot is, and its
/// lightmap layouts depend on that order (see `LightmapUnwrap`).
/// `Tools/GoldenFixtures/msvc_sort.h` is the same code in C++.
enum MSVCSort {
    static func sort<T>(_ a: inout [T], by pred: (T, T) -> Bool) {
        a.withUnsafeMutableBufferPointer { buf in
            sortUnchecked(buf, 0, buf.count, buf.count, pred)
        }
    }

    private typealias Buf<T> = UnsafeMutableBufferPointer<T>

    private static func sortUnchecked<T>(_ a: Buf<T>, _ first0: Int, _ last0: Int, _ ideal0: Int, _ pred: (T, T) -> Bool) {
        var first = first0, last = last0, ideal = ideal0
        while true {
            if last - first <= 32 {
                insertionSort(a, first, last, pred)
                return
            }
            if ideal <= 0 {
                makeHeap(a, first, last, pred)
                sortHeap(a, first, last, pred)
                return
            }
            // _Partition_by_median_guess_unchecked
            let pivot = first + ((last - first) >> 1)
            guessMedian(a, first, pivot, last - 1, pred)
            let mid = partitionByPivot(a, first, pivot, last, pred)
            ideal = (ideal >> 1) + (ideal >> 2)
            if mid.0 - first < last - mid.1 {
                sortUnchecked(a, first, mid.0, ideal, pred)
                first = mid.1
            } else {
                sortUnchecked(a, mid.1, last, ideal, pred)
                last = mid.0
            }
        }
    }

    private static func insertionSort<T>(_ a: Buf<T>, _ first: Int, _ last: Int, _ pred: (T, T) -> Bool) {
        guard first != last else { return }
        var mid = first + 1
        while mid != last {
            var hole = mid
            let val = a[mid]
            if pred(val, a[first]) {
                // _Move_backward_unchecked(first, mid, hole + 1)
                var i = mid
                while i > first {
                    a[i] = a[i - 1]
                    i -= 1
                }
                a[first] = val
            } else {
                var prev = hole - 1
                while pred(val, a[prev]) {
                    a[hole] = a[prev]
                    hole = prev
                    prev -= 1
                }
                a[hole] = val
            }
            mid += 1
        }
    }

    private static func med3<T>(_ a: Buf<T>, _ first: Int, _ mid: Int, _ last: Int, _ pred: (T, T) -> Bool) {
        if pred(a[mid], a[first]) { a.swapAt(mid, first) }
        if pred(a[last], a[mid]) {
            a.swapAt(last, mid)
            if pred(a[mid], a[first]) { a.swapAt(mid, first) }
        }
    }

    private static func guessMedian<T>(_ a: Buf<T>, _ first: Int, _ mid: Int, _ last: Int, _ pred: (T, T) -> Bool) {
        let count = last - first
        if 40 < count {
            let step = (count + 1) >> 3
            let twoStep = step << 1
            med3(a, first, first + step, first + twoStep, pred)
            med3(a, mid - step, mid, mid + step, pred)
            med3(a, last - twoStep, last - step, last, pred)
            med3(a, first + step, mid, last - step, pred)
        } else {
            med3(a, first, mid, last, pred)
        }
    }

    private static func partitionByPivot<T>(_ a: Buf<T>, _ first: Int, _ pfirst0: Int, _ last: Int,
                                            _ pred: (T, T) -> Bool) -> (Int, Int) {
        var pfirst = pfirst0
        var plast = pfirst + 1
        while first < pfirst && !pred(a[pfirst - 1], a[pfirst]) && !pred(a[pfirst], a[pfirst - 1]) { pfirst -= 1 }
        while plast < last && !pred(a[plast], a[pfirst]) && !pred(a[pfirst], a[plast]) { plast += 1 }
        var gfirst = plast
        var glast = pfirst
        while true {
            while gfirst < last {
                if pred(a[pfirst], a[gfirst]) {
                    // continue
                } else if pred(a[gfirst], a[pfirst]) {
                    break
                } else if plast != gfirst {
                    a.swapAt(plast, gfirst)
                    plast += 1
                } else {
                    plast += 1
                }
                gfirst += 1
            }
            while first < glast {
                let glastPrev = glast - 1
                if pred(a[glastPrev], a[pfirst]) {
                    // continue
                } else if pred(a[pfirst], a[glastPrev]) {
                    break
                } else {
                    pfirst -= 1
                    if pfirst != glastPrev { a.swapAt(pfirst, glastPrev) }
                }
                glast -= 1
            }
            if glast == first && gfirst == last { return (pfirst, plast) }
            if glast == first {
                if plast != gfirst { a.swapAt(pfirst, plast) }
                plast += 1
                a.swapAt(pfirst, gfirst)
                pfirst += 1
                gfirst += 1
            } else if gfirst == last {
                glast -= 1
                pfirst -= 1
                if glast != pfirst { a.swapAt(glast, pfirst) }
                plast -= 1
                a.swapAt(pfirst, plast)
            } else {
                glast -= 1
                a.swapAt(gfirst, glast)
                gfirst += 1
            }
        }
    }

    // Heap sort, for when quicksort has divided too many times.

    private static func pushHeapByIndex<T>(_ a: Buf<T>, _ first: Int, _ hole0: Int, _ top: Int, _ val: T, _ pred: (T, T) -> Bool) {
        var hole = hole0
        var idx = (hole - 1) >> 1
        while top < hole && pred(a[first + idx], val) {
            a[first + hole] = a[first + idx]
            hole = idx
            idx = (hole - 1) >> 1
        }
        a[first + hole] = val
    }

    private static func popHeapHoleByIndex<T>(_ a: Buf<T>, _ first: Int, _ hole0: Int, _ bottom: Int, _ val: T, _ pred: (T, T) -> Bool) {
        var hole = hole0
        let top = hole
        var idx = hole
        let maxSequenceNonLeaf = (bottom - 1) >> 1
        while idx < maxSequenceNonLeaf {
            idx = 2 * idx + 2
            if pred(a[first + idx], a[first + idx - 1]) { idx -= 1 }
            a[first + hole] = a[first + idx]
            hole = idx
        }
        if idx == maxSequenceNonLeaf && bottom % 2 == 0 {
            a[first + hole] = a[first + bottom - 1]
            hole = bottom - 1
        }
        pushHeapByIndex(a, first, hole, top, val, pred)
    }

    private static func makeHeap<T>(_ a: Buf<T>, _ first: Int, _ last: Int, _ pred: (T, T) -> Bool) {
        let bottom = last - first
        var hole = bottom >> 1
        while hole > 0 {
            hole -= 1
            let val = a[first + hole]
            popHeapHoleByIndex(a, first, hole, bottom, val, pred)
        }
    }

    private static func sortHeap<T>(_ a: Buf<T>, _ first: Int, _ last0: Int, _ pred: (T, T) -> Bool) {
        var last = last0
        while last - first >= 2 {
            // _Pop_heap_unchecked(first, last)
            let end = last - 1
            let val = a[end]
            a[end] = a[first]
            popHeapHoleByIndex(a, first, 0, end - first, val, pred)
            last -= 1
        }
    }
}
