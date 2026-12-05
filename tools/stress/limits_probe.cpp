// limits_probe: multi-table / multi-connection load probe for the per-session
// caps in openads_serverd (session_table_limit etc). Test tool only.
//
//   limits_probe seed <dir> <ntables>
//       Creates t0001..tNNNN.dbf, each with a production CDX tag (20 rows).
//   limits_probe run <port> <dir> <ntables> <ninstances> <churn_seconds>
//       Each "instance" is one connection that opens all ntables tables and
//       their CDX index and keeps them open (this is what hits the table cap).
//       Then, per instance, 3 "module window" threads each use their own
//       connection and open / navigate / close random tables for
//       churn_seconds, concurrently with the other instances.
//   Prints one summary line. Exit 0 always; the caller checks the counts.
#include "openads/ace.h"
#include "network/client.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <string>
#include <thread>
#include <vector>

using openads::network::RemoteConnection;

static std::string nm(int i) {
    char b[32];
    std::snprintf(b, sizeof b, "t%04d", i);
    return b;
}

static int seed(const std::string& dir, int n) {
    std::vector<UNSIGNED8> srv(dir.begin(), dir.end());
    srv.push_back(0);
    ADSHANDLE c = 0;
    if (AdsConnect60(srv.data(), ADS_LOCAL_SERVER, nullptr, nullptr, 0, &c)) {
        std::printf("seed: connect failed\n");
        return 2;
    }
    for (int i = 1; i <= n; ++i) {
        std::string t = nm(i) + ".dbf", x = nm(i) + ".cdx";
        std::vector<UNSIGNED8> tn(t.begin(), t.end());
        tn.push_back(0);
        std::vector<UNSIGNED8> xn(x.begin(), x.end());
        xn.push_back(0);
        UNSIGNED8 def[] = "ID,N,10,0;NAME,C,20,0";
        ADSHANDLE h = 0;
        if (AdsCreateTable(c, tn.data(), nullptr, ADS_CDX, ADS_ANSI, 0, 0, 0, def, &h)) {
            std::printf("seed: create %d failed\n", i);
            return 3;
        }
        UNSIGNED8 fid[] = "ID", fname[] = "NAME", abc[] = "abc";
        for (int r = 1; r <= 20; ++r) {
            AdsAppendRecord(h);
            AdsSetDouble(h, fid, r);
            AdsSetString(h, fname, abc, 3);
        }
        ADSHANDLE ix = 0;
        UNSIGNED8 tag[] = "ID", ex[] = "ID";
        if (AdsCreateIndex(h, xn.data(), tag, ex, nullptr, 0, 0, &ix)) {
            std::printf("seed: index %d failed\n", i);
            return 4;
        }
        AdsCloseTable(h);
    }
    AdsDisconnect(c);
    std::printf("seeded %d tables with CDX in %s\n", n, dir.c_str());
    return 0;
}

// seedrows <dir> <rows>: one table big.dbf with <rows> records.
static int seedrows(const std::string& dir, int rows) {
    std::vector<UNSIGNED8> srv(dir.begin(), dir.end());
    srv.push_back(0);
    ADSHANDLE c = 0;
    if (AdsConnect60(srv.data(), ADS_LOCAL_SERVER, nullptr, nullptr, 0, &c)) {
        std::printf("seedrows: connect failed\n");
        return 2;
    }
    UNSIGNED8 tn[] = "big.dbf", def[] = "ID,N,10,0;NAME,C,20,0", fid[] = "ID";
    ADSHANDLE h = 0;
    if (AdsCreateTable(c, tn, nullptr, ADS_CDX, ADS_ANSI, 0, 0, 0, def, &h)) {
        std::printf("seedrows: create failed\n");
        return 3;
    }
    for (int r = 1; r <= rows; ++r) {
        AdsAppendRecord(h);
        AdsSetDouble(h, fid, r);
    }
    {
        UNSIGNED8 xn[] = "big.cdx", tag[] = "ID", ex[] = "ID";
        ADSHANDLE ix = 0;
        if (AdsCreateIndex(h, xn, tag, ex, nullptr, 0, 0, &ix)) {
            std::printf("seedrows: index failed\n");
            return 4;
        }
    }
    AdsCloseTable(h);
    AdsDisconnect(c);
    std::printf("seeded big.dbf with %d rows in %s\n", rows, dir.c_str());
    return 0;
}

// locks <port> <dir> <n>: lock records 1..n on ONE remote table handle
// (shared open) and print how many were granted and the first refusal.
static int locks(int port, const std::string& dir, int n) {
    RemoteConnection rc;
    if (!rc.connect("127.0.0.1", static_cast<std::uint16_t>(port), dir).has_value()) {
        std::printf("LOCKS connect_failed\n");
        return 2;
    }
    auto t = rc.open_table("big.dbf", 1);  // OpenMode::Shared (0 is Read: locks are no-ops)
    if (!t.has_value()) {
        std::printf("LOCKS open_failed error=\"%s\"\n", t.error().message.c_str());
        return 3;
    }
    const auto id = t.value().id;
    // Opening the index makes the server bind its ABI table twin, which is the
    // path production apps (tables with CDX) take for record locks.
    auto ix = rc.open_index(id, "big.cdx");
    if (!ix.has_value() || ix.value().empty()) {
        std::printf("LOCKS index_open_failed\n");
        return 4;
    }
    int granted = 0, refused = 0;
    int first_refused = 0;
    std::string first_error;
    int first_code = 0;
    for (int r = 1; r <= n; ++r) {
        auto l = rc.lock_record(id, static_cast<std::uint32_t>(r));
        if (l.has_value()) { ++granted; continue; }
        if (refused++ == 0) { first_refused = r; first_error = l.error().message; first_code = l.error().code; }
        if (refused >= 3) break;
    }
    std::printf("LOCKS attempted=%d granted=%d refused=%d first_refused_recno=%d first_code=%d first_error=\"%s\"\n",
                n, granted, refused, first_refused, first_code, first_error.c_str());
    return 0;
}

int main(int argc, char** argv) {
    if (argc >= 4 && std::string(argv[1]) == "seedrows") return seedrows(argv[2], std::atoi(argv[3]));
    if (argc >= 5 && std::string(argv[1]) == "locks")
        return locks(std::atoi(argv[2]), argv[3], std::atoi(argv[4]));
    if (argc >= 4 && std::string(argv[1]) == "seed") return seed(argv[2], std::atoi(argv[3]));
    if (argc < 7 || std::string(argv[1]) != "run") {
        std::printf("usage: limits_probe seed <dir> <n> | run <port> <dir> <n> <instances> <churn_s>\n");
        return 1;
    }
    const int port = std::atoi(argv[2]);
    const std::string dir = argv[3];
    const int n = std::atoi(argv[4]);
    const int ninst = std::atoi(argv[5]);
    const int churn_s = std::atoi(argv[6]);

    std::atomic<int> opened{0}, refused{0}, idx_ok{0}, idx_fail{0}, conn_fail{0};
    std::atomic<int> churn_ok{0}, churn_fail{0};
    std::string first_error;
    std::atomic<bool> have_err{false};

    auto t0 = std::chrono::steady_clock::now();
    std::vector<std::thread> inst;
    for (int k = 0; k < ninst; ++k) {
        inst.emplace_back([&] {
            RemoteConnection rc;
            if (!rc.connect("127.0.0.1", static_cast<std::uint16_t>(port), dir).has_value()) {
                ++conn_fail;
                return;
            }
            std::vector<std::uint32_t> ids;
            for (int i = 1; i <= n; ++i) {
                auto r = rc.open_table(nm(i) + ".dbf");
                if (!r.has_value()) {
                    ++refused;
                    bool exp = false;
                    if (have_err.compare_exchange_strong(exp, true)) {
                        first_error = r.error().message;
                    }
                    continue;
                }
                ++opened;
                ids.push_back(r.value().id);
                auto x = rc.open_index(r.value().id, nm(i) + ".cdx");
                if (x.has_value() && !x.value().empty()) ++idx_ok; else ++idx_fail;
            }
            for (auto id : ids) rc.goto_top(id);

            std::vector<std::thread> win;
            for (int w = 0; w < 3; ++w) {
                win.emplace_back([&, w] {
                    RemoteConnection wc;
                    if (!wc.connect("127.0.0.1", static_cast<std::uint16_t>(port), dir).has_value()) {
                        ++conn_fail;
                        return;
                    }
                    std::mt19937 rng(std::random_device{}() + static_cast<unsigned>(w));
                    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(churn_s);
                    while (std::chrono::steady_clock::now() < end) {
                        int i = 1 + static_cast<int>(rng() % static_cast<unsigned>(n));
                        auto r = wc.open_table(nm(i) + ".dbf");
                        if (!r.has_value()) { ++churn_fail; continue; }
                        auto id = r.value().id;
                        wc.open_index(id, nm(i) + ".cdx");
                        wc.goto_top(id);
                        wc.skip(id, 1);
                        wc.close_table(id);
                        ++churn_ok;
                    }
                });
            }
            for (auto& t : win) t.join();
            // instance still holds all its tables open until here
        });
    }
    for (auto& t : inst) t.join();
    double s = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    std::printf(
        "RESULT instances=%d tables_per_instance=%d opened=%d refused=%d index_ok=%d "
        "index_fail=%d conn_fail=%d churn_ok=%d churn_fail=%d seconds=%.1f first_error=\"%s\"\n",
        ninst, n, opened.load(), refused.load(), idx_ok.load(), idx_fail.load(),
        conn_fail.load(), churn_ok.load(), churn_fail.load(), s,
        have_err.load() ? first_error.c_str() : "");
    return 0;
}
