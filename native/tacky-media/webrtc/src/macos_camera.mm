// The camera on macOS, over AVFoundation.
//
// libwebrtc's own modules/video_capture has no macOS implementation -- the
// factory is there, VideoCaptureFactory::CreateDeviceInfo() returns nullptr,
// and a client built on it would find no cameras at all. (Chromium does not
// use it either; its capture stack is its own, and libwebrtc's ObjC capturer
// lives in sdk/objc, which this prebuilt archive does not export.) So this
// file is the capture half for this platform: an AVCaptureSession delivering
// NV12 pixel buffers, wrapped as webrtc::VideoFrame and handed to the sink
// CameraSource passes in.
//
// Objective-C++ under ARC, compiled with the same pinned libc++ as the rest of
// the wrapper (CMakeLists' WEBRTC_CXX_LANGS): a std::string crossing between
// this file and the archive has to have one layout.

#include "backend.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <atomic>
#include <cstring>

#include "api/video/nv12_buffer.h"
#include "api/video/video_frame.h"
#include "api/video/video_rotation.h"
#include "rtc_base/logging.h"
#include "rtc_base/time_utils.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

// How long to wait for the person to answer the system's camera prompt. The
// dialog is the system's, not ours, so this thread simply waits for it; a
// timeout leaves the camera closed and the caller reports that, as a refusal
// would. Nothing is asked twice: the caller retries the default camera when a
// named one fails to open, and two waits in a row would be two minutes with
// the interpreter blocked. Once the person answers, the status is no longer
// "not determined" and the next attempt goes straight through.
constexpr int64_t kAccessTimeoutSeconds = 30;

// The devices worth listing: the built-in camera, anything plugged in, and an
// iPhone acting as one. AVCaptureDeviceTypeExternal and ...ContinuityCamera
// arrived in macOS 14; below that the spelling is ExternalUnknown.
NSArray<AVCaptureDeviceType>* DeviceTypes() {
    NSMutableArray<AVCaptureDeviceType>* types =
        [@[ AVCaptureDeviceTypeBuiltInWideAngleCamera ] mutableCopy];
    if (@available(macOS 14.0, *)) {
        [types addObject:AVCaptureDeviceTypeExternal];
        [types addObject:AVCaptureDeviceTypeContinuityCamera];
    } else {
        [types addObject:AVCaptureDeviceTypeExternalUnknown];
    }
    return types;
}

NSArray<AVCaptureDevice*>* Devices() {
    AVCaptureDeviceDiscoverySession* session =
        [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:DeviceTypes()
                                                              mediaType:AVMediaTypeVideo
                                                               position:AVCaptureDevicePositionUnspecified];
    return session.devices;
}

// 1 front, 2 back, 0 unknown -- as in rtc-mv and the Android enumerator. A Mac
// camera faces the person, but only the phone-shaped ones say so.
int Facing(AVCaptureDevice* device) {
    switch (device.position) {
        case AVCaptureDevicePositionFront: return 1;
        case AVCaptureDevicePositionBack: return 2;
        default: return 0;
    }
}

// Not determined yet means ask, once, and wait for the answer.
bool Authorized() {
    AVAuthorizationStatus status =
        [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) return true;
    if (status != AVAuthorizationStatusNotDetermined) {
        RTC_LOG(LS_WARNING) << "tacky: camera access refused (status " << status
                            << "); System Settings > Privacy & Security > Camera";
        return false;
    }
    // One prompt per process: a second waiter would only queue behind the
    // dialog the first one is still showing.
    static std::atomic<bool> asked{false};
    if (asked.exchange(true)) {
        RTC_LOG(LS_WARNING) << "tacky: the camera prompt has not been answered yet";
        return false;
    }
    __block bool granted = false;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                             completionHandler:^(BOOL ok) {
                                 granted = ok;
                                 dispatch_semaphore_signal(done);
                             }];
    if (dispatch_semaphore_wait(
            done, dispatch_time(DISPATCH_TIME_NOW, kAccessTimeoutSeconds * NSEC_PER_SEC)) != 0) {
        RTC_LOG(LS_WARNING) << "tacky: no answer to the camera prompt in "
                            << kAccessTimeoutSeconds << "s";
        return false;
    }
    if (!granted) RTC_LOG(LS_WARNING) << "tacky: camera access declined";
    return granted;
}

// The format closest to what was asked for, preferring one that is already
// NV12 (the session would convert otherwise) and one that can run at the fps.
// Bigger than asked is fine -- the encoder scales -- smaller is the last
// resort, so the score is the area difference with a penalty for being under.
AVCaptureDeviceFormat* PickFormat(AVCaptureDevice* device, int width, int height, int fps) {
    AVCaptureDeviceFormat* best = nil;
    int64_t best_score = INT64_MAX;
    for (AVCaptureDeviceFormat* format in device.formats) {
        CMVideoDimensions dim = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
        bool fits_fps = false;
        for (AVFrameRateRange* range in format.videoSupportedFrameRateRanges) {
            if (range.minFrameRate <= fps && fps <= range.maxFrameRate) fits_fps = true;
        }
        const FourCharCode sub =
            CMFormatDescriptionGetMediaSubType(format.formatDescription);
        const bool nv12 = sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                          sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
        int64_t score = llabs(static_cast<int64_t>(dim.width) * dim.height -
                              static_cast<int64_t>(width) * height);
        if (dim.width < width || dim.height < height) score += 1 << 22;
        if (!fits_fps) score += 1 << 24;
        if (!nv12) score += 1 << 20;
        if (score < best_score) {
            best_score = score;
            best = format;
        }
    }
    return best;
}

}  // namespace
}  // namespace tackywebrtc

// The sample-buffer delegate. It holds the sink as an atomic: Close() clears
// it before the session stops, so a frame already on the queue is dropped
// rather than delivered to something that is going away, and then drains the
// queue so that a frame already past the check has been delivered.
@interface TackyCameraDelegate : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
- (instancetype)initWithSink:(webrtc::VideoSinkInterface<webrtc::VideoFrame>*)sink;
- (void)detach;
@end

@implementation TackyCameraDelegate {
    std::atomic<webrtc::VideoSinkInterface<webrtc::VideoFrame>*> _sink;
    int _lastWidth;
    int _lastHeight;
}

- (instancetype)initWithSink:(webrtc::VideoSinkInterface<webrtc::VideoFrame>*)sink {
    if ((self = [super init])) {
        _sink.store(sink);
        _lastWidth = 0;
        _lastHeight = 0;
    }
    return self;
}

- (void)detach {
    _sink.store(nullptr);
}

- (void)captureOutput:(AVCaptureOutput*)output
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
           fromConnection:(AVCaptureConnection*)connection {
    webrtc::VideoSinkInterface<webrtc::VideoFrame>* sink = _sink.load();
    if (sink == nullptr) return;

    CVImageBufferRef pixels = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (pixels == nullptr) return;
    const OSType format = CVPixelBufferGetPixelFormatType(pixels);
    if (format != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange &&
        format != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
        RTC_LOG(LS_WARNING) << "tacky: camera delivered an unexpected pixel format";
        return;
    }

    if (CVPixelBufferLockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return;
    }
    const int width = static_cast<int>(CVPixelBufferGetWidth(pixels));
    const int height = static_cast<int>(CVPixelBufferGetHeight(pixels));
    const uint8_t* src_y =
        static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixels, 0));
    const uint8_t* src_uv =
        static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixels, 1));
    const int src_stride_y = static_cast<int>(CVPixelBufferGetBytesPerRowOfPlane(pixels, 0));
    const int src_stride_uv = static_cast<int>(CVPixelBufferGetBytesPerRowOfPlane(pixels, 1));

    // NV12 all the way through: the encoder takes it as it is, and ToI420()
    // (which is what the preview stream asks for) converts inside libwebrtc.
    webrtc::scoped_refptr<webrtc::NV12Buffer> buffer =
        webrtc::NV12Buffer::Create(width, height);
    if (buffer != nullptr && src_y != nullptr && src_uv != nullptr) {
        uint8_t* dst_y = buffer->MutableDataY();
        uint8_t* dst_uv = buffer->MutableDataUV();
        const int dst_stride_y = buffer->StrideY();
        const int dst_stride_uv = buffer->StrideUV();
        const int copy_y = std::min(dst_stride_y, src_stride_y);
        const int copy_uv = std::min(dst_stride_uv, src_stride_uv);
        for (int row = 0; row < height; row++) {
            memcpy(dst_y + row * dst_stride_y, src_y + row * src_stride_y, copy_y);
        }
        for (int row = 0; row < (height + 1) / 2; row++) {
            memcpy(dst_uv + row * dst_stride_uv, src_uv + row * src_stride_uv, copy_uv);
        }
    } else {
        buffer = nullptr;
    }
    CVPixelBufferUnlockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly);
    if (buffer == nullptr) return;

    if (width != _lastWidth || height != _lastHeight) {
        RTC_LOG(LS_INFO) << "tacky: camera frames now " << width << "x" << height;
        _lastWidth = width;
        _lastHeight = height;
    }

    // The presentation timestamp is on the host clock, which is the one
    // webrtc's own TimeMicros() reads, so it can be used as it comes.
    const CMTime pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer);
    const int64_t timestamp_us =
        CMTIME_IS_VALID(pts) ? static_cast<int64_t>(CMTimeGetSeconds(pts) * 1000000.0)
                             : webrtc::TimeMicros();

    sink->OnFrame(webrtc::VideoFrame::Builder()
                      .set_video_frame_buffer(buffer)
                      .set_rotation(webrtc::kVideoRotation_0)
                      .set_timestamp_us(timestamp_us)
                      .build());
}

- (void)captureOutput:(AVCaptureOutput*)output
    didDropSampleBuffer:(CMSampleBufferRef)sampleBuffer
         fromConnection:(AVCaptureConnection*)connection {
    // alwaysDiscardsLateVideoFrames is on; a drop under load is the point.
}

@end

namespace tackywebrtc {

std::vector<CameraInfo> MacCamera::Enumerate() {
    std::vector<CameraInfo> out;
    @autoreleasepool {
        for (AVCaptureDevice* device in Devices()) {
            CameraInfo info;
            info.name = device.localizedName.UTF8String;
            info.id = device.uniqueID.UTF8String;
            info.facing = Facing(device);
            out.push_back(std::move(info));
        }
    }
    return out;
}

MacCamera::~MacCamera() { Close(); }

bool MacCamera::Open(const std::string& device_id, int width, int height, int fps,
                     VideoSinkInterface<VideoFrame>* sink) {
    Close();
    if (!Authorized()) return false;

    @autoreleasepool {
        AVCaptureDevice* device = nil;
        NSArray<AVCaptureDevice*>* devices = Devices();
        if (device_id.empty()) {
            device = devices.firstObject;
        } else {
            NSString* wanted = [NSString stringWithUTF8String:device_id.c_str()];
            for (AVCaptureDevice* d in devices) {
                if ([d.uniqueID isEqualToString:wanted]) device = d;
            }
            // The clients remember a name as readily as an id.
            if (device == nil) {
                for (AVCaptureDevice* d in devices) {
                    if ([d.localizedName isEqualToString:wanted]) device = d;
                }
            }
        }
        if (device == nil) {
            RTC_LOG(LS_WARNING) << "tacky: camera " << device_id << " not found ("
                                << devices.count << " on this machine)";
            return false;
        }

        NSError* error = nil;
        AVCaptureDeviceInput* input = [AVCaptureDeviceInput deviceInputWithDevice:device
                                                                           error:&error];
        if (input == nil) {
            RTC_LOG(LS_WARNING) << "tacky: camera " << device.uniqueID.UTF8String
                                << " would not open: " << error.localizedDescription.UTF8String;
            return false;
        }

        AVCaptureSession* session = [[AVCaptureSession alloc] init];
        // No sessionPreset: on macOS the device's activeFormat below is what
        // decides the size, and the preset that says so on iOS
        // (AVCaptureSessionPresetInputPriority) does not exist on this
        // platform.
        [session beginConfiguration];
        if (![session canAddInput:input]) {
            [session commitConfiguration];
            RTC_LOG(LS_WARNING) << "tacky: camera input refused by the session";
            return false;
        }
        [session addInput:input];

        AVCaptureVideoDataOutput* output = [[AVCaptureVideoDataOutput alloc] init];
        output.videoSettings = @{
            (id)kCVPixelBufferPixelFormatTypeKey :
                @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        };
        // A frame that arrives while the last one is still being copied is
        // worth less than the one after it.
        output.alwaysDiscardsLateVideoFrames = YES;
        TackyCameraDelegate* delegate = [[TackyCameraDelegate alloc] initWithSink:sink];
        dispatch_queue_t queue =
            dispatch_queue_create("im.another.tacky.camera", DISPATCH_QUEUE_SERIAL);
        [output setSampleBufferDelegate:delegate queue:queue];
        if (![session canAddOutput:output]) {
            [session commitConfiguration];
            RTC_LOG(LS_WARNING) << "tacky: camera output refused by the session";
            return false;
        }
        [session addOutput:output];

        AVCaptureDeviceFormat* format = PickFormat(device, width, height, fps);
        if (format != nil && [device lockForConfiguration:&error]) {
            device.activeFormat = format;
            const CMTime duration = CMTimeMake(1, fps);
            for (AVFrameRateRange* range in format.videoSupportedFrameRateRanges) {
                if (range.minFrameRate <= fps && fps <= range.maxFrameRate) {
                    device.activeVideoMinFrameDuration = duration;
                    device.activeVideoMaxFrameDuration = duration;
                }
            }
            [device unlockForConfiguration];
        } else if (format == nil) {
            RTC_LOG(LS_WARNING) << "tacky: camera has no usable format; taking its current one";
        }

        [session commitConfiguration];
        [session startRunning];

        const CMVideoDimensions got =
            CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription);
        RTC_LOG(LS_INFO) << "tacky: camera " << device.localizedName.UTF8String << " ("
                         << device.uniqueID.UTF8String << ") capturing at " << got.width << "x"
                         << got.height << ", asked for " << width << "x" << height << "@" << fps;

        session_ = (__bridge_retained void*)session;
        output_ = (__bridge_retained void*)output;
        delegate_ = (__bridge_retained void*)delegate;
        queue_ = (__bridge_retained void*)queue;
        device_id_ = device.uniqueID.UTF8String;
    }
    return true;
}

void MacCamera::Close() {
    if (session_ == nullptr) return;
    @autoreleasepool {
        // Order matters: the sink is dropped first, then the delegate, then
        // the session stops. A callback that starts after detach finds a null
        // sink and returns.
        AVCaptureSession* session = (__bridge_transfer AVCaptureSession*)session_;
        AVCaptureVideoDataOutput* output = (__bridge_transfer AVCaptureVideoDataOutput*)output_;
        TackyCameraDelegate* delegate = (__bridge_transfer TackyCameraDelegate*)delegate_;
        dispatch_queue_t queue = (__bridge_transfer dispatch_queue_t)queue_;
        session_ = nullptr;
        output_ = nullptr;
        delegate_ = nullptr;
        queue_ = nullptr;
        [delegate detach];
        [output setSampleBufferDelegate:nil queue:nil];
        [session stopRunning];
        // But one that loaded the sink just before detach is still copying
        // its frame and will call sink->OnFrame after it. The sink is the
        // CameraSource, which VideoCloseAll destroys the moment Close
        // returns, so that call would be into freed memory (review
        // 2026-10-05 H1). The queue is serial: an empty block on it runs
        // only once every callback queued before it has returned, so after
        // this nothing can touch the sink again. Close runs in an op (or
        // tacky_media_close), never on this queue, so the wait cannot deadlock.
        if (queue != nil) dispatch_sync(queue, ^{});
    }
    device_id_.clear();
}

}  // namespace tackywebrtc
