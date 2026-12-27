// Native frame renderer for OpenROADViewer.
//
// The GUI is streamed as damaged rectangles.  Drawing them through ArkUI
// Images means rebuilding a PixelMap and uploading a texture per tile per
// frame, which caps the resolution.  Here the rectangles are copied into one
// CPU framebuffer and, once per batch, into the XComponent surface buffer:
// only the pixels that changed ever move, so the GUI can run at the full
// device resolution.

#include <hilog/log.h>
#include <native_buffer/buffer_common.h>
#include <native_window/external_window.h>
#include <napi/native_api.h>
#include <sys/mman.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

constexpr const char *kTAG = "ORRender";
// More rects than this in one flush is not worth the syscall payload.
constexpr size_t kMaxDirtyRects = 16;
// Above this many rects the dirty area is merged into one bounding rectangle.
constexpr size_t kMergeRects = 24;

OHNativeWindow *g_window = nullptr;
int g_width = 0;
int g_height = 0;
std::vector<uint8_t> g_frame;
std::vector<Region::Rect> g_dirty;
std::mutex g_lock;

void addDirty(int x, int y, int w, int h)
{
    if (w <= 0 || h <= 0) {
        return;
    }
    Region::Rect rect;
    rect.x = x;
    rect.y = y;
    rect.w = uint32_t(w);
    rect.h = uint32_t(h);
    if (g_dirty.size() >= kMergeRects) {
        Region::Rect &first = g_dirty.front();
        const int x1 = std::min(int(first.x + first.w), x + w);
        const int y1 = std::min(int(first.y + first.h), y + h);
        first.x = std::min(int(first.x), x);
        first.y = std::min(int(first.y), y);
        first.w = uint32_t(std::max(0, x1 - int(first.x)));
        first.h = uint32_t(std::max(0, y1 - int(first.y)));
        g_dirty.resize(1);
        return;
    }
    g_dirty.push_back(rect);
}

void destroyWindow()
{
    if (g_window != nullptr) {
        OH_NativeWindow_DestroyNativeWindow(g_window);
        g_window = nullptr;
    }
}

// Copies the whole framebuffer into the surface buffer.  Only the damaged
// pixels differ from the last frame, but a buffer handed back by the
// compositor does not keep the previous content, so a partial update showed
// the rest of the screen as garbage and the window flickered whenever
// something moved.
// The surface buffer can be smaller than the framebuffer (the system may
// allocate what it likes), so never write past what the handle describes.
void copyFrame(uint8_t *dst, const BufferHandle *handle)
{
    if (handle == nullptr || handle->stride <= 0 || handle->size <= 0) {
        return;
    }
    const size_t frameRow = size_t(g_width) * 4;
    const size_t dstStride = size_t(handle->stride);
    const size_t rowBytes = std::min(frameRow, dstStride);
    size_t rows = size_t(g_height);
    if (handle->height > 0) {
        rows = std::min(rows, size_t(handle->height));
    }
    rows = std::min(rows, size_t(handle->size) / dstStride);
    const uint8_t *src = g_frame.data();
    if (dstStride == frameRow && rows == size_t(g_height)) {
        memcpy(dst, src, frameRow * rows);
        return;
    }
    for (size_t row = 0; row < rows; ++row) {
        memcpy(dst, src, rowBytes);
        dst += dstStride;
        src += frameRow;
    }
}

napi_value Attach(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    char surfaceId[32] = {0};
    size_t length = 0;
    int32_t width = 0;
    int32_t height = 0;
    bool ok = false;
    if (argc >= 3 && napi_get_value_string_utf8(env, argv[0], surfaceId, sizeof(surfaceId) - 1,
                                               &length)
                        == napi_ok
        && napi_get_value_int32(env, argv[1], &width) == napi_ok
        && napi_get_value_int32(env, argv[2], &height) == napi_ok && width > 0 && height > 0) {
        std::lock_guard<std::mutex> lock(g_lock);
        destroyWindow();
        OHNativeWindow *window = nullptr;
        const uint64_t id = strtoull(surfaceId, nullptr, 10);
        if (OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &window) == 0 && window != nullptr) {
            OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY, width, height);
            OH_NativeWindow_NativeWindowHandleOpt(
                window, SET_FORMAT, NATIVEBUFFER_PIXEL_FMT_BGRA_8888);
            g_window = window;
            g_width = width;
            g_height = height;
            g_frame.assign(size_t(width) * size_t(height) * 4, 0);
            g_dirty.clear();
            ok = true;
            OH_LOG_Print(LOG_APP, LOG_INFO, 0, kTAG, "attached %{public}s at %{public}dx%{public}d",
                         surfaceId, width, height);
        } else {
            OH_LOG_Print(LOG_APP, LOG_ERROR, 0, kTAG, "cannot create window for surface %{public}s",
                         surfaceId);
        }
    }
    napi_value result = nullptr;
    napi_get_boolean(env, ok, &result);
    return result;
}

napi_value Detach(napi_env env, napi_callback_info info)
{
    (void)env;
    (void)info;
    std::lock_guard<std::mutex> lock(g_lock);
    destroyWindow();
    g_frame.clear();
    g_dirty.clear();
    g_width = 0;
    g_height = 0;
    return nullptr;
}

// blit(x, y, w, h, offset, stride, pixels)
napi_value Blit(napi_env env, napi_callback_info info)
{
    size_t argc = 7;
    napi_value argv[7];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t x = 0;
    int32_t y = 0;
    int32_t w = 0;
    int32_t h = 0;
    int64_t offset = 0;
    int32_t stride = 0;
    if (argc < 7 || napi_get_value_int32(env, argv[0], &x) != napi_ok
        || napi_get_value_int32(env, argv[1], &y) != napi_ok
        || napi_get_value_int32(env, argv[2], &w) != napi_ok
        || napi_get_value_int32(env, argv[3], &h) != napi_ok
        || napi_get_value_int64(env, argv[4], &offset) != napi_ok
        || napi_get_value_int32(env, argv[5], &stride) != napi_ok) {
        return nullptr;
    }
    void *data = nullptr;
    size_t length = 0;
    napi_typedarray_type type = napi_int8_array;
    void *typed = nullptr;
    size_t typedLength = 0;
    if (napi_get_arraybuffer_info(env, argv[6], &data, &length) != napi_ok) {
        if (napi_get_typedarray_info(env, argv[6], &type, &typedLength, &typed, nullptr, nullptr)
            != napi_ok) {
            return nullptr;
        }
        data = typed;
        length = typedLength * 4;
    }
    if (data == nullptr) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(g_lock);
    if (g_frame.empty() || w <= 0 || h <= 0 || x < 0 || y < 0 || x >= g_width
        || y >= g_height) {
        return nullptr;
    }
    const int rows = std::min(h, g_height - y);
    const int cols = std::min(w, g_width - x);
    const int srcStride = stride > 0 ? stride : w * 4;
    if (offset < 0 || size_t(offset) + size_t(srcStride) * size_t(rows) > length) {
        return nullptr;
    }
    const uint8_t *src = static_cast<const uint8_t *>(data) + offset;
    uint8_t *dst = g_frame.data() + size_t(y) * size_t(g_width) * 4 + size_t(x) * 4;
    const size_t rowBytes = size_t(cols) * 4;
    for (int row = 0; row < rows; ++row) {
        memcpy(dst, src, rowBytes);
        src += srcStride;
        dst += size_t(g_width) * 4;
    }
    addDirty(x, y, cols, rows);
    return nullptr;
}

napi_value Present(napi_env env, napi_callback_info info)
{
    (void)env;
    (void)info;
    std::lock_guard<std::mutex> lock(g_lock);
    if (g_window == nullptr || g_frame.empty() || g_dirty.empty()) {
        return nullptr;
    }
    OHNativeWindowBuffer *buffer = nullptr;
    int fence = -1;
    if (OH_NativeWindow_NativeWindowRequestBuffer(g_window, &buffer, &fence) != 0
        || buffer == nullptr) {
        g_dirty.clear();
        return nullptr;
    }
    BufferHandle *handle = OH_NativeWindow_GetBufferHandleFromNative(buffer);
    if (handle == nullptr || handle->size <= 0) {
        OH_NativeWindow_NativeWindowAbortBuffer(g_window, buffer);
        g_dirty.clear();
        return nullptr;
    }
    if (handle->size <= 0 || handle->fd < 0) {
        OH_NativeWindow_NativeWindowAbortBuffer(g_window, buffer);
        g_dirty.clear();
        return nullptr;
    }
    void *mapped = mmap(handle->virAddr, size_t(handle->size), PROT_READ | PROT_WRITE, MAP_SHARED,
                        handle->fd, 0);
    if (mapped == MAP_FAILED) {
        mapped = mmap(nullptr, size_t(handle->size), PROT_READ | PROT_WRITE, MAP_SHARED,
                      handle->fd, 0);
    }
    if (mapped == MAP_FAILED) {
        OH_NativeWindow_NativeWindowAbortBuffer(g_window, buffer);
        g_dirty.clear();
        return nullptr;
    }
    copyFrame(static_cast<uint8_t *>(mapped), handle);
    munmap(mapped, size_t(handle->size));

    // Everything was written: mark the whole buffer instead of a list of
    // rectangles, so the compositor never mixes in stale pixels.
    Region region;
    region.rects = nullptr;
    region.rectNumber = 0;
    OH_NativeWindow_NativeWindowFlushBuffer(g_window, buffer, fence, region);
    g_dirty.clear();
    return nullptr;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"attach", nullptr, Attach, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"detach", nullptr, Detach, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"blit", nullptr, Blit, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"present", nullptr, Present, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

napi_module g_module = {
    1,
    0,
    nullptr,
    Init,
    "orrender",
    nullptr,
    {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterOrRenderModule(void)
{
    napi_module_register(&g_module);
}
