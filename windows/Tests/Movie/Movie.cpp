// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#include "KeelTestMovie.h"
#include <windows.h>
#include <objbase.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>
#include <string>

using Microsoft::WRL::ComPtr;
#define TRY(call) if (HRESULT result = (call); FAILED(result)) return result

static HRESULT describe(ComPtr<IMFMediaType> &type, const GUID &format, UINT32 width, UINT32 height, double rate) {
    TRY(MFCreateMediaType(&type));
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    type->SetGUID(MF_MT_SUBTYPE, format);
    type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    MFSetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, width, height);
    MFSetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, UINT32(rate * 1000 + 0.5), 1000);
    MFSetAttributeRatio(type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    return S_OK;
}

int32_t kt_movie(const char *path, int32_t width, int32_t height, double rate, int32_t count,
                 void (*draw)(int32_t, uint8_t *, void *), void *context) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    TRY(MFStartup(MF_VERSION, MFSTARTUP_LITE));
    wchar_t wide[1024];
    MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, 1024);
    std::wstring name(wide);
    for (wchar_t &c : name) if (c == L'/') c = L'\\';
    ComPtr<IMFSinkWriter> writer;
    ComPtr<IMFMediaType> output, input;
    DWORD stream = 0;
    TRY(MFCreateSinkWriterFromURL(name.c_str(), nullptr, nullptr, &writer));
    TRY(describe(output, MFVideoFormat_H264, width, height, rate));
    output->SetUINT32(MF_MT_AVG_BITRATE, 40'000'000);
    TRY(writer->AddStream(output.Get(), &stream));
    TRY(describe(input, MFVideoFormat_NV12, width, height, rate));
    TRY(writer->SetInputMediaType(stream, input.Get(), nullptr));
    TRY(writer->BeginWriting());
    const DWORD size = DWORD(width) * height * 3 / 2;
    for (int32_t n = 0; n < count; ++n) {
        ComPtr<IMFMediaBuffer> buffer;
        ComPtr<IMFSample> sample;
        BYTE *data = nullptr;
        TRY(MFCreateMemoryBuffer(size, &buffer));
        TRY(buffer->Lock(&data, nullptr, nullptr));
        draw(n, data, context);
        buffer->Unlock();
        buffer->SetCurrentLength(size);
        TRY(MFCreateSample(&sample));
        sample->AddBuffer(buffer.Get());
        sample->SetSampleTime(LONGLONG(n / rate * 1e7 + 0.5));
        sample->SetSampleDuration(LONGLONG(1e7 / rate + 0.5));
        TRY(writer->WriteSample(stream, sample.Get()));
    }
    return writer->Finalize();
}
