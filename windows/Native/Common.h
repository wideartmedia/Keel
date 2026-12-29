// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#pragma once
#include <windows.h>
#include <objbase.h>
#include <d3d11_4.h>
#include <dxgi1_6.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <mfobjects.h>
#include <codecapi.h>
#include <wrl/client.h>
#include <atomic>
#include <mutex>
#include <string>
#include <vector>
#include "KeelNative.h"

using Microsoft::WRL::ComPtr;

/// Ścieżka w zapisie Windows; Foundation oddaje ukośniki w drugą stronę, czasem z ukośnikiem przed literą dysku.
std::wstring nativePath(const char *path);
std::wstring wideText(const char *text);

struct Texture {
    ComPtr<ID3D11Texture2D> texture;
    ComPtr<ID3D11ShaderResourceView> view;
    ComPtr<ID3D11UnorderedAccessView> output;
    ComPtr<ID3D11RenderTargetView> target;
    UINT width = 0, height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
};

struct DynamicBuffer {
    ComPtr<ID3D11Buffer> buffer;
    ComPtr<ID3D11ShaderResourceView> view;
    UINT size = 0;
};

struct KNFrame {
    KNDevice *device = nullptr;
    /// Osobne płaszczyzny z pamięci procesora albo jedna wspólna tekstura z dekodera sprzętowego.
    ComPtr<ID3D11Texture2D> luma, chroma;
    ComPtr<ID3D11ShaderResourceView> views[2];
    UINT width = 0, height = 0;
    bool deep = false, planar = false, fullRange = false, wideGamut = false;
};

struct KNDevice {
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    ComPtr<IMFDXGIDeviceManager> manager;
    ComPtr<ID3D11ComputeShader> warpLuma, warpChroma, shrinkLuma, shrinkColor;
    ComPtr<ID3D11VertexShader> viewVertex;
    ComPtr<ID3D11PixelShader> viewPixel;
    ComPtr<ID3D11SamplerState> sampler;
    ComPtr<ID3D11Buffer> warpConstants, shrinkConstants, viewConstants;
    DynamicBuffer angles, turns, weights, outline;
    Texture smallLuma, smallColor, screen;
    ComPtr<ID3D11Texture2D> lumaCopy, colorCopy, screenCopy;
    std::wstring name;
    std::mutex gate, pool;
    std::vector<KNFrame *> spare;

    HRESULT create();
    KNFrame *takeFrame(UINT width, UINT height, bool deep, bool planar);
    HRESULT texture(Texture &t, UINT width, UINT height, DXGI_FORMAT format, UINT bind);
    HRESULT staging(ComPtr<ID3D11Texture2D> &copy, const Texture &source);
    HRESULT upload(DynamicBuffer &target, const void *data, UINT stride, UINT count);
    HRESULT constants(ID3D11Buffer *buffer, const void *data, size_t size);
    /// Zleca przekształcenie obu płaszczyzn do `luma` i `chroma`.
    HRESULT warp(KNFrame *frame, const KNWarpSet *set, ID3D11UnorderedAccessView *luma, ID3D11UnorderedAccessView *chroma);
    HRESULT read(ID3D11Texture2D *copy, UINT rows, size_t rowBytes, uint8_t *output, size_t stride);
};

struct KNReader {
    KNDevice *device = nullptr;
    std::wstring path;
    ComPtr<IMFSourceReader> reader;
    ComPtr<IMFSample> sample;
    ComPtr<IMFMediaType> type;
    KNVideoInfo info = {};
    /// Wysokość bufora dekodera, zwykle wyrównana w górę względem obrazu.
    UINT rows = 0;
    LONG stride = 0;
    bool hardware = true, delivered = false, fullRange = false, wideGamut = false;
    double position = 0;

    int open(bool useHardware);
    HRESULT describe();
};
