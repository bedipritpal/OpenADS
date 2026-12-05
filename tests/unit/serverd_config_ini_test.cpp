#include "doctest.h"
#include "tools/serverd/config_ini.h"

#include <string>

using openads::serverd::IniConfig;
using openads::serverd::parse_ini;

namespace {

IniConfig parse_ok(const std::string& text) {
    IniConfig cfg;
    std::string err;
    bool ok = parse_ini(text, cfg, err);
    INFO("parse error: ", err);
    REQUIRE(ok);
    return cfg;
}

}  // namespace

TEST_CASE("parse_ini reads every recognised key") {
    auto cfg = parse_ok(
        "host = 127.0.0.1\n"
        "port = 6263\n"
        "backlog = 32\n"
        "max_sessions = 700\n"
        "http_port = 8080\n"
        "data = C:/app/data\n"
        "http_user = admin:secret\n"
        "auth_user = client:secret2\n");
    CHECK(cfg.has_host);
    CHECK(cfg.host == "127.0.0.1");
    CHECK(cfg.has_port);
    CHECK(cfg.port == 6263);
    CHECK(cfg.has_backlog);
    CHECK(cfg.backlog == 32);
    CHECK(cfg.has_max_sessions);
    CHECK(cfg.max_sessions == 700);
    CHECK(cfg.has_http_port);
    CHECK(cfg.http_port == 8080);
    CHECK(cfg.has_data);
    CHECK(cfg.data_dir == "C:/app/data");
    REQUIRE(cfg.http_users.size() == 1);
    CHECK(cfg.http_users[0].first == "admin");
    CHECK(cfg.http_users[0].second == "secret");
    REQUIRE(cfg.auth_users.size() == 1);
    CHECK(cfg.auth_users[0].first == "client");
    CHECK(cfg.auth_users[0].second == "secret2");
}

TEST_CASE("parse_ini leaves the has_* flags clear for absent keys") {
    auto cfg = parse_ok("port = 6262\n");
    CHECK(cfg.has_port);
    CHECK_FALSE(cfg.has_host);
    CHECK_FALSE(cfg.has_backlog);
    CHECK_FALSE(cfg.has_http_port);
    CHECK_FALSE(cfg.has_data);
    CHECK(cfg.http_users.empty());
    CHECK(cfg.auth_users.empty());
}

TEST_CASE("parse_ini ignores comments, blanks and a [server] header") {
    auto cfg = parse_ok(
        "# OpenADS server config\n"
        "; semicolon comment\n"
        "\n"
        "[server]\n"
        "   port   =   6263   \n");
    CHECK(cfg.has_port);
    CHECK(cfg.port == 6263);
}

TEST_CASE("parse_ini tolerates CRLF line endings") {
    auto cfg = parse_ok("host = 0.0.0.0\r\nport = 6262\r\n");
    CHECK(cfg.host == "0.0.0.0");
    CHECK(cfg.port == 6262);
}

TEST_CASE("parse_ini accepts dash/underscore aliases") {
    // '-' in a key folds to '_': one canonical spelling everywhere.
    auto cfg = parse_ok("http-port = 9000\ndata_dir = /var/lib/openads\n");
    CHECK(cfg.http_port == 9000);
    CHECK(cfg.data_dir == "/var/lib/openads");
}

TEST_CASE("parse_ini canonical underscore form for every phrase key") {
    auto cfg = parse_ok(
        "http_port = 9001\n"
        "enable_file_func = 1\n"
        "legacy_paths = 1\n"
        "error_log_path = C:/logs\n"
        "error_log_max = 500\n"
        "http_user = a:1\n"
        "auth_user = b:2\n"
        "max_sessions = 777\n");
    CHECK(cfg.http_port == 9001);
    CHECK(cfg.enable_file_func);
    CHECK(cfg.legacy_paths);
    CHECK(cfg.error_log_path == "C:/logs");
    CHECK(cfg.error_log_max_kb == 500);
    REQUIRE(cfg.http_users.size() == 1);
    REQUIRE(cfg.auth_users.size() == 1);
    CHECK(cfg.has_max_sessions);
    CHECK(cfg.max_sessions == 777);
    // dash forms land on the same fields
    auto dash = parse_ok(
        "enable-file-func = 1\nlegacy-paths = 1\nerror-log-max = 42\n"
        "http-user = u:p\nauth-user = x:y\nmax-sessions = 12\n");
    CHECK(dash.enable_file_func);
    CHECK(dash.legacy_paths);
    CHECK(dash.error_log_max_kb == 42);
    REQUIRE(dash.http_users.size() == 1);
    REQUIRE(dash.auth_users.size() == 1);
    CHECK(dash.max_sessions == 12);
}

TEST_CASE("parse_ini max_sessions accepts dash alias and zero") {
    auto cfg = parse_ok("max-sessions = 1000\n");
    CHECK(cfg.has_max_sessions);
    CHECK(cfg.max_sessions == 1000);
    auto underscore = parse_ok("max_sessions = 1000\n");
    CHECK(underscore.max_sessions == 1000);
    auto zero = parse_ok("maxsessions = 0\n");
    CHECK(zero.has_max_sessions);
    CHECK(zero.max_sessions == 0);   // 0 = unlimited (valid)
    IniConfig bad;
    std::string err;
    CHECK_FALSE(parse_ini("max_sessions = -5\n", bad, err));
    CHECK(err.find("max_sessions") != std::string::npos);
}

TEST_CASE("parse_ini session_table_limit") {
    auto cfg = parse_ok("session_table_limit = 1024\n");
    CHECK(cfg.has_session_table_limit);
    CHECK(cfg.session_table_limit == 1024);
    // dash form folds to the same key; bare alias also accepted
    auto dash = parse_ok("session-table-limit = 512\n");
    CHECK(dash.has_session_table_limit);
    CHECK(dash.session_table_limit == 512);
    auto bare = parse_ok("sessiontablelimit = 0\n");
    CHECK(bare.has_session_table_limit);
    CHECK(bare.session_table_limit == 0);   // 0 = unlimited (valid)
    IniConfig bad;
    std::string err;
    CHECK_FALSE(parse_ini("session_table_limit = -5\n", bad, err));
    CHECK(err.find("session_table_limit") != std::string::npos);
    CHECK_FALSE(parse_ini("session_table_limit = many\n", bad, err));
    // absent: flag clear, default stays 256
    auto absent = parse_ok("port = 6262\n");
    CHECK_FALSE(absent.has_session_table_limit);
    CHECK(absent.session_table_limit == 0);
    CHECK(absent.session_record_lock_limit == 0);
    CHECK(absent.session_file_limit == 32);
    auto lim = parse_ok("session_record_lock_limit = 9000\nsession_file_limit = 0\n");
    CHECK(lim.has_session_record_lock_limit);
    CHECK(lim.session_record_lock_limit == 9000);
    CHECK(lim.has_session_file_limit);
    CHECK(lim.session_file_limit == 0);
}

TEST_CASE("parse_ini EnableFileFunc") {
    auto cfg = parse_ok("EnableFileFunc = 1\n");
    CHECK(cfg.has_enable_file_func);
    CHECK(cfg.enable_file_func);
    auto off = parse_ok("enable_file_func = false\n");
    CHECK(off.has_enable_file_func);
    CHECK_FALSE(off.enable_file_func);
}

TEST_CASE("parse_ini collects repeated http_user lines") {
    auto cfg = parse_ok("http_user = a:1\nhttp_user = b:2\n");
    REQUIRE(cfg.http_users.size() == 2);
    CHECK(cfg.http_users[0].first == "a");
    CHECK(cfg.http_users[1].first == "b");
}

TEST_CASE("parse_ini rejects an out-of-range port") {
    IniConfig cfg;
    std::string err;
    CHECK_FALSE(parse_ini("port = 99999\n", cfg, err));
    CHECK(err.find("port") != std::string::npos);
}

TEST_CASE("parse_ini rejects a non-numeric port") {
    IniConfig cfg;
    std::string err;
    CHECK_FALSE(parse_ini("port = abc\n", cfg, err));
}

TEST_CASE("parse_ini rejects an unknown key with a line number") {
    IniConfig cfg;
    std::string err;
    CHECK_FALSE(parse_ini("port = 6262\nfoo = bar\n", cfg, err));
    CHECK(err.find("line 2") != std::string::npos);
    CHECK(err.find("foo") != std::string::npos);
}

TEST_CASE("parse_ini rejects http_user without a colon") {
    IniConfig cfg;
    std::string err;
    CHECK_FALSE(parse_ini("http_user = adminsecret\n", cfg, err));
}

TEST_CASE("parse_ini ignores malformed auth_user entries, keeps valid ones") {
    // Operator rule: one bad auth_user line must not stop the server or
    // block the other users; the affected user cannot log in until fixed.
    IniConfig cfg;
    std::string err;
    REQUIRE(parse_ini(
        "auth_user = alice:pw1\n"
        "auth_user = user-paswd\n"      // no colon: ignored
        "auth_user = :pw\n"            // empty user: ignored
        "auth_user = bob:\n"           // empty password: ignored
        "auth_user = carol:pw3\n",
        cfg, err));
    REQUIRE(cfg.auth_users.size() == 2);
    CHECK(cfg.auth_users[0].first == "alice");
    CHECK(cfg.auth_users[1].first == "carol");
}

TEST_CASE("parse_ini all-malformed auth_user parses with an empty list") {
    // The file itself is valid; zero valid entries is the callers'
    // decision (startup anonymous check / reload keep-last-good).
    IniConfig cfg;
    std::string err;
    REQUIRE(parse_ini("auth_user = user-paswd\n", cfg, err));
    CHECK(cfg.auth_users.empty());
}

TEST_CASE("parse_ini rejects a line with no equals sign") {
    IniConfig cfg;
    std::string err;
    CHECK_FALSE(parse_ini("port 6262\n", cfg, err));
}

TEST_CASE("allow_anonymous defaults closed and validates explicit boolean") {
    IniConfig cfg;
    std::string err;
    REQUIRE(parse_ini("", cfg, err));
    CHECK_FALSE(cfg.has_allow_anonymous);
    CHECK_FALSE(cfg.allow_anonymous);
    REQUIRE(parse_ini("allow-anonymous = true\n", cfg, err));
    CHECK(cfg.has_allow_anonymous);
    CHECK(cfg.allow_anonymous);
    REQUIRE(parse_ini("allow_anonymous = false\n", cfg, err));
    CHECK_FALSE(cfg.allow_anonymous);
    CHECK_FALSE(parse_ini("allow_anonymous = typo\n", cfg, err));
}

TEST_CASE("mtfix41 established idle setting strict parse and default never") {
    auto defaults=parse_ok("");
    CHECK_FALSE(defaults.has_established_session_idle_seconds);
    CHECK(defaults.established_session_idle_seconds==0);
    auto zero=parse_ok("established_session_idle_seconds = 0\n");
    CHECK(zero.has_established_session_idle_seconds); CHECK(zero.established_session_idle_seconds==0);
    auto positive=parse_ok("established-session-idle-seconds = 3600\n");
    CHECK(positive.established_session_idle_seconds==3600);
    auto max=parse_ok("established_session_idle_seconds = 4294967295\n");
    CHECK(max.established_session_idle_seconds==4294967295u);
    for(const char* value : {"-1","abc","1s","4294967296","184467440737095516160"}) {
        openads::serverd::IniConfig bad; std::string error;
        CHECK_FALSE(openads::serverd::parse_ini(std::string("established_session_idle_seconds = ")+value+"\n",bad,error));
    }
}

TEST_CASE("diagnostics master is absent OFF and accepts explicit admin config only") {
    auto absent = parse_ok("port=6262\n");
    CHECK_FALSE(absent.has_diagnostics);
    CHECK_FALSE(absent.diagnostics);
    for (auto value : {"1", "true", "yes", "on"}) {
        auto cfg = parse_ok(std::string("diagnostics=") + value + "\n");
        CHECK(cfg.has_diagnostics);
        CHECK(cfg.diagnostics);
    }
    for (auto value : {"0", "false", "no", "off"}) {
        auto cfg = parse_ok(std::string("diagnostics=") + value + "\n");
        CHECK(cfg.has_diagnostics);
        CHECK_FALSE(cfg.diagnostics);
    }
    IniConfig cfg; std::string error;
    CHECK_FALSE(parse_ini("diagnostics=environment\n", cfg, error));
}

TEST_CASE("parse_ini table_record_lock_limit") {
    auto absent = parse_ok("port = 6262\n");
    CHECK_FALSE(absent.has_table_record_lock_limit);
    CHECK(absent.table_record_lock_limit == 0);   // default = unlimited
    auto v = parse_ok("table_record_lock_limit = 4096\n");
    CHECK(v.has_table_record_lock_limit);
    CHECK(v.table_record_lock_limit == 4096);
    auto zero = parse_ok("tablerecordlocklimit = 0\n");
    CHECK(zero.has_table_record_lock_limit);
    CHECK(zero.table_record_lock_limit == 0);
    auto big = parse_ok("table_record_lock_limit = 4294967295\n");
    CHECK(big.table_record_lock_limit == 4294967295u);
    IniConfig bad;
    std::string err;
    CHECK_FALSE(parse_ini("table_record_lock_limit = -1\n", bad, err));
    CHECK(err.find("table_record_lock_limit") != std::string::npos);
    CHECK_FALSE(parse_ini("table_record_lock_limit = many\n", bad, err));
    CHECK_FALSE(parse_ini("table_record_lock_limit = 12abc\n", bad, err));
    CHECK_FALSE(parse_ini("table_record_lock_limit = 4294967296\n", bad, err));
}

#include "engine/record_lock_limit.h"
TEST_CASE("engine record-lock limit helper") {
    using namespace openads::engine;
    set_table_record_lock_limit(0);
    CHECK_FALSE(table_record_lock_limit_reached(1000000));
    set_table_record_lock_limit(4096);
    CHECK_FALSE(table_record_lock_limit_reached(4095));
    CHECK(table_record_lock_limit_reached(4096));
    set_table_record_lock_limit(0);
}
