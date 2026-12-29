// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

// Warstwa systemowa Windows: Direct3D 11, Media Foundation i pliki. Napisy to UTF-8, czasy to sekundy.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct KNDevice KNDevice;
typedef struct KNReader KNReader;
typedef struct KNFrame KNFrame;
typedef struct KNWriter KNWriter;

typedef enum {
    KN_OK = 0,
    KN_END = 1,
    KN_NO_GPU = -1,
    KN_UNREADABLE = -2,
    KN_NO_DECODER = -3,
    KN_DECODING = -4,
    KN_NO_ENCODER = -5,
    KN_RENDER = -6,
    KN_WRITING = -7,
    KN_FRAME = -8
} KNStatus;

/// Układ pamięci wspólny ze stałymi shadera.
typedef struct {
    float k[4];
    float source_center[2], source_size[2];
    float output_center[2], focal, output_scale;
    float max_radius, max_angle, row_margin, stretch;
    uint32_t row_knots, table_size, ten_bit;
    float gain;
    uint32_t origin[2], size[2];
} KNWarp;

/// Przekształcenie jednej klatki: stałe, tablica kątów i obroty wierszy (x, y, z, w).
typedef struct {
    KNWarp constants;
    const float *table;
    const float *rows;
} KNWarpSet;

typedef struct {
    int32_t width, height, ten_bit, hevc;
    double frame_rate, duration;
} KNVideoInfo;

/// Prostokąty w pikselach widoku: x, y, szerokość, wysokość.
typedef struct {
    float before[4], after[4], before_cell[4], after_cell[4];
    float divider, background, line;
    uint32_t mode;
} KNView;

typedef struct {
    const char *destination;
    /// Plik, z którego kopiowany jest dźwięk; NULL pomija dźwięk.
    const char *sound;
    /// Napisy na filmie porównawczym; NULL oznacza zwykły eksport.
    const char *label_before, *label_after;
    int32_t width, height, hevc, ten_bit, keyframe_interval;
    double frame_rate, bitrate;
} KNWriterOptions;

int kn_device_create(KNDevice **device);
void kn_device_release(KNDevice *device);
/// Nazwa karty graficznej, do diagnostyki.
void kn_device_name(KNDevice *device, char *buffer, int32_t size);
/// Czy system ma dekoder i koder HEVC.
void kn_hevc_support(int32_t *decoder, int32_t *encoder);

int kn_reader_open(KNDevice *device, const char *path, KNReader **reader);
void kn_reader_close(KNReader *reader);
void kn_reader_info(KNReader *reader, KNVideoInfo *info);
/// Przewija do klatki kluczowej nie późniejszej niż podany czas.
int kn_reader_seek(KNReader *reader, double seconds);
/// Dekoduje następną klatkę; KN_END po ostatniej.
int kn_reader_next(KNReader *reader, double *time);
/// Bieżąca klatka w pamięci GPU; zwalnia ją kn_frame_release.
int kn_reader_frame(KNReader *reader, KNFrame **frame);
void kn_frame_release(KNFrame *frame);

/// Pomniejszona luma w pełnym zakresie, `width` bajtów na wiersz.
int kn_frame_luma(KNDevice *device, KNFrame *frame, int32_t width, int32_t height, uint8_t *output);
/// Pomniejszony obraz BGRA, `4 * width` bajtów na wiersz.
int kn_frame_color(KNDevice *device, KNFrame *frame, int32_t width, int32_t height, uint8_t *output);
int kn_view_render(KNDevice *device, KNFrame *frame, const KNWarpSet *warp, const KNView *view, const float *outline, int32_t outline_count,
                   int32_t width, int32_t height, uint8_t *output, int32_t stride);

int kn_writer_open(KNDevice *device, KNReader *source, const KNWriterOptions *options, KNWriter **writer);
/// `before` to nieprzetworzony obraz w lewej połowie filmu porównawczego, inaczej NULL.
int kn_writer_add(KNWriter *writer, KNFrame *frame, const KNWarpSet *warp, const KNWarpSet *before, double time);
int kn_writer_finish(KNWriter *writer);
void kn_writer_close(KNWriter *writer);

/// Katalog dostępny tylko dla bieżącego użytkownika.
int kn_private_directory(const char *path);
/// Chwila uruchomienia procesu albo 0, gdy proces nie działa.
uint64_t kn_process_start(uint32_t process);
uint32_t kn_process_id(void);
int64_t kn_free_space(const char *folder);
int kn_same_file(const char *a, const char *b);
int kn_folder_writable(const char *folder);
/// Przenosi gotowy plik na miejsce i nadaje mu uprawnienia folderu docelowego.
int kn_deliver(const char *file, const char *destination);

#ifdef __cplusplus
}
#endif
