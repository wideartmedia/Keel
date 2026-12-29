// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#include "Common.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
/// Napis gotowy do nałożenia: krycie liter 0-255 na prostokącie tła.
struct Label {
    int width = 0, height = 0;
    std::vector<uint8_t> mask;

    void make(const std::wstring &text, int size) {
        HDC canvas = CreateCompatibleDC(nullptr);
        HFONT font = CreateFontW(-size, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                                 ANTIALIASED_QUALITY, DEFAULT_PITCH, L"Segoe UI");
        HGDIOBJ oldFont = SelectObject(canvas, font);
        SIZE extent = {};
        GetTextExtentPoint32W(canvas, text.c_str(), int(text.size()), &extent);
        width = int(extent.cx + size) & ~1;
        height = int(extent.cy + size / 4) & ~1;
        BITMAPINFO info = {};
        info.bmiHeader = {sizeof(BITMAPINFOHEADER), width, -height, 1, 32, BI_RGB};
        void *pixels = nullptr;
        HBITMAP bitmap = CreateDIBSection(canvas, &info, DIB_RGB_COLORS, &pixels, nullptr, 0);
        if (bitmap && pixels) {
            HGDIOBJ oldBitmap = SelectObject(canvas, bitmap);
            SetBkMode(canvas, TRANSPARENT);
            SetTextColor(canvas, RGB(255, 255, 255));
            TextOutW(canvas, size / 2, size / 8, text.c_str(), int(text.size()));
            GdiFlush();
            mask.resize(size_t(width) * height);
            for (size_t i = 0; i < mask.size(); ++i) mask[i] = static_cast<const uint8_t *>(pixels)[i * 4 + 1];
            SelectObject(canvas, oldBitmap);
        } else {
            width = height = 0;
        }
        if (bitmap) DeleteObject(bitmap);
        SelectObject(canvas, oldFont);
        DeleteObject(font);
        DeleteDC(canvas);
    }

    /// Tło przyciemnia obraz do 35%, litery mają jasność 90%.
    template <typename Sample> void draw(uint8_t *luma, uint8_t *chroma, size_t stride, int left, int top, int maxWidth, int maxHeight) const {
        const double unit = sizeof(Sample) == 2 ? 256 : 1;
        const unsigned keep = sizeof(Sample) == 2 ? 0xFFC0 : 0xFF;
        for (int y = 0; y < std::min(height, maxHeight); ++y) {
            auto *line = reinterpret_cast<Sample *>(luma + size_t(top + y) * stride);
            auto *color = reinterpret_cast<Sample *>(chroma + size_t(top + y) / 2 * stride);
            for (int x = 0; x < std::min(width, maxWidth); ++x) {
                const double text = mask[size_t(y) * width + x] / 255.0;
                const double light = (16 + (line[left + x] / unit - 16) * 0.35) * (1 - text) + 213 * text;
                line[left + x] = Sample(unsigned(std::clamp(light, 0.0, 255.0) * unit) & keep);
                if (y % 2 == 0) color[left + x] = Sample(unsigned((128 + (color[left + x] / unit - 128) * 0.35 * (1 - text)) * unit) & keep);
            }
        }
    }
};

struct Slot {
    Texture luma, chroma;
    ComPtr<ID3D11Texture2D> lumaCopy, chromaCopy;
    LONGLONG time = 0;
    bool busy = false;
};
}

struct KNWriter {
    KNDevice *device = nullptr;
    ComPtr<IMFSinkWriter> writer;
    ComPtr<IMFSourceReader> sound;
    DWORD videoStream = 0, soundStream = 0;
    UINT width = 0, height = 0;
    bool deep = false, soundDone = true;
    LONGLONG frameTime = 0;
    Slot slots[3];
    size_t next = 0;
    std::vector<Label> labels;

    HRESULT open(KNReader *source, const KNWriterOptions &o);
    HRESULT flush(Slot &slot);
    HRESULT copySound(LONGLONG until);
};

namespace {
/// Własności wspólne dla strumienia wyjściowego i wejściowego kodera; opis kolorów przechodzi bez zmian ze źródła.
HRESULT videoType(ComPtr<IMFMediaType> &type, const GUID &format, const KNWriterOptions &o, IMFMediaType *source) {
    HRESULT result = MFCreateMediaType(&type);
    if (FAILED(result)) return result;
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    type->SetGUID(MF_MT_SUBTYPE, format);
    type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    MFSetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, UINT32(o.width), UINT32(o.height));
    MFSetAttributeRatio(type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    UINT32 numerator = UINT32(std::lround(o.frame_rate * 1000)), denominator = 1000;
    MFAverageTimePerFrameToFrameRate(UINT64(1e7 / o.frame_rate + 0.5), &numerator, &denominator);
    MFSetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, numerator, denominator);
    for (const GUID &key : {MF_MT_VIDEO_PRIMARIES, MF_MT_TRANSFER_FUNCTION, MF_MT_YUV_MATRIX, MF_MT_VIDEO_NOMINAL_RANGE}) {
        UINT32 value = 0;
        if (source && SUCCEEDED(source->GetUINT32(key, &value))) type->SetUINT32(key, value);
    }
    return S_OK;
}
}

HRESULT KNWriter::open(KNReader *source, const KNWriterOptions &o) {
    width = UINT(o.width);
    height = UINT(o.height);
    deep = o.ten_bit != 0;
    frameTime = LONGLONG(1e7 / o.frame_rate + 0.5);
    ComPtr<IMFAttributes> options, encoding;
    HRESULT result = MFCreateAttributes(&options, 2);
    if (FAILED(result)) return result;
    options->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, TRUE);
    options->SetGUID(MF_TRANSCODE_CONTAINERTYPE, MFTranscodeContainerType_MPEG4);
    if (FAILED(result = MFCreateSinkWriterFromURL(nativePath(o.destination).c_str(), nullptr, options.Get(), &writer))) return result;

    ComPtr<IMFMediaType> output, input;
    if (FAILED(result = videoType(output, o.hevc ? MFVideoFormat_HEVC : MFVideoFormat_H264, o, source->type.Get()))) return result;
    output->SetUINT32(MF_MT_AVG_BITRATE, UINT32(std::min(o.bitrate, 4e9)));
    output->SetUINT32(MF_MT_MPEG2_PROFILE, o.hevc ? UINT32(deep ? eAVEncH265VProfile_Main_420_10 : eAVEncH265VProfile_Main_420_8) : UINT32(eAVEncH264VProfile_High));
    output->SetUINT32(MF_MT_MAX_KEYFRAME_SPACING, UINT32(std::max(o.keyframe_interval, 1)));
    if (FAILED(result = writer->AddStream(output.Get(), &videoStream))) return result;
    if (FAILED(result = videoType(input, deep ? MFVideoFormat_P010 : MFVideoFormat_NV12, o, source->type.Get()))) return result;
    input->SetUINT32(MF_MT_DEFAULT_STRIDE, width * (deep ? 2 : 1));
    MFCreateAttributes(&encoding, 1);
    if (encoding) encoding->SetUINT32(CODECAPI_AVEncMPVGOPSize, UINT32(std::max(o.keyframe_interval, 1)));
    // Nie każdy koder przyjmuje długość grupy obrazów jako parametr; wtedy zostaje ta z opisu strumienia.
    result = writer->SetInputMediaType(videoStream, input.Get(), encoding.Get());
    if (FAILED(result)) result = writer->SetInputMediaType(videoStream, input.Get(), nullptr);
    if (FAILED(result)) return result;

    if (o.sound) {
        const DWORD audio = DWORD(MF_SOURCE_READER_FIRST_AUDIO_STREAM);
        ComPtr<IMFMediaType> type;
        if (SUCCEEDED(MFCreateSourceReaderFromURL(nativePath(o.sound).c_str(), nullptr, &sound))
            && SUCCEEDED(sound->SetStreamSelection(DWORD(MF_SOURCE_READER_ALL_STREAMS), FALSE)) && SUCCEEDED(sound->SetStreamSelection(audio, TRUE))
            && SUCCEEDED(sound->GetNativeMediaType(audio, 0, &type)) && SUCCEEDED(writer->AddStream(type.Get(), &soundStream))) {
            // Ten sam typ po obu stronach kopiuje dźwięk bez ponownego kodowania.
            if (FAILED(result = sound->SetCurrentMediaType(audio, nullptr, type.Get()))) return result;
            if (FAILED(result = writer->SetInputMediaType(soundStream, type.Get(), nullptr))) return result;
            soundDone = false;
        } else {
            sound.Reset();
        }
    }
    for (Slot &slot : slots) {
        const UINT bind = D3D11_BIND_UNORDERED_ACCESS;
        if (FAILED(result = device->texture(slot.luma, width, height, deep ? DXGI_FORMAT_R16_UNORM : DXGI_FORMAT_R8_UNORM, bind))
            || FAILED(result = device->texture(slot.chroma, width / 2, height / 2, deep ? DXGI_FORMAT_R16G16_UNORM : DXGI_FORMAT_R8G8_UNORM, bind))
            || FAILED(result = device->staging(slot.lumaCopy, slot.luma)) || FAILED(result = device->staging(slot.chromaCopy, slot.chroma))) return result;
    }
    if (o.label_before && o.label_after) {
        labels.resize(2);
        labels[0].make(wideText(o.label_before), std::max(int(height) / 24, 8));
        labels[1].make(wideText(o.label_after), std::max(int(height) / 24, 8));
    }
    return writer->BeginWriting();
}

HRESULT KNWriter::flush(Slot &slot) {
    if (!slot.busy) return S_OK;
    slot.busy = false;
    const size_t row = size_t(width) * (deep ? 2 : 1), size = row * height * 3 / 2;
    ComPtr<IMFMediaBuffer> buffer;
    ComPtr<IMFSample> sample;
    BYTE *data = nullptr;
    HRESULT result = MFCreateAlignedMemoryBuffer(DWORD(size), MF_64_BYTE_ALIGNMENT, &buffer);
    if (FAILED(result) || FAILED(result = buffer->Lock(&data, nullptr, nullptr))) return result;
    {
        std::lock_guard<std::mutex> lock(device->gate);
        result = device->read(slot.lumaCopy.Get(), height, row, data, row);
        if (SUCCEEDED(result)) result = device->read(slot.chromaCopy.Get(), height / 2, row, data + row * height, row);
    }
    if (SUCCEEDED(result)) {
        const int inset = int(height) / 30 & ~1, half = int(width) / 2;
        for (size_t side = 0; side < labels.size(); ++side) {
            const int left = int(side) * half + inset;
            if (deep) labels[side].draw<uint16_t>(data, data + row * height, row, left & ~1, inset, half - inset, int(height) - inset);
            else labels[side].draw<uint8_t>(data, data + row * height, row, left & ~1, inset, half - inset, int(height) - inset);
        }
    }
    buffer->Unlock();
    if (FAILED(result)) return result;
    buffer->SetCurrentLength(DWORD(size));
    if (FAILED(result = MFCreateSample(&sample)) || FAILED(result = sample->AddBuffer(buffer.Get()))) return result;
    sample->SetSampleTime(slot.time);
    sample->SetSampleDuration(frameTime);
    if (FAILED(result = writer->WriteSample(videoStream, sample.Get()))) return result;
    return copySound(slot.time + 5'000'000);
}

/// Dopisuje dźwięk do podanej chwili, żeby obie ścieżki leżały w pliku blisko siebie.
HRESULT KNWriter::copySound(LONGLONG until) {
    while (!soundDone) {
        DWORD flags = 0;
        LONGLONG time = 0;
        ComPtr<IMFSample> sample;
        HRESULT result = sound->ReadSample(DWORD(MF_SOURCE_READER_FIRST_AUDIO_STREAM), 0, nullptr, &flags, &time, &sample);
        if (FAILED(result) || (flags & MF_SOURCE_READERF_ERROR)) return FAILED(result) ? result : E_FAIL;
        if (sample && FAILED(result = writer->WriteSample(soundStream, sample.Get()))) return result;
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) soundDone = true;
        else if (time >= until) break;
    }
    return S_OK;
}

extern "C" {

int kn_writer_open(KNDevice *device, KNReader *source, const KNWriterOptions *options, KNWriter **output) {
    *output = nullptr;
    auto *writer = new KNWriter();
    writer->device = device;
    const HRESULT result = writer->open(source, *options);
    if (SUCCEEDED(result)) {
        *output = writer;
        return KN_OK;
    }
    delete writer;
    const bool codec = result == MF_E_TOPO_CODEC_NOT_FOUND || result == MF_E_INVALIDMEDIATYPE || result == MF_E_UNSUPPORTED_FORMAT
        || result == MF_E_TRANSFORM_TYPE_NOT_SET || result == MF_E_NOT_FOUND || result == MF_E_ATTRIBUTENOTFOUND;
    return codec ? KN_NO_ENCODER : KN_WRITING;
}

int kn_writer_add(KNWriter *w, KNFrame *frame, const KNWarpSet *warp, const KNWarpSet *before, double time) {
    Slot &slot = w->slots[w->next++ % 3];
    if (FAILED(w->flush(slot))) return KN_WRITING;
    KNDevice *d = w->device;
    std::lock_guard<std::mutex> lock(d->gate);
    if (before && FAILED(d->warp(frame, before, slot.luma.output.Get(), slot.chroma.output.Get()))) return KN_FRAME;
    if (FAILED(d->warp(frame, warp, slot.luma.output.Get(), slot.chroma.output.Get()))) return KN_FRAME;
    d->context->CopyResource(slot.lumaCopy.Get(), slot.luma.texture.Get());
    d->context->CopyResource(slot.chromaCopy.Get(), slot.chroma.texture.Get());
    d->context->Flush();
    slot.time = LONGLONG(std::max(time, 0.0) * 1e7 + 0.5);
    slot.busy = true;
    return KN_OK;
}

int kn_writer_finish(KNWriter *w) {
    for (int i = 0; i < 3; ++i)
        if (FAILED(w->flush(w->slots[w->next++ % 3]))) return KN_WRITING;
    if (FAILED(w->copySound(MAXLONGLONG))) return KN_WRITING;
    return SUCCEEDED(w->writer->Finalize()) ? KN_OK : KN_WRITING;
}

void kn_writer_close(KNWriter *writer) { delete writer; }

}
