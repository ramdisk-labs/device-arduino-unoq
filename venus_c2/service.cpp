// AIDL Codec2 service for the Venus V4L2 (stateful M2M) video codec on Arduino UNO Q.
//
// external/v4l2_codec2 only ships a HIDL 1.2 service, but this device selects the AIDL
// Codec2 HAL (media.c2.hal.selection=aidl), which ignores HIDL stores. This wraps the
// same V4L2ComponentStore in the AIDL ComponentStore, as goldfish's AIDL service does.

#define LOG_TAG "android.hardware.media.c2-service-v4l2"

#include <signal.h>

#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <codec2/aidl/ComponentStore.h>
#include <log/log.h>
#include <minijail.h>
#include <v4l2_codec2/v4l2/V4L2ComponentStore.h>

static constexpr char kBaseSeccompPolicyPath[] =
        "/vendor/etc/seccomp_policy/android.hardware.media.c2-default-seccomp_policy";
static constexpr char kExtSeccompPolicyPath[] =
        "/vendor/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy";

int main(int /* argc */, char** /* argv */) {
    using aidl::android::hardware::media::c2::utils::ComponentStore;

    ALOGD("Service starting...");
    signal(SIGPIPE, SIG_IGN);
    android::SetUpMinijail(kBaseSeccompPolicyPath, kExtSeccompPolicyPath);

    // Extra threads for stacked IPC sequences (see b/35283480 in the HIDL service).
    ABinderProcess_setThreadPoolMaxThreadCount(16);
    ABinderProcess_startThreadPool();

    std::shared_ptr<C2ComponentStore> v4l2Store = android::V4L2ComponentStore::Create();
    if (v4l2Store == nullptr) {
        ALOGE("Cannot create the V4L2 C2ComponentStore.");
        return EXIT_FAILURE;
    }

    const auto store = ndk::SharedRefBase::make<ComponentStore>(v4l2Store);
    const std::string instance = std::string(ComponentStore::descriptor) + "/default";
    if (AServiceManager_addService(store->asBinder().get(), instance.c_str()) != STATUS_OK) {
        ALOGE("Cannot register %s.", instance.c_str());
        return EXIT_FAILURE;
    }
    ALOGI("Registered %s (V4L2 store).", instance.c_str());

    ABinderProcess_joinThreadPool();
    return EXIT_FAILURE;  // joinThreadPool() should never return
}
