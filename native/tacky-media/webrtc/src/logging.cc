// libwebrtc's log for jlog: set-log-level level ?callback?. The frame
// stream writer (framestream/) logs into it too. Lines are queued to the
// Tcl thread.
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

struct LogEvent {
    Tcl_Event header;
    std::string* callback;
    std::string* level;
    std::string* message;
};

int LogEventProc(Tcl_Event* ev, int flags) {
    (void)flags;
    auto* e = reinterpret_cast<LogEvent*>(ev);
    Tcl_Interp* ip = B()->interp;
    if (ip != nullptr && !e->callback->empty()) {
        Tcl_Obj* cmd = Tcl_NewStringObj(e->callback->c_str(), -1);
        Tcl_IncrRefCount(cmd);
        Tcl_Obj* full = Tcl_DuplicateObj(cmd);
        Tcl_ListObjAppendElement(ip, full, Tcl_NewIntObj(0));
        Tcl_ListObjAppendElement(ip, full, Tcl_NewStringObj(e->level->c_str(), -1));
        Tcl_ListObjAppendElement(ip, full, Tcl_NewStringObj(e->message->c_str(), -1));
        Tcl_IncrRefCount(full);
        if (Tcl_GlobalEvalObj(ip, full) != TCL_OK) Tcl_BackgroundException(ip, TCL_ERROR);
        Tcl_DecrRefCount(full);
        Tcl_DecrRefCount(cmd);
    }
    delete e->callback;
    delete e->level;
    delete e->message;
    return 1;
}

const char* LevelName(LoggingSeverity severity) {
    switch (severity) {
        case LS_VERBOSE: return "verbose";
        case LS_INFO: return "info";
        case LS_WARNING: return "warning";
        case LS_ERROR: return "error";
        case LS_NONE: return "none";
    }
    return "info";
}

class TclLogSink : public LogSink {
 public:
    void SetCallback(const std::string& callback) {
        std::lock_guard<std::mutex> guard(mu_);
        callback_ = callback;
    }

    void OnLogMessage(const std::string& message) override {
        Relay(message, LS_INFO);
    }

    void OnLogMessage(const std::string& message, LoggingSeverity severity) override {
        Relay(message, severity);
    }

    void OnLogMessage(const std::string& message, LoggingSeverity severity,
                      const char* tag) override {
        Relay(tag != nullptr ? std::string(tag) + ": " + message : message, severity);
    }

 private:
    void Relay(const std::string& message, LoggingSeverity severity) {
        Backend* b = B();
        if (b->tcl_thread == nullptr) return;
        std::string callback;
        {
            std::lock_guard<std::mutex> guard(mu_);
            if (callback_.empty()) return;
            callback = callback_;
        }
        auto* ev = reinterpret_cast<LogEvent*>(Tcl_Alloc(sizeof(LogEvent)));
        ev->header.proc = LogEventProc;
        ev->header.nextPtr = nullptr;
        ev->callback = new std::string(callback);
        ev->level = new std::string(LevelName(severity));
        // jlog adds its own newline.
        std::string text = message;
        while (!text.empty() && (text.back() == '\n' || text.back() == '\r')) text.pop_back();
        ev->message = new std::string(text);
        Tcl_ThreadQueueEvent(b->tcl_thread, &ev->header, TCL_QUEUE_TAIL);
        Tcl_ThreadAlert(b->tcl_thread);
    }

    std::mutex mu_;
    std::string callback_;
};

TclLogSink* Sink() {
    static TclLogSink sink;
    return &sink;
}

bool g_attached = false;

// The frame stream writer logs through its own hook.
void TfsToWebrtcLog(tfsLogLevel level, const char* message) {
    LoggingSeverity sev = level <= TFS_LOG_ERROR ? LS_ERROR
                        : level == TFS_LOG_WARNING ? LS_WARNING
                        : level == TFS_LOG_INFO ? LS_INFO : LS_VERBOSE;
    RTC_LOG_V(sev) << "framestream: " << (message ? message : "");
}

// jlog level names; debug maps to LS_INFO, fatal to LS_ERROR.
bool ParseLevel(const std::string& name, LoggingSeverity* out) {
    if (name == "verbose") { *out = LS_VERBOSE; return true; }
    if (name == "debug" || name == "info") { *out = LS_INFO; return true; }
    if (name == "warning") { *out = LS_WARNING; return true; }
    if (name == "error" || name == "fatal") { *out = LS_ERROR; return true; }
    if (name == "none") { *out = LS_NONE; return true; }
    return false;
}

}  // namespace

int LogSetLevelCmd(void*, Tcl_Interp* ip, int objc, Tcl_Obj* const objv[]) {
    if (objc != 2 && objc != 3) {
        Tcl_WrongNumArgs(ip, 1, objv, "level ?callback?");
        return TCL_ERROR;
    }
    std::string name = Tcl_GetString(objv[1]);
    LoggingSeverity severity;
    if (!ParseLevel(name, &severity)) {
        Tcl_SetObjResult(ip, Tcl_ObjPrintf(
            "unknown log level \"%s\": must be verbose, debug, info, warning,"
            " error, fatal or none", name.c_str()));
        return TCL_ERROR;
    }
    std::string callback = objc == 3 ? Tcl_GetString(objv[2]) : "";
    Sink()->SetCallback(callback);
    tfsInitLogger(name == "none" ? TFS_LOG_NONE
                    : severity == LS_VERBOSE ? TFS_LOG_DEBUG
                    : severity == LS_INFO ? TFS_LOG_INFO
                    : severity == LS_WARNING ? TFS_LOG_WARNING : TFS_LOG_ERROR,
                    TfsToWebrtcLog);

    if (name == "none") {
        if (g_attached) {
            LogMessage::RemoveLogToStream(Sink());
            g_attached = false;
        }
        LogMessage::LogToDebug(LS_NONE);
        LogMessage::SetLogToStderr(false);
        return TCL_OK;
    }
    if (callback.empty()) {
        if (g_attached) {
            LogMessage::RemoveLogToStream(Sink());
            g_attached = false;
        }
        LogMessage::SetLogToStderr(true);
        LogMessage::LogToDebug(severity);
        return TCL_OK;
    }
    // LS_NONE alone does not stop libwebrtc's stderr writer.
    LogMessage::LogToDebug(LS_NONE);
    LogMessage::SetLogToStderr(false);
    if (g_attached) LogMessage::RemoveLogToStream(Sink());
    LogMessage::AddLogToStream(Sink(), severity);
    g_attached = true;
    return TCL_OK;
}

void LogDetach() {
    Sink()->SetCallback("");
    if (g_attached) {
        LogMessage::RemoveLogToStream(Sink());
        g_attached = false;
    }
}

}  // namespace tackywebrtc
