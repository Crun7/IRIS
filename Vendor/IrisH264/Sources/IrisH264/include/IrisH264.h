#ifndef IRIS_H264_H
#define IRIS_H264_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque software encoder. Not thread-safe: use from one queue.
typedef struct IrisH264Encoder IrisH264Encoder;

/// Width and height must be positive multiples of 16. `gop` is the key frame
/// interval in frames (0 = only on request). Returns NULL on failure.
IrisH264Encoder *iris_h264_create(int width, int height, int gop, int kbps, int fps);

/// Changes the target bitrate and frame rate without a key frame.
void iris_h264_rate(IrisH264Encoder *encoder, int kbps, int fps);

/// Encodes one I420 frame. Output is Annex B (start codes) and stays valid
/// until the next call. A key frame carries SPS and PPS. Returns 0 on success.
int iris_h264_encode(IrisH264Encoder *encoder,
                     const uint8_t *y, int y_stride,
                     const uint8_t *u, int u_stride,
                     const uint8_t *v, int v_stride,
                     int force_key, const uint8_t **out, int *out_size, int *is_key);

void iris_h264_destroy(IrisH264Encoder *encoder);

#ifdef __cplusplus
}
#endif
#endif
