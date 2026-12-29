// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#include "Common.h"
#include "Shaders.h"
#include <d3dcompiler.h>
#include <cmath>
#include <cstring>

namespace {
struct ShrinkConstants {
    UINT size[2];
    float ratio[2], range[4], matrix[4];
};

HRESULT compile(const char *entry, const char *target, ComPtr<ID3DBlob> &code) {
    ComPtr<ID3DBlob> errors;
    HRESULT result = D3DCompile(shaderSource, strlen(shaderSource), "keel", nullptr, nullptr, entry, target, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &errors);
    if (FAILED(result) && errors) OutputDebugStringA(static_cast<const char *>(errors->GetBufferPointer()));
    return result;
}

/// Media Foundation i COM startują raz na proces i działają do jego końca.
bool startMedia() {
    static const bool ready = [] {
        CO_MTA_USAGE_COOKIE cookie;
        CoIncrementMTAUsage(&cookie);
        return SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE));
    }();
    return ready;
}

/// Kod shaderów kompiluje się raz; każde urządzenie tworzy z niego własne obiekty.
struct ShaderCode {
    ComPtr<ID3DBlob> warpLuma, warpChroma, shrinkLuma, shrinkColor, viewVertex, viewPixel;
    HRESULT result;
    ShaderCode() {
        result = compile("warpLuma", "cs_5_0", warpLuma);
        if (SUCCEEDED(result)) result = compile("warpChroma", "cs_5_0", warpChroma);
        if (SUCCEEDED(result)) result = compile("shrinkLuma", "cs_5_0", shrinkLuma);
        if (SUCCEEDED(result)) result = compile("shrinkColor", "cs_5_0", shrinkColor);
        if (SUCCEEDED(result)) result = compile("viewVertex", "vs_5_0", viewVertex);
        if (SUCCEEDED(result)) result = compile("viewPixel", "ps_5_0", viewPixel);
    }
};

const ShaderCode &shaderCode() {
    static const ShaderCode code;
    return code;
}

/// Skala i przesunięcie próbek: 64-940 / 64-960 dla 10 bitów w górnej części próbki, 16-235 / 16-240 dla 8 bitów.
void sampleRange(const KNFrame *frame, float range[4]) {
    const float unit = frame->deep ? 65535.0f / 64 : 255.0f, step = frame->deep ? 4.0f : 1.0f;
    const float black = frame->fullRange ? 0 : 16 * step, luma = (frame->fullRange ? 255.75f : 219) * step, chroma = (frame->fullRange ? 255.75f : 224) * step;
    range[0] = unit / luma;
    range[1] = black / luma;
    range[2] = unit / chroma;
    range[3] = 128 * step / chroma;
}

void colorMatrix(const KNFrame *frame, float matrix[4]) {
    const float rec709[] = {1.5748f, 0.18732f, 0.46812f, 1.8556f}, rec2020[] = {1.4746f, 0.16455f, 0.57135f, 1.8814f};
    memcpy(matrix, frame->wideGamut ? rec2020 : rec709, 16);
}

/// Najpierw wydajna karta graficzna, potem domyślna, na końcu sterownik programowy systemu.
HRESULT createDevice(ComPtr<ID3D11Device> &device, ComPtr<ID3D11DeviceContext> &context) {
    const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
    ComPtr<IDXGIAdapter1> fast;
    ComPtr<IDXGIFactory6> factory;
    if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) {
        factory->EnumAdapterByGpuPreference(0, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&fast));
        DXGI_ADAPTER_DESC1 info;
        if (fast && SUCCEEDED(fast->GetDesc1(&info)) && (info.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) fast.Reset();
    }
    struct Attempt { IDXGIAdapter *adapter; D3D_DRIVER_TYPE type; UINT flags; };
    const UINT basic = D3D11_CREATE_DEVICE_BGRA_SUPPORT, video = basic | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
    const Attempt attempts[] = {{fast.Get(), D3D_DRIVER_TYPE_UNKNOWN, video}, {nullptr, D3D_DRIVER_TYPE_HARDWARE, video},
                                {nullptr, D3D_DRIVER_TYPE_HARDWARE, basic}, {nullptr, D3D_DRIVER_TYPE_WARP, basic}};
    HRESULT result = E_FAIL;
    for (const Attempt &a : attempts) {
        if (a.type == D3D_DRIVER_TYPE_UNKNOWN && !a.adapter) continue;
        result = D3D11CreateDevice(a.adapter, a.type, nullptr, a.flags, levels, 2, D3D11_SDK_VERSION, &device, nullptr, &context);
        if (SUCCEEDED(result)) return result;
    }
    return result;
}
}

HRESULT KNDevice::create() {
    HRESULT result = createDevice(device, context);
    if (FAILED(result)) return result;
    ComPtr<ID3D11Multithread> threads;
    if (SUCCEEDED(context.As(&threads))) threads->SetMultithreadProtected(TRUE);
    ComPtr<IDXGIDevice> graphics;
    ComPtr<IDXGIAdapter> adapter;
    DXGI_ADAPTER_DESC info = {};
    if (SUCCEEDED(device.As(&graphics)) && SUCCEEDED(graphics->GetAdapter(&adapter)) && SUCCEEDED(adapter->GetDesc(&info))) name = info.Description;

    UINT token = 0;
    if (SUCCEEDED(MFCreateDXGIDeviceManager(&token, &manager)) && FAILED(manager->ResetDevice(device.Get(), token))) manager.Reset();

    const ShaderCode &code = shaderCode();
    if (FAILED(code.result)) return code.result;
    auto bytes = [](const ComPtr<ID3DBlob> &blob) { return blob->GetBufferPointer(); };
    if (FAILED(result = device->CreateComputeShader(bytes(code.warpLuma), code.warpLuma->GetBufferSize(), nullptr, &warpLuma))) return result;
    if (FAILED(result = device->CreateComputeShader(bytes(code.warpChroma), code.warpChroma->GetBufferSize(), nullptr, &warpChroma))) return result;
    if (FAILED(result = device->CreateComputeShader(bytes(code.shrinkLuma), code.shrinkLuma->GetBufferSize(), nullptr, &shrinkLuma))) return result;
    if (FAILED(result = device->CreateComputeShader(bytes(code.shrinkColor), code.shrinkColor->GetBufferSize(), nullptr, &shrinkColor))) return result;
    if (FAILED(result = device->CreateVertexShader(bytes(code.viewVertex), code.viewVertex->GetBufferSize(), nullptr, &viewVertex))) return result;
    if (FAILED(result = device->CreatePixelShader(bytes(code.viewPixel), code.viewPixel->GetBufferSize(), nullptr, &viewPixel))) return result;

    D3D11_SAMPLER_DESC smooth = {};
    smooth.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
    smooth.AddressU = smooth.AddressV = smooth.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    smooth.MaxLOD = D3D11_FLOAT32_MAX;
    if (FAILED(result = device->CreateSamplerState(&smooth, &sampler))) return result;
    const std::pair<ComPtr<ID3D11Buffer> *, UINT> buffers[] = {{&warpConstants, 96}, {&shrinkConstants, 48}, {&viewConstants, 128}};
    static_assert(sizeof(KNWarp) == 96 && sizeof(ShrinkConstants) == 48, "stałe shadera");
    for (auto &[buffer, size] : buffers) {
        const CD3D11_BUFFER_DESC desc(size, D3D11_BIND_CONSTANT_BUFFER, D3D11_USAGE_DYNAMIC, D3D11_CPU_ACCESS_WRITE);
        if (FAILED(result = device->CreateBuffer(&desc, nullptr, buffer->GetAddressOf()))) return result;
    }
    std::vector<float> lanczos(3 * 256 + 2);
    for (size_t i = 0; i < lanczos.size(); ++i) {
        const double x = double(i) / 256 * 3.14159265358979323846;
        lanczos[i] = i >= 3 * 256 ? 0.0f : i == 0 ? 1.0f : float(sin(x) / x * sin(x / 3) / (x / 3));
    }
    return upload(weights, lanczos.data(), 4, UINT(lanczos.size()));
}

HRESULT KNDevice::upload(DynamicBuffer &target, const void *data, UINT stride, UINT count) {
    if (target.size < stride * count) {
        target = {};
        const CD3D11_BUFFER_DESC desc(stride * count, D3D11_BIND_SHADER_RESOURCE, D3D11_USAGE_DYNAMIC, D3D11_CPU_ACCESS_WRITE,
                                      D3D11_RESOURCE_MISC_BUFFER_STRUCTURED, stride);
        HRESULT result = device->CreateBuffer(&desc, nullptr, &target.buffer);
        if (SUCCEEDED(result)) result = device->CreateShaderResourceView(target.buffer.Get(), nullptr, &target.view);
        if (FAILED(result)) return result;
        target.size = stride * count;
    }
    return constants(target.buffer.Get(), data, size_t(stride) * count);
}

HRESULT KNDevice::constants(ID3D11Buffer *buffer, const void *data, size_t size) {
    D3D11_MAPPED_SUBRESOURCE memory;
    HRESULT result = context->Map(buffer, 0, D3D11_MAP_WRITE_DISCARD, 0, &memory);
    if (FAILED(result)) return result;
    memcpy(memory.pData, data, size);
    context->Unmap(buffer, 0);
    return S_OK;
}

HRESULT KNDevice::texture(Texture &t, UINT width, UINT height, DXGI_FORMAT format, UINT bind) {
    if (t.texture && t.width == width && t.height == height && t.format == format) return S_OK;
    t = {};
    const CD3D11_TEXTURE2D_DESC desc(format, width, height, 1, 1, bind);
    HRESULT result = device->CreateTexture2D(&desc, nullptr, &t.texture);
    if (SUCCEEDED(result) && (bind & D3D11_BIND_UNORDERED_ACCESS)) result = device->CreateUnorderedAccessView(t.texture.Get(), nullptr, &t.output);
    if (SUCCEEDED(result) && (bind & D3D11_BIND_RENDER_TARGET)) result = device->CreateRenderTargetView(t.texture.Get(), nullptr, &t.target);
    if (SUCCEEDED(result)) { t.width = width; t.height = height; t.format = format; }
    return result;
}

HRESULT KNDevice::staging(ComPtr<ID3D11Texture2D> &copy, const Texture &source) {
    D3D11_TEXTURE2D_DESC current = {};
    if (copy) copy->GetDesc(&current);
    if (copy && current.Width == source.width && current.Height == source.height && current.Format == source.format) return S_OK;
    const CD3D11_TEXTURE2D_DESC desc(source.format, source.width, source.height, 1, 1, 0, D3D11_USAGE_STAGING, D3D11_CPU_ACCESS_READ);
    return device->CreateTexture2D(&desc, nullptr, copy.ReleaseAndGetAddressOf());
}

HRESULT KNDevice::read(ID3D11Texture2D *copy, UINT rows, size_t rowBytes, uint8_t *output, size_t stride) {
    D3D11_MAPPED_SUBRESOURCE memory;
    HRESULT result = context->Map(copy, 0, D3D11_MAP_READ, 0, &memory);
    if (FAILED(result)) return result;
    for (UINT y = 0; y < rows; ++y) memcpy(output + y * stride, static_cast<const uint8_t *>(memory.pData) + size_t(y) * memory.RowPitch, rowBytes);
    context->Unmap(copy, 0);
    return S_OK;
}

HRESULT KNDevice::warp(KNFrame *frame, const KNWarpSet *set, ID3D11UnorderedAccessView *luma, ID3D11UnorderedAccessView *chroma) {
    const KNWarp &c = set->constants;
    HRESULT result = constants(warpConstants.Get(), &c, sizeof c);
    if (SUCCEEDED(result)) result = upload(angles, set->table, 4, c.table_size);
    if (SUCCEEDED(result)) result = upload(turns, set->rows, 16, c.row_knots);
    if (FAILED(result)) return result;
    ID3D11ShaderResourceView *views[] = {frame->views[0].Get(), frame->views[1].Get(), angles.view.Get(), turns.view.Get(), weights.view.Get()};
    ID3D11UnorderedAccessView *outputs[] = {luma, chroma};
    context->CSSetConstantBuffers(0, 1, warpConstants.GetAddressOf());
    context->CSSetShaderResources(0, 5, views);
    context->CSSetUnorderedAccessViews(0, 2, outputs, nullptr);
    context->CSSetShader(warpLuma.Get(), nullptr, 0);
    context->Dispatch((c.size[0] + 7) / 8, (c.size[1] + 7) / 8, 1);
    context->CSSetShader(warpChroma.Get(), nullptr, 0);
    context->Dispatch((c.size[0] / 2 + 7) / 8, (c.size[1] / 2 + 7) / 8, 1);
    context->ClearState();
    return S_OK;
}

KNFrame *KNDevice::takeFrame(UINT width, UINT height, bool deep, bool planar) {
    {
        std::lock_guard<std::mutex> lock(pool);
        for (size_t i = 0; i < spare.size(); ++i) {
            KNFrame *frame = spare[i];
            if (frame->width != width || frame->height != height || frame->deep != deep || frame->planar != planar) continue;
            spare.erase(spare.begin() + i);
            return frame;
        }
    }
    auto *frame = new KNFrame();
    frame->device = this;
    frame->width = width;
    frame->height = height;
    frame->deep = deep;
    frame->planar = planar;
    const DXGI_FORMAT one = deep ? DXGI_FORMAT_R16_UNORM : DXGI_FORMAT_R8_UNORM, two = deep ? DXGI_FORMAT_R16G16_UNORM : DXGI_FORMAT_R8G8_UNORM;
    HRESULT result;
    if (planar) {
        const CD3D11_TEXTURE2D_DESC desc(deep ? DXGI_FORMAT_P010 : DXGI_FORMAT_NV12, width, height, 1, 1, D3D11_BIND_SHADER_RESOURCE);
        result = device->CreateTexture2D(&desc, nullptr, &frame->luma);
        frame->chroma = frame->luma;
    } else {
        const CD3D11_TEXTURE2D_DESC desc(one, width, height, 1, 1, D3D11_BIND_SHADER_RESOURCE);
        const CD3D11_TEXTURE2D_DESC half(two, width / 2, height / 2, 1, 1, D3D11_BIND_SHADER_RESOURCE);
        result = device->CreateTexture2D(&desc, nullptr, &frame->luma);
        if (SUCCEEDED(result)) result = device->CreateTexture2D(&half, nullptr, &frame->chroma);
    }
    // Format widoku wybiera płaszczyznę wspólnej tekstury.
    const CD3D11_SHADER_RESOURCE_VIEW_DESC first(D3D11_SRV_DIMENSION_TEXTURE2D, one, 0, 1), second(D3D11_SRV_DIMENSION_TEXTURE2D, two, 0, 1);
    if (SUCCEEDED(result)) result = device->CreateShaderResourceView(frame->luma.Get(), &first, &frame->views[0]);
    if (SUCCEEDED(result)) result = device->CreateShaderResourceView(frame->chroma.Get(), &second, &frame->views[1]);
    if (SUCCEEDED(result)) return frame;
    delete frame;
    return nullptr;
}

extern "C" {

int kn_device_create(KNDevice **output) {
    *output = nullptr;
    if (!startMedia()) return KN_NO_GPU;
    auto *device = new KNDevice();
    if (FAILED(device->create())) {
        delete device;
        return KN_NO_GPU;
    }
    *output = device;
    return KN_OK;
}

void kn_device_release(KNDevice *device) {
    if (!device) return;
    for (KNFrame *frame : device->spare) delete frame;
    delete device;
}

void kn_device_name(KNDevice *device, char *buffer, int32_t size) {
    if (size > 0 && !WideCharToMultiByte(CP_UTF8, 0, device->name.c_str(), -1, buffer, size, nullptr, nullptr)) buffer[0] = 0;
}

void kn_hevc_support(int32_t *decoder, int32_t *encoder) {
    *decoder = *encoder = 0;
    if (!startMedia()) return;
    MFT_REGISTER_TYPE_INFO type = {MFMediaType_Video, MFVideoFormat_HEVC};
    const UINT32 flags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_ASYNCMFT | MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER;
    auto count = [&](REFGUID category, MFT_REGISTER_TYPE_INFO *in, MFT_REGISTER_TYPE_INFO *out) {
        IMFActivate **found = nullptr;
        UINT32 number = 0;
        if (FAILED(MFTEnumEx(category, flags, in, out, &found, &number))) return int32_t(0);
        for (UINT32 i = 0; i < number; ++i) found[i]->Release();
        CoTaskMemFree(found);
        return int32_t(number);
    };
    *decoder = count(MFT_CATEGORY_VIDEO_DECODER, &type, nullptr);
    *encoder = count(MFT_CATEGORY_VIDEO_ENCODER, nullptr, &type);
}

void kn_frame_release(KNFrame *frame) {
    if (!frame) return;
    KNDevice *device = frame->device;
    {
        std::lock_guard<std::mutex> lock(device->pool);
        if (device->spare.size() < 8) {
            device->spare.push_back(frame);
            return;
        }
    }
    delete frame;
}

static int shrink(KNDevice *d, KNFrame *frame, int32_t width, int32_t height, uint8_t *output, bool color) {
    std::lock_guard<std::mutex> lock(d->gate);
    Texture &target = color ? d->smallColor : d->smallLuma;
    ComPtr<ID3D11Texture2D> &copy = color ? d->colorCopy : d->lumaCopy;
    if (FAILED(d->texture(target, width, height, color ? DXGI_FORMAT_R8G8B8A8_UNORM : DXGI_FORMAT_R8_UNORM, D3D11_BIND_UNORDERED_ACCESS))
        || FAILED(d->staging(copy, target))) return KN_RENDER;
    ShrinkConstants c = {{UINT(width), UINT(height)}, {float(frame->width) / width, float(frame->height) / height}};
    sampleRange(frame, c.range);
    colorMatrix(frame, c.matrix);
    if (FAILED(d->constants(d->shrinkConstants.Get(), &c, sizeof c))) return KN_RENDER;
    ID3D11ShaderResourceView *views[] = {frame->views[0].Get(), frame->views[1].Get()};
    d->context->CSSetShader(color ? d->shrinkColor.Get() : d->shrinkLuma.Get(), nullptr, 0);
    d->context->CSSetConstantBuffers(1, 1, d->shrinkConstants.GetAddressOf());
    d->context->CSSetShaderResources(0, 2, views);
    d->context->CSSetSamplers(0, 1, d->sampler.GetAddressOf());
    d->context->CSSetUnorderedAccessViews(color ? 2 : 0, 1, target.output.GetAddressOf(), nullptr);
    d->context->Dispatch((width + 7) / 8, (height + 7) / 8, 1);
    d->context->ClearState();
    d->context->CopyResource(copy.Get(), target.texture.Get());
    const size_t row = size_t(width) * (color ? 4 : 1);
    return SUCCEEDED(d->read(copy.Get(), height, row, output, row)) ? KN_OK : KN_RENDER;
}

int kn_frame_luma(KNDevice *device, KNFrame *frame, int32_t width, int32_t height, uint8_t *output) {
    return shrink(device, frame, width, height, output, false);
}

int kn_frame_color(KNDevice *device, KNFrame *frame, int32_t width, int32_t height, uint8_t *output) {
    return shrink(device, frame, width, height, output, true);
}

int kn_view_render(KNDevice *d, KNFrame *frame, const KNWarpSet *warp, const KNView *view, const float *outline, int32_t count,
                   int32_t width, int32_t height, uint8_t *output, int32_t stride) {
    std::lock_guard<std::mutex> lock(d->gate);
    if (FAILED(d->texture(d->screen, width, height, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_RENDER_TARGET))
        || FAILED(d->staging(d->screenCopy, d->screen))) return KN_RENDER;
    struct {
        float boxes[16], range[4], matrix[4], divider, background, line;
        uint32_t mode, count, unused[3];
    } c = {};
    static_assert(sizeof c == 128, "stałe podglądu");
    memcpy(c.boxes, view->before, sizeof c.boxes);
    sampleRange(frame, c.range);
    colorMatrix(frame, c.matrix);
    c.divider = view->divider;
    c.background = view->background;
    c.line = view->line;
    c.mode = view->mode;
    c.count = uint32_t(count);
    const float none[2] = {};
    if (FAILED(d->constants(d->viewConstants.Get(), &c, sizeof c)) || FAILED(d->constants(d->warpConstants.Get(), &warp->constants, sizeof(KNWarp)))
        || FAILED(d->upload(d->angles, warp->table, 4, warp->constants.table_size)) || FAILED(d->upload(d->turns, warp->rows, 16, warp->constants.row_knots))
        || FAILED(d->upload(d->outline, count > 0 ? outline : none, 8, count > 0 ? count : 1))) return KN_RENDER;
    ID3D11DeviceContext *g = d->context.Get();
    ID3D11Buffer *buffers[] = {d->warpConstants.Get(), nullptr, d->viewConstants.Get()};
    ID3D11ShaderResourceView *views[] = {frame->views[0].Get(), frame->views[1].Get(), d->angles.view.Get(), d->turns.view.Get(), d->weights.view.Get(), d->outline.view.Get()};
    const CD3D11_VIEWPORT port(0.0f, 0.0f, float(width), float(height));
    g->OMSetRenderTargets(1, d->screen.target.GetAddressOf(), nullptr);
    g->RSSetViewports(1, &port);
    g->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    g->VSSetShader(d->viewVertex.Get(), nullptr, 0);
    g->PSSetShader(d->viewPixel.Get(), nullptr, 0);
    g->PSSetConstantBuffers(0, 3, buffers);
    g->PSSetShaderResources(0, 6, views);
    g->PSSetSamplers(0, 1, d->sampler.GetAddressOf());
    g->Draw(3, 0);
    g->ClearState();
    g->CopyResource(d->screenCopy.Get(), d->screen.texture.Get());
    return SUCCEEDED(d->read(d->screenCopy.Get(), height, size_t(width) * 4, output, stride)) ? KN_OK : KN_RENDER;
}

}
