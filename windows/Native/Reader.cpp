// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#include "Common.h"
#include <propvarutil.h>
#include <algorithm>

namespace {
const DWORD video = DWORD(MF_SOURCE_READER_FIRST_VIDEO_STREAM);

bool missingCodec(HRESULT result) {
    return result == MF_E_TOPO_CODEC_NOT_FOUND || result == MF_E_INVALIDMEDIATYPE || result == MF_E_UNSUPPORTED_FORMAT || result == MF_E_TRANSFORM_TYPE_NOT_SET;
}

/// Dostęp do bufora dekodera; dla obrazów z GPU kopiuje je najpierw system.
struct LockedImage {
    ComPtr<IMF2DBuffer> plane;
    ComPtr<IMFMediaBuffer> flat;
    BYTE *data = nullptr;
    LONG stride = 0;
    DWORD length = 0;
    bool locked = false;

    HRESULT lock(IMFMediaBuffer *buffer, LONG usualStride) {
        ComPtr<IMF2DBuffer2> sized;
        HRESULT result;
        if (SUCCEEDED(buffer->QueryInterface(IID_PPV_ARGS(&sized)))) {
            BYTE *start = nullptr;
            result = sized->Lock2DSize(MF2DBuffer_LockFlags_Read, &data, &stride, &start, &length);
            plane = sized;
        } else if (SUCCEEDED(buffer->QueryInterface(IID_PPV_ARGS(&plane)))) {
            result = plane->Lock2D(&data, &stride);
            if (SUCCEEDED(result)) buffer->GetCurrentLength(&length);
        } else {
            flat = buffer;
            result = flat->Lock(&data, nullptr, &length);
            stride = usualStride;
        }
        locked = SUCCEEDED(result);
        return result;
    }

    ~LockedImage() {
        if (!locked) return;
        if (plane) plane->Unlock2D(); else flat->Unlock();
    }
};
}

int KNReader::open(bool useHardware) {
    reader.Reset();
    sample.Reset();
    hardware = useHardware && device->manager;
    delivered = false;
    ComPtr<IMFAttributes> options;
    if (FAILED(MFCreateAttributes(&options, 2))) return KN_UNREADABLE;
    if (hardware) {
        options->SetUnknown(MF_SOURCE_READER_D3D_MANAGER, device->manager.Get());
        options->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, TRUE);
    }
    if (FAILED(MFCreateSourceReaderFromURL(path.c_str(), options.Get(), &reader))) return KN_UNREADABLE;
    reader->SetStreamSelection(DWORD(MF_SOURCE_READER_ALL_STREAMS), FALSE);
    if (FAILED(reader->SetStreamSelection(video, TRUE))) return KN_UNREADABLE;

    ComPtr<IMFMediaType> native;
    if (FAILED(reader->GetNativeMediaType(video, 0, &native))) return KN_UNREADABLE;
    GUID codec = {};
    UINT32 width = 0, height = 0, numerator = 0, denominator = 1, profile = 0;
    native->GetGUID(MF_MT_SUBTYPE, &codec);
    if (FAILED(MFGetAttributeSize(native.Get(), MF_MT_FRAME_SIZE, &width, &height)) || width < 16 || height < 16
        || width > D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION || height > D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION) return KN_UNREADABLE;
    MFGetAttributeRatio(native.Get(), MF_MT_FRAME_RATE, &numerator, &denominator);
    native->GetUINT32(MF_MT_MPEG2_PROFILE, &profile);
    info.width = int32_t(width & ~1u);
    info.height = int32_t(height & ~1u);
    info.hevc = codec == MFVideoFormat_HEVC || codec == MFVideoFormat_HEVC_ES;
    info.frame_rate = denominator ? double(numerator) / denominator : 0;
    PROPVARIANT duration;
    PropVariantInit(&duration);
    if (SUCCEEDED(reader->GetPresentationAttribute(DWORD(MF_SOURCE_READER_MEDIASOURCE), MF_PD_DURATION, &duration)) && duration.vt == VT_UI8)
        info.duration = double(duration.uhVal.QuadPart) / 1e7;
    PropVariantClear(&duration);

    // Profil Main 10 wymaga 10-bitowego wyjścia; przy nieznanym profilu decyduje dekoder.
    const bool deepFirst = info.hevc && profile == eAVEncH265VProfile_Main_420_10;
    HRESULT result = E_FAIL;
    for (int attempt = 0; attempt < 2; ++attempt) {
        const bool deep = (attempt == 0) == deepFirst;
        if (deep && !info.hevc) break;
        ComPtr<IMFMediaType> wanted;
        if (FAILED(MFCreateMediaType(&wanted))) return KN_UNREADABLE;
        wanted->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        wanted->SetGUID(MF_MT_SUBTYPE, deep ? MFVideoFormat_P010 : MFVideoFormat_NV12);
        result = reader->SetCurrentMediaType(video, nullptr, wanted.Get());
        if (SUCCEEDED(result)) {
            info.ten_bit = deep;
            break;
        }
    }
    if (FAILED(result)) return missingCodec(result) ? KN_NO_DECODER : KN_DECODING;
    return SUCCEEDED(describe()) ? KN_OK : KN_DECODING;
}

HRESULT KNReader::describe() {
    HRESULT result = reader->GetCurrentMediaType(video, type.ReleaseAndGetAddressOf());
    if (FAILED(result)) return result;
    UINT32 width = 0, value = 0;
    if (FAILED(result = MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &width, &rows))) return result;
    // Dekoder może podać obraz mniejszy niż w nagłówku pliku; czytanie poza bufor jest wtedy wykluczone.
    if (int32_t(width) < info.width || int32_t(rows) < info.height) return MF_E_INVALIDMEDIATYPE;
    stride = SUCCEEDED(type->GetUINT32(MF_MT_DEFAULT_STRIDE, &value)) ? LONG(INT32(value)) : LONG(width) * (info.ten_bit ? 2 : 1);
    fullRange = SUCCEEDED(type->GetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, &value)) && value == MFNominalRange_0_255;
    wideGamut = SUCCEEDED(type->GetUINT32(MF_MT_YUV_MATRIX, &value)) && (value == MFVideoTransferMatrix_BT2020_10 || value == MFVideoTransferMatrix_BT2020_12);
    return S_OK;
}

extern "C" {

int kn_reader_open(KNDevice *device, const char *path, KNReader **output) {
    *output = nullptr;
    auto *reader = new KNReader();
    reader->device = device;
    reader->path = nativePath(path);
    int status = reader->open(true);
    if (status != KN_OK && status != KN_UNREADABLE) status = reader->open(false);
    if (status != KN_OK) {
        delete reader;
        return status;
    }
    *output = reader;
    return KN_OK;
}

void kn_reader_close(KNReader *reader) { delete reader; }
void kn_reader_info(KNReader *reader, KNVideoInfo *info) { *info = reader->info; }

int kn_reader_seek(KNReader *r, double seconds) {
    PROPVARIANT position;
    PropVariantInit(&position);
    position.vt = VT_I8;
    position.hVal.QuadPart = LONGLONG(std::max(seconds, 0.0) * 1e7 + 0.5);
    r->sample.Reset();
    r->position = seconds;
    return SUCCEEDED(r->reader->SetCurrentPosition(GUID_NULL, position)) ? KN_OK : KN_DECODING;
}

int kn_reader_next(KNReader *r, double *time) {
    r->sample.Reset();
    for (int empty = 0; empty < 1000; ++empty) {
        DWORD flags = 0;
        LONGLONG stamp = 0;
        HRESULT result = r->reader->ReadSample(video, 0, nullptr, &flags, &stamp, &r->sample);
        if (SUCCEEDED(result) && (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED)) result = r->describe();
        if (FAILED(result) || (flags & MF_SOURCE_READERF_ERROR)) {
            // Sterownik karty bywa zawodny przy nietypowych rozmiarach; dekoder programowy zaczyna wtedy od tego samego miejsca.
            if (!r->hardware || r->delivered) return KN_DECODING;
            const double position = r->position;
            const int status = r->open(false);
            if (status != KN_OK) return status;
            if (position > 0 && kn_reader_seek(r, position) != KN_OK) return KN_DECODING;
            continue;
        }
        if (r->sample) {
            r->delivered = true;
            *time = double(stamp) / 1e7;
            return KN_OK;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) return KN_END;
    }
    return KN_DECODING;
}

int kn_reader_frame(KNReader *r, KNFrame **output) {
    *output = nullptr;
    ComPtr<IMFMediaBuffer> buffer;
    if (!r->sample || FAILED(r->sample->GetBufferByIndex(0, &buffer))) return KN_DECODING;
    KNDevice *d = r->device;
    const UINT width = UINT(r->info.width), height = UINT(r->info.height);
    const bool deep = r->info.ten_bit != 0;
    KNFrame *frame = nullptr;

    ComPtr<IMFDXGIBuffer> onCard;
    ComPtr<ID3D11Texture2D> decoded;
    UINT slice = 0;
    if (SUCCEEDED(buffer.As(&onCard)) && SUCCEEDED(onCard->GetResource(IID_PPV_ARGS(&decoded))) && SUCCEEDED(onCard->GetSubresourceIndex(&slice))) {
        D3D11_TEXTURE2D_DESC desc;
        decoded->GetDesc(&desc);
        if (desc.Format == (deep ? DXGI_FORMAT_P010 : DXGI_FORMAT_NV12) && desc.Width >= width && desc.Height >= height)
            frame = d->takeFrame(width, height, deep, true);
        if (frame) {
            const D3D11_BOX box = {0, 0, 0, width, height, 1};
            std::lock_guard<std::mutex> lock(d->gate);
            d->context->CopySubresourceRegion(frame->luma.Get(), 0, 0, 0, 0, decoded.Get(), slice, &box);
        }
    }
    if (!frame) {
        LockedImage image;
        if (FAILED(image.lock(buffer.Get(), r->stride)) || image.stride < LONG(width * (deep ? 2 : 1))) return KN_DECODING;
        const size_t needed = size_t(image.stride) * r->rows + size_t(image.stride) * (height / 2 - 1) + size_t(width) * (deep ? 2 : 1);
        if (image.length && image.length < needed) return KN_DECODING;
        frame = d->takeFrame(width, height, deep, false);
        if (!frame) return KN_RENDER;
        std::lock_guard<std::mutex> lock(d->gate);
        d->context->UpdateSubresource(frame->luma.Get(), 0, nullptr, image.data, image.stride, 0);
        d->context->UpdateSubresource(frame->chroma.Get(), 0, nullptr, image.data + size_t(image.stride) * r->rows, image.stride, 0);
    }
    frame->fullRange = r->fullRange;
    frame->wideGamut = r->wideGamut;
    *output = frame;
    return KN_OK;
}

}
