// std::sort as the Microsoft STL implements it (github.com/microsoft/STL, stl/inc/algorithm
// and __msvc_heap_algorithms.hpp: _Sort_unchecked and the functions it calls), with the
// names shortened and the debug checks dropped.
//
// Substrata's lightmapper bot runs on Windows, so the lightmap UV layout it bakes with depends
// on how MSVC's std::sort orders rectangles of equal area in glare-core ShelfPack. Other
// standard libraries order ties differently. build_unwrap.sh compiles ShelfPack with this in
// place of std::sort, and the Swift port (MSVCSort.swift) follows it line for line.
#pragma once
#include <algorithm>
#include <cstddef>
#include <utility>

namespace msvc {

template <class It, class Pr>
It insertion_sort(const It first, const It last, Pr pred) {
    if (first != last) {
        for (It mid = first; ++mid != last;) {
            It hole = mid;
            auto val(std::move(*mid));
            if (pred(val, *first)) {
                std::move_backward(first, mid, ++hole);
                *first = std::move(val);
            } else {
                for (It prev = hole; pred(val, *--prev); hole = prev) {
                    *hole = std::move(*prev);
                }
                *hole = std::move(val);
            }
        }
    }
    return last;
}

template <class It, class Pr>
void med3(It first, It mid, It last, Pr pred) {
    using std::swap;
    if (pred(*mid, *first)) swap(*mid, *first);
    if (pred(*last, *mid)) {
        swap(*last, *mid);
        if (pred(*mid, *first)) swap(*mid, *first);
    }
}

template <class It, class Pr>
void guess_median(It first, It mid, It last, Pr pred) {
    const std::ptrdiff_t count = last - first;
    if (40 < count) {
        const std::ptrdiff_t step = (count + 1) >> 3;
        const std::ptrdiff_t two_step = step << 1;
        med3(first, first + step, first + two_step, pred);
        med3(mid - step, mid, mid + step, pred);
        med3(last - two_step, last - step, last, pred);
        med3(first + step, mid, last - step, pred);
    } else {
        med3(first, mid, last, pred);
    }
}

template <class It, class Pr>
std::pair<It, It> partition_by_pivot(It first, It pfirst, It last, Pr pred) {
    using std::swap;
    It plast = pfirst + 1;
    while (first < pfirst && !pred(*(pfirst - 1), *pfirst) && !pred(*pfirst, *(pfirst - 1))) --pfirst;
    while (plast < last && !pred(*plast, *pfirst) && !pred(*pfirst, *plast)) ++plast;
    It gfirst = plast;
    It glast = pfirst;
    for (;;) {
        for (; gfirst < last; ++gfirst) {
            if (pred(*pfirst, *gfirst)) {
                continue;
            } else if (pred(*gfirst, *pfirst)) {
                break;
            } else if (plast != gfirst) {
                swap(*plast, *gfirst);
                ++plast;
            } else {
                ++plast;
            }
        }
        for (; first < glast; --glast) {
            const It glast_prev = glast - 1;
            if (pred(*glast_prev, *pfirst)) {
                continue;
            } else if (pred(*pfirst, *glast_prev)) {
                break;
            } else if (--pfirst != glast_prev) {
                swap(*pfirst, *glast_prev);
            }
        }
        if (glast == first && gfirst == last) return std::pair<It, It>(pfirst, plast);
        if (glast == first) {
            if (plast != gfirst) swap(*pfirst, *plast);
            ++plast;
            swap(*pfirst, *gfirst);
            ++pfirst;
            ++gfirst;
        } else if (gfirst == last) {
            if (--glast != --pfirst) swap(*glast, *pfirst);
            swap(*pfirst, *--plast);
        } else {
            swap(*gfirst, *--glast);
            ++gfirst;
        }
    }
}

template <class It, class Ty, class Pr>
void push_heap_by_index(It first, std::ptrdiff_t hole, std::ptrdiff_t top, Ty&& val, Pr pred) {
    for (std::ptrdiff_t idx = (hole - 1) >> 1; top < hole && pred(*(first + idx), val); idx = (hole - 1) >> 1) {
        *(first + hole) = std::move(*(first + idx));
        hole = idx;
    }
    *(first + hole) = std::forward<Ty>(val);
}

template <class It, class Ty, class Pr>
void pop_heap_hole_by_index(It first, std::ptrdiff_t hole, std::ptrdiff_t bottom, Ty&& val, Pr pred) {
    const std::ptrdiff_t top = hole;
    std::ptrdiff_t idx = hole;
    const std::ptrdiff_t max_sequence_non_leaf = (bottom - 1) >> 1;
    while (idx < max_sequence_non_leaf) {
        idx = 2 * idx + 2;
        if (pred(*(first + idx), *(first + (idx - 1)))) --idx;
        *(first + hole) = std::move(*(first + idx));
        hole = idx;
    }
    if (idx == max_sequence_non_leaf && bottom % 2 == 0) {
        *(first + hole) = std::move(*(first + (bottom - 1)));
        hole = bottom - 1;
    }
    push_heap_by_index(first, hole, top, std::forward<Ty>(val), pred);
}

template <class It, class Pr>
void make_heap(It first, It last, Pr pred) {
    std::ptrdiff_t bottom = last - first;
    for (std::ptrdiff_t hole = bottom >> 1; hole > 0;) {
        --hole;
        auto val(std::move(*(first + hole)));
        pop_heap_hole_by_index(first, hole, bottom, std::move(val), pred);
    }
}

template <class It, class Pr>
void pop_heap(It first, It last, Pr pred) {
    if (2 <= last - first) {
        --last;
        auto val(std::move(*last));
        *last = std::move(*first);
        pop_heap_hole_by_index(first, std::ptrdiff_t(0), std::ptrdiff_t(last - first), std::move(val), pred);
    }
}

template <class It, class Pr>
void sort_heap(It first, It last, Pr pred) {
    for (; last - first >= 2; --last) msvc::pop_heap(first, last, pred);
}

template <class It, class Pr>
void sort_unchecked(It first, It last, std::ptrdiff_t ideal, Pr pred) {
    for (;;) {
        if (last - first <= 32) {
            insertion_sort(first, last, pred);
            return;
        }
        if (ideal <= 0) {
            msvc::make_heap(first, last, pred);
            msvc::sort_heap(first, last, pred);
            return;
        }
        // _Partition_by_median_guess_unchecked
        const It pivot = first + ((last - first) >> 1);
        guess_median(first, pivot, last - 1, pred);
        auto mid = partition_by_pivot(first, pivot, last, pred);
        ideal = (ideal >> 1) + (ideal >> 2);
        if (mid.first - first < last - mid.second) {
            sort_unchecked(first, mid.first, ideal, pred);
            first = mid.second;
        } else {
            sort_unchecked(mid.second, last, ideal, pred);
            last = mid.first;
        }
    }
}

template <class It, class Pr>
void sort(It first, It last, Pr pred) {
    sort_unchecked(first, last, last - first, pred);
}

} // namespace msvc
