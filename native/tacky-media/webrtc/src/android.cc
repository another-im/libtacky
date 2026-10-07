// Android: libwebrtc's audio and camera go through its Java classes, so the app
// loads this library with System.loadLibrary and calls ContextUtils.initialize.
#include "backend.h"

#include <jni.h>

#include "rtc_base/logging.h"
#include "sdk/android/native_api/audio_device_module/audio_device_android.h"
#include "sdk/android/native_api/base/init.h"
#include "sdk/android/native_api/jni/application_context_provider.h"
#include "sdk/android/native_api/jni/class_loader.h"
#include "sdk/android/native_api/jni/jvm.h"
#include "sdk/android/native_api/video/video_source.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

bool jvm_ready = false;

bool Ok(JNIEnv* jni) {
    if (!jni->ExceptionCheck()) return true;
    jni->ExceptionDescribe();
    jni->ExceptionClear();
    return false;
}

jobject Global(JNIEnv* jni, jobject local) {
    if (local == nullptr) return nullptr;
    jobject g = jni->NewGlobalRef(local);
    jni->DeleteLocalRef(local);
    return g;
}

void Release(JNIEnv* jni, jobject& ref, const char* cls, const char* method) {
    if (ref == nullptr) return;
    ScopedJavaLocalRef<jclass> c = GetClass(jni, cls);
    jni->CallVoidMethod(ref, jni->GetMethodID(c.obj(), method, "()V"));
    Ok(jni);
    jni->DeleteGlobalRef(ref);
    ref = nullptr;
}

// A new Camera2Enumerator, or null.
jobject Enumerator(JNIEnv* jni, ScopedJavaLocalRef<jclass>& cls) {
    ScopedJavaLocalRef<jobject> context = GetAppContext(jni);
    if (context.is_null()) return nullptr;
    cls = GetClass(jni, "org/webrtc/Camera2Enumerator");
    jmethodID ctor = jni->GetMethodID(cls.obj(), "<init>", "(Landroid/content/Context;)V");
    jobject e = jni->NewObject(cls.obj(), ctor, context.obj());
    return Ok(jni) ? e : nullptr;
}

}  // namespace

scoped_refptr<AudioDeviceModule> CreateJavaAdm(const Environment& env) {
    if (!jvm_ready) return nullptr;
    JNIEnv* jni = AttachCurrentThreadIfNeeded();
    ScopedJavaLocalRef<jobject> context = GetAppContext(jni);
    if (context.is_null()) return nullptr;
    return CreateJavaAudioDeviceModule(jni, env, context.obj());
}

std::vector<CameraInfo> AndroidCamera::Enumerate() {
    std::vector<CameraInfo> out;
    if (!jvm_ready) return out;
    JNIEnv* jni = AttachCurrentThreadIfNeeded();
    ScopedJavaLocalRef<jclass> cls;
    jobject e = Enumerator(jni, cls);
    if (e == nullptr) return out;
    jmethodID names = jni->GetMethodID(cls.obj(), "getDeviceNames", "()[Ljava/lang/String;");
    jmethodID front = jni->GetMethodID(cls.obj(), "isFrontFacing", "(Ljava/lang/String;)Z");
    auto ids = static_cast<jobjectArray>(jni->CallObjectMethod(e, names));
    if (Ok(jni) && ids != nullptr) {
        for (jsize i = 0; i < jni->GetArrayLength(ids); i++) {
            auto id = static_cast<jstring>(jni->GetObjectArrayElement(ids, i));
            // NULL with an OutOfMemoryError pending, or a null element: that
            // camera is left out, and the exception cleared (Ok).
            const char* chars = id != nullptr ? jni->GetStringUTFChars(id, nullptr) : nullptr;
            if (chars == nullptr) {
                Ok(jni);
                if (id != nullptr) jni->DeleteLocalRef(id);
                continue;
            }
            bool is_front = jni->CallBooleanMethod(e, front, id);
            Ok(jni);
            out.push_back({std::string(is_front ? "Front camera " : "Back camera ") + chars,
                           chars, is_front ? 1 : 2});
            jni->ReleaseStringUTFChars(id, chars);
            jni->DeleteLocalRef(id);
        }
        jni->DeleteLocalRef(ids);
    }
    jni->DeleteLocalRef(e);
    return out;
}

AndroidCamera::AndroidCamera() {
    if (!jvm_ready) return;
    source_ = CreateJavaVideoSource(AttachCurrentThreadIfNeeded(), E()->signaling.get(),
                                    /*is_screencast=*/false, /*align_timestamps=*/true,
                                    std::nullopt);
}

AndroidCamera::~AndroidCamera() { Close(); }

// An empty id picks the front camera.
bool AndroidCamera::Open(const std::string& device_id, int width, int height, int fps) {
    Close();
    if (source_ == nullptr) return false;
    std::string id = device_id;
    if (id.empty()) {
        for (const CameraInfo& c : Enumerate()) {
            if (id.empty() || c.facing == 1) id = c.id;
            if (c.facing == 1) break;
        }
        if (id.empty()) return false;
    }

    JNIEnv* jni = AttachCurrentThreadIfNeeded();
    ScopedJavaLocalRef<jobject> context = GetAppContext(jni);
    ScopedJavaLocalRef<jclass> enum_cls;
    jobject e = Enumerator(jni, enum_cls);
    if (e == nullptr) return false;

    ScopedJavaLocalRef<jclass> egl_cls = GetClass(jni, "org/webrtc/EglBase");
    egl_ = Global(jni, jni->CallStaticObjectMethod(
        egl_cls.obj(), jni->GetStaticMethodID(egl_cls.obj(), "create", "()Lorg/webrtc/EglBase;")));
    if (!Ok(jni) || egl_ == nullptr) {
        jni->DeleteLocalRef(e);
        return false;
    }
    // Each Java call is checked before the next JNI call that is not one of
    // the few allowed with an exception pending (DeleteLocalRef is; NewStringUTF
    // and GetClass are not): a failed create used to leave its exception in
    // place for the NewStringUTF below, which is undefined.
    jobject egl_context = jni->CallObjectMethod(
        egl_, jni->GetMethodID(egl_cls.obj(), "getEglBaseContext",
                               "()Lorg/webrtc/EglBase$Context;"));
    if (!Ok(jni) || egl_context == nullptr) {
        RTC_LOG(LS_WARNING) << "tacky: camera " << id << ": no EGL context";
        jni->DeleteLocalRef(e);
        Close();
        return false;
    }

    ScopedJavaLocalRef<jclass> helper_cls = GetClass(jni, "org/webrtc/SurfaceTextureHelper");
    jstring thread_name = jni->NewStringUTF("tacky-camera");
    helper_ = Global(jni, jni->CallStaticObjectMethod(
        helper_cls.obj(),
        jni->GetStaticMethodID(helper_cls.obj(), "create",
                               "(Ljava/lang/String;Lorg/webrtc/EglBase$Context;)"
                               "Lorg/webrtc/SurfaceTextureHelper;"),
        thread_name, egl_context));
    jni->DeleteLocalRef(thread_name);
    jni->DeleteLocalRef(egl_context);
    if (!Ok(jni) || helper_ == nullptr) {
        RTC_LOG(LS_WARNING) << "tacky: camera " << id << ": no SurfaceTextureHelper";
        jni->DeleteLocalRef(e);
        Close();
        return false;
    }

    jstring name = jni->NewStringUTF(id.c_str());
    capturer_ = Global(jni, jni->CallObjectMethod(
        e,
        jni->GetMethodID(enum_cls.obj(), "createCapturer",
                         "(Ljava/lang/String;Lorg/webrtc/CameraVideoCapturer$CameraEventsHandler;)"
                         "Lorg/webrtc/CameraVideoCapturer;"),
        name, nullptr));
    jni->DeleteLocalRef(name);
    jni->DeleteLocalRef(e);
    if (!Ok(jni) || capturer_ == nullptr) {
        RTC_LOG(LS_WARNING) << "tacky: camera " << id << " did not open";
        Close();
        return false;
    }

    ScopedJavaLocalRef<jclass> capturer_cls = GetClass(jni, "org/webrtc/VideoCapturer");
    ScopedJavaLocalRef<jobject> observer =
        source_->GetJavaVideoCapturerObserver(jni);
    jni->CallVoidMethod(capturer_,
                        jni->GetMethodID(capturer_cls.obj(), "initialize",
                                         "(Lorg/webrtc/SurfaceTextureHelper;Landroid/content/Context;"
                                         "Lorg/webrtc/CapturerObserver;)V"),
                        helper_, context.obj(), observer.obj());
    if (Ok(jni)) {
        jni->CallVoidMethod(capturer_,
                            jni->GetMethodID(capturer_cls.obj(), "startCapture", "(III)V"),
                            width, height, fps);
    }
    if (!Ok(jni)) {
        RTC_LOG(LS_WARNING) << "tacky: camera " << id << " would not start capturing";
        Close();
        return false;
    }
    RTC_LOG(LS_INFO) << "tacky: camera " << id << " capturing, asked for " << width << "x"
                     << height << "@" << fps;
    device_id_ = id;
    return true;
}

void AndroidCamera::Close() {
    if (egl_ == nullptr && helper_ == nullptr && capturer_ == nullptr) return;
    JNIEnv* jni = AttachCurrentThreadIfNeeded();
    if (capturer_ != nullptr) {
        ScopedJavaLocalRef<jclass> c = GetClass(jni, "org/webrtc/VideoCapturer");
        jni->CallVoidMethod(capturer_, jni->GetMethodID(c.obj(), "stopCapture", "()V"));
        Ok(jni);
    }
    Release(jni, capturer_, "org/webrtc/VideoCapturer", "dispose");
    Release(jni, helper_, "org/webrtc/SurfaceTextureHelper", "dispose");
    Release(jni, egl_, "org/webrtc/EglBase", "release");
}

}  // namespace tackywebrtc

extern "C" __attribute__((visibility("default")))
jint JNI_OnLoad(JavaVM* jvm, void*) {
    webrtc::InitAndroid(jvm);
    tackywebrtc::jvm_ready = true;
    return JNI_VERSION_1_6;
}
