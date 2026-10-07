// libwebrtc's log to the host's on_log (another_rtc_config). The frame stream
// writer (framestream/) logs into it too. Process-wide, as libwebrtc's log
// is: the last another_rtc_open with an on_log owns the sink, and closing that
// backend silences it.
#include "backend.h"

#include <mutex>
#include <string>

#include "rtc_base/logging.h"

extern "C" {
#include "framestream.h"
}

namespace tackywebrtc {
namespace {
using namespace webrtc;

another_rtc_log_level LevelOf(LoggingSeverity severity) {
    switch (severity) {
        case LS_VERBOSE: return ANOTHER_RTC_LOG_VERBOSE;
        case LS_INFO: return ANOTHER_RTC_LOG_INFO;
        case LS_WARNING: return ANOTHER_RTC_LOG_WARNING;
        case LS_ERROR: return ANOTHER_RTC_LOG_ERROR;
        case LS_NONE: return ANOTHER_RTC_LOG_NONE;
    }
    return ANOTHER_RTC_LOG_INFO;
}

// libwebrtc has no debug or fatal: debug is its info, fatal its error.
LoggingSeverity SeverityOf(another_rtc_log_level level) {
    switch (level) {
        case ANOTHER_RTC_LOG_NONE: return LS_NONE;
        case ANOTHER_RTC_LOG_FATAL:
        case ANOTHER_RTC_LOG_ERROR: return LS_ERROR;
        case ANOTHER_RTC_LOG_WARNING: return LS_WARNING;
        case ANOTHER_RTC_LOG_INFO:
        case ANOTHER_RTC_LOG_DEBUG: return LS_INFO;
        case ANOTHER_RTC_LOG_VERBOSE: return LS_VERBOSE;
    }
    return LS_NONE;
}

// libwebrtc calls OnLogMessage with its logging lock held, so mu_ is never
// held across a call into libwebrtc's logging (AddLogToStream takes that
// lock): only the host's function and its argument are under it, which is
// also what makes LogClose wait for a line in progress.
class HostLogSink : public LogSink {
 public:
    void Set(another_rtc_log_fn fn, void* user) {
        std::lock_guard<std::mutex> guard(mu_);
        fn_ = fn;
        user_ = user;
    }

    void OnLogMessage(const std::string& message) override { Relay(message, LS_INFO); }

    void OnLogMessage(const std::string& message, LoggingSeverity severity) override {
        Relay(message, severity);
    }

    void OnLogMessage(const std::string& message, LoggingSeverity severity,
                      const char* tag) override {
        Relay(tag != nullptr ? std::string(tag) + ": " + message : message, severity);
    }

 private:
    void Relay(const std::string& message, LoggingSeverity severity) {
        // One line, no newline (another_rtc.h).
        std::string text = "webrtc: " + message;
        while (!text.empty() && (text.back() == '\n' || text.back() == '\r')) text.pop_back();
        std::lock_guard<std::mutex> guard(mu_);
        if (fn_ != nullptr) fn_(user_, LevelOf(severity), text.c_str());
    }

    std::mutex mu_;
    another_rtc_log_fn fn_ = nullptr;
    void* user_ = nullptr;
};

HostLogSink* Sink() {
    static HostLogSink sink;
    return &sink;
}

// Under g_ops, as are all three entry points below.
const another_rtc_backend* g_owner = nullptr;
another_rtc_log_level g_level = ANOTHER_RTC_LOG_NONE;
bool g_attached = false;

// The frame stream writer logs through its own hook; its levels are ours.
void TfsToWebrtcLog(tfsLogLevel level, const char* message) {
    LoggingSeverity sev = SeverityOf(static_cast<another_rtc_log_level>(level));
    RTC_LOG_V(sev) << "framestream: " << (message ? message : "");
}

// Never stderr, which a library has no business writing to: libwebrtc's
// default debug output goes, and only the sink is left.
void Apply() {
    LoggingSeverity severity = g_owner != nullptr ? SeverityOf(g_level) : LS_NONE;
    LogMessage::LogToDebug(LS_NONE);
    LogMessage::SetLogToStderr(false);
    if (g_attached) LogMessage::RemoveLogToStream(Sink());
    g_attached = severity != LS_NONE;
    if (g_attached) LogMessage::AddLogToStream(Sink(), severity);
    tfsInitLogger(g_attached ? static_cast<tfsLogLevel>(g_level) : TFS_LOG_NONE,
                  TfsToWebrtcLog);
}

}  // namespace

void LogOpen(const another_rtc_backend* owner, another_rtc_log_fn fn, void* user,
             another_rtc_log_level level) {
    if (fn != nullptr) {
        g_owner = owner;
        g_level = level;
        Sink()->Set(fn, user);
    }
    Apply();
}

void LogSetLevel(const another_rtc_backend* owner, another_rtc_log_level level) {
    if (owner != g_owner) return;
    g_level = level;
    Apply();
}

void LogClose(const another_rtc_backend* owner) {
    if (owner != g_owner) return;
    g_owner = nullptr;
    g_level = ANOTHER_RTC_LOG_NONE;
    Apply();
    Sink()->Set(nullptr, nullptr);
}

}  // namespace tackywebrtc
