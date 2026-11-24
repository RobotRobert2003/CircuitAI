#ifndef CIRCUIT_ALLIED_RESERVATIONS_H
#define CIRCUIT_ALLIED_RESERVATIONS_H

#include <algorithm>
#include <array>
#include <bit>
#include <cassert>
#include <cstdint>
#include <limits>
#include <map>
#include <memory>
#include <tuple>
#include <vector>

namespace circuit { namespace allied_layout {

// Half-open cell rectangles. No engine or UnitDef ownership crosses AI instances.
struct Rect {
    int x1, z1, x2, z2;
    bool Valid() const { return x1 >= 0 && z1 >= 0 && x1 < x2 && z1 < z2; }
    bool Overlaps(const Rect& r) const {
        return x1 < r.x2 && r.x1 < x2 && z1 < r.z2 && r.z1 < z2;
    }
};

// One spatial index per priority tier. Queries retain footprint-local cost;
// lifecycle mutations update at most three indexes, not a scan on each ask.
class CoverageIndex {
public:
    // O(footprint pages + occupied footprint cells), independent of claim count.
    // No map/hash lookup, allocation, or reservation traversal on this path.
    bool OverlapsOther(int owner, const Rect& rect) const {
        if (!rect.Valid()) return false;
        const int lastZ = std::min((rect.z2 - 1) / pageCells, int(pages.size()) - 1);
        for (int pz = rect.z1 / pageCells; pz <= lastZ; ++pz) {
            const auto& row = pages[pz];
            const int lastX = std::min((rect.x2 - 1) / pageCells, int(row.size()) - 1);
            for (int px = rect.x1 / pageCells; px <= lastX; ++px) {
                const auto& page = row[px];
                if (!page) continue;
                if (!page->fullOwners.empty()
                    && (page->fullOwners.size() > 1 || page->fullOwners.begin()->first != owner)) return true;
                const auto& partial = page->partial;
                if (!partial || (partial->owners.size() == 1 && partial->owners.begin()->first == owner)) continue;
                const Rect local = InPage(rect, px, pz);
                const uint32_t mask = (~uint32_t{0} << local.x1) & (~uint32_t{0} >> (pageCells - local.x2));
                for (int z = local.z1; z < local.z2; ++z) {
                    uint32_t occupied = partial->occupied[z] & mask;
                    if (occupied && partial->owners.size() == 1) return true;
                    while (occupied) {
                        const int x = std::countr_zero(occupied);
                        const Cell& cell = partial->cells[z * pageCells + x];
                        if (cell.owners > 1 || cell.ownerXor != owner) return true;
                        occupied &= occupied - 1;
                    }
                }
            }
        }
        return false;
    }
    static constexpr int pageCells = 32;
    struct Cell {
        uint32_t owners = 0;
        int ownerXor = 0;
    };
    struct Coverage {
        std::array<uint32_t, pageCells * pageCells> counts{};
        int cells = 0;
    };
    struct PartialPage {
        std::array<Cell, pageCells * pageCells> cells{};
        std::array<uint32_t, pageCells> occupied{};
        // Mutations use the tree; size()/begin() are constant-time summaries.
        std::map<int, Coverage> owners;
    };
    struct Page {
        // Complete pages need no per-cell raster update or cell storage.
        std::map<int, uint32_t> fullOwners;
        std::unique_ptr<PartialPage> partial;
    };
    static Rect InPage(const Rect& r, int px, int pz) {
        const int x = px * pageCells, z = pz * pageCells;
        return {std::max(0, r.x1 - x), std::max(0, r.z1 - z),
                std::min(pageCells, r.x2 - x), std::min(pageCells, r.z2 - z)};
    }
    void ChangeCells(int owner, const Rect& rect, bool add) {
        const int lastZ = (rect.z2 - 1) / pageCells, lastX = (rect.x2 - 1) / pageCells;
        if (add && pages.size() <= size_t(lastZ)) pages.resize(size_t(lastZ) + 1);
        for (int pz = rect.z1 / pageCells; pz <= lastZ; ++pz) {
            auto& row = pages[pz];
            if (add && row.size() <= size_t(lastX)) row.resize(size_t(lastX) + 1);
            for (int px = rect.x1 / pageCells; px <= lastX; ++px) {
                auto& page = row[px];
                if (add && !page) page = std::make_unique<Page>();
                assert(page);
                const Rect local = InPage(rect, px, pz);
                if (local.x1 == 0 && local.z1 == 0 && local.x2 == pageCells && local.z2 == pageCells) {
                    auto it = add ? page->fullOwners.try_emplace(owner, 0).first : page->fullOwners.find(owner);
                    assert(it != page->fullOwners.end());
                    if (add) {
                        assert(it->second != std::numeric_limits<uint32_t>::max());
                        ++it->second;
                    } else {
                        assert(it->second > 0);
                        if (--it->second == 0) page->fullOwners.erase(it);
                    }
                    if (page->fullOwners.empty() && !page->partial) page.reset();
                    continue;
                }
                if (add && !page->partial) page->partial = std::make_unique<PartialPage>();
                assert(page->partial);
                auto& partial = *page->partial;
                auto it = add ? partial.owners.try_emplace(owner).first : partial.owners.find(owner);
                assert(it != partial.owners.end());
                Coverage& coverage = it->second;
                for (int z = local.z1; z < local.z2; ++z) {
                    for (int x = local.x1; x < local.x2; ++x) {
                        const int index = z * pageCells + x;
                        uint32_t& count = coverage.counts[index];
                        Cell& cell = partial.cells[index];
                        if (add) {
                            assert(count != std::numeric_limits<uint32_t>::max());
                            if (count++ == 0) {
                                ++coverage.cells;
                                ++cell.owners;
                                cell.ownerXor ^= owner;
                                partial.occupied[z] |= uint32_t{1} << x;
                            }
                        } else {
                            assert(count > 0);
                            if (--count == 0) {
                                --coverage.cells;
                                --cell.owners;
                                cell.ownerXor ^= owner;
                                if (cell.owners == 0) partial.occupied[z] &= ~(uint32_t{1} << x);
                            }
                        }
                    }
                }
                if (coverage.cells == 0) partial.owners.erase(it);
                if (partial.owners.empty()) page->partial.reset();
                if (page->fullOwners.empty() && !page->partial) page.reset();
            }
        }
    }
    std::vector<std::vector<std::unique_ptr<Page>>> pages;
};

class Reservations {
public:
    // EXIT (D-343): a factory exit corridor, shared in addition to its ZONE
    // entry so teammates can keep the corridor's far end open for ships.
    enum Kind { SLOT, ZONE, EXIT, TASK, STRUCTURE, COMMITTED_SLOT, COMMITTED_ZONE };
    using Key = std::tuple<int, int, int>; // owner team, kind, local ID
    uint64_t Revision() const { return revision; }
    // Script policy chooses the tier: generic=0, AIR=1, TECH=2. Existing
    // construction and factory access always block every tier. Role changes
    // reindex only this owner's entries; hot queries never traverse entries.
    void SetPriority(int owner, int priority) {
        priority = std::clamp(priority, 0, 2);
        if (Priority(owner) == priority) return;
        const auto begin = entries.lower_bound(Key(owner, SLOT, std::numeric_limits<int>::min()));
        for (auto it = begin; it != entries.end() && std::get<0>(it->first) == owner; ++it)
            ChangeEntry(owner, std::get<1>(it->first), it->second, false);
        priorities[owner] = priority;
        for (auto it = begin; it != entries.end() && std::get<0>(it->first) == owner; ++it)
            ChangeEntry(owner, std::get<1>(it->first), it->second, true);
        ++revision;
    }
    // Simulation-thread transaction for ordinary placement. Retry keeps the
    // same claim without allocation/index churn; another team's later claim
    // is still checked. Tests: allied_reservations_test.
    bool ClaimTask(int owner, int& id, const Rect& rect) {
        if (!rect.Valid() || OverlapsOther(owner, rect)) return false;
        if (id == 0) {
            if (nextTaskId == std::numeric_limits<int>::max()) return false;
            id = ++nextTaskId;
        }
        const auto it = entries.find(Key(owner, TASK, id));
        if (it != entries.end() && Equal(it->second, rect)) return true;
        Put(owner, TASK, id, rect);
        return true;
    }
    void ReleaseTask(int owner, int& id) {
        if (id != 0) Erase(owner, TASK, id);
        id = 0;
    }
    void RemoveKind(int owner, Kind kind) {
        if (kind == SLOT) RemoveKind(owner, COMMITTED_SLOT);
        if (kind == ZONE) RemoveKind(owner, COMMITTED_ZONE);
        auto it = entries.lower_bound(Key(owner, kind, std::numeric_limits<int>::min()));
        while (it != entries.end() && std::get<0>(it->first) == owner && std::get<1>(it->first) == kind) {
            ChangeEntry(owner, std::get<1>(it->first), it->second, false);
            it = entries.erase(it);
            ++revision;
        }
    }
    static bool Equal(const Rect& a, const Rect& b) {
        return a.x1 == b.x1 && a.z1 == b.z1 && a.x2 == b.x2 && a.z2 == b.z2;
    }
    void Put(int owner, Kind kind, int id, const Rect& rect) {
        if (kind == COMMITTED_SLOT) Erase(owner, SLOT, id);
        if (kind == COMMITTED_ZONE) Erase(owner, ZONE, id);
        ++revision;
        Erase(owner, kind, id);
        if (!rect.Valid()) return;
        entries.emplace(Key(owner, kind, id), rect);
        ChangeEntry(owner, kind, rect, true);
    }
    void Erase(int owner, Kind kind, int id) {
        if (kind == SLOT) Erase(owner, COMMITTED_SLOT, id);
        if (kind == ZONE) Erase(owner, COMMITTED_ZONE, id);
        ++revision;
        const auto it = entries.find(Key(owner, kind, id));
        if (it == entries.end()) return;
        ChangeEntry(owner, std::get<1>(it->first), it->second, false);
        entries.erase(it);
    }
    void RemoveOwner(int owner) {
        ++revision;
        // Owner is the leading key: unrelated teams need not be scanned.
        auto it = entries.lower_bound(Key(owner, SLOT, std::numeric_limits<int>::min()));
        while (it != entries.end() && std::get<0>(it->first) == owner) {
            ChangeEntry(owner, std::get<1>(it->first), it->second, false);
            it = entries.erase(it);
        }
    }
    bool OverlapsOther(int owner, const Rect& rect) const {
        return tiers[Priority(owner)].OverlapsOther(owner, rect);
    }
    // Ordinary placement must not inherit district-planning priority. Tier zero
    // already contains every claim; no owner scan or temporary priority mutation.
    bool OverlapsAnyOther(int owner, const Rect& rect) const {
        return tiers[0].OverlapsOther(owner, rect);
    }
    // Planning-time admission: reclaim may overlap standing structures, never
    // an existing build or district (including the requesting owner's plans).
    bool CanClear(const Rect& rect) const {
        if (!rect.Valid()) return false;
        for (const auto& entry : entries)
            if (std::get<1>(entry.first) != STRUCTURE && entry.second.Overlaps(rect)) return false;
        return true;
    }
    size_t Size() const { return entries.size(); }
    // D-343: visit the rectangles of other owners' entries of one kind that
    // overlap a window. O(entries); used only by bounded, planning-time naval
    // path checks, never per frame.
    template <class Visit> void ForEachOther(int owner, Kind kind, const Rect& window, Visit&& visit) const {
        for (const auto& entry : entries) {
            if (std::get<0>(entry.first) != owner && (std::get<1>(entry.first) == kind || (kind == SLOT && std::get<1>(entry.first) == COMMITTED_SLOT) || (kind == ZONE && std::get<1>(entry.first) == COMMITTED_ZONE)) && entry.second.Overlaps(window))
                visit(entry.second);
        }
    }
    // Lolcannon clearing (owner 2026-11-24): every other owner's entry over a window that the
    // asker's own queries see (its tier), with its key. O(entries); planning time only.
    template <class Visit> void ForEachBlockingOther(int asker, const Rect& window, Visit&& visit) const {
        for (const auto& entry : entries) {
            const int owner = std::get<0>(entry.first), kind = std::get<1>(entry.first);
            if (owner == asker || !entry.second.Overlaps(window)) continue;
            if (Priority(asker) > LastTier(owner, kind)) continue;
            visit(owner, kind, std::get<2>(entry.first), entry.second);
        }
    }
private:
    int nextTaskId = 0;
    uint64_t revision = 0;
    int Priority(int owner) const {
        const auto it = priorities.find(owner);
        return it == priorities.end() ? 0 : it->second;
    }
    int LastTier(int owner, int kind) const {
        return kind == TASK || kind == STRUCTURE || kind == EXIT || kind == COMMITTED_SLOT || kind == COMMITTED_ZONE
            ? 2 : Priority(owner);
    }
    void ChangeEntry(int owner, int kind, const Rect& rect, bool add) {
        for (int tier = 0; tier <= LastTier(owner, kind); ++tier)
            tiers[tier].ChangeCells(owner, rect, add);
    }
    std::array<CoverageIndex, 3> tiers;
    std::map<int, int> priorities;
    std::map<Key, Rect> entries;
};

}} // namespace circuit::allied_layout
#endif
