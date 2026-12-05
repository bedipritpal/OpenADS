// Per-table-handle cap on held record locks, for remote (server) tables.
// 0 = unlimited (default). openads_serverd sets it from the ini key
// table_record_lock_limit. Process-wide; not used by local or embedded opens.
#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>

namespace openads::engine {

inline std::atomic<std::uint32_t>& table_record_lock_limit_ref() noexcept {
    static std::atomic<std::uint32_t> v{0};
    return v;
}
inline void set_table_record_lock_limit(std::uint32_t n) noexcept {
    table_record_lock_limit_ref().store(n, std::memory_order_relaxed);
}
inline std::uint32_t table_record_lock_limit() noexcept {
    return table_record_lock_limit_ref().load(std::memory_order_relaxed);
}
// True when one more lock would pass the cap.
inline bool table_record_lock_limit_reached(std::size_t held) noexcept {
    const std::uint32_t lim = table_record_lock_limit();
    return lim != 0 && held >= lim;
}

}  // namespace openads::engine
