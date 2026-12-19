// Thin wrapper over minih264 (CC0, https://github.com/lieff/minih264).
#define MINIH264_IMPLEMENTATION
#include "minih264e.h"
#include "IrisH264.h"
#include <stdlib.h>

struct IrisH264Encoder {
    H264E_persist_t *persist;
    H264E_scratch_t *scratch;
    int width, height, gop, kbps, fps, count;
};

IrisH264Encoder *iris_h264_create(int width, int height, int gop, int kbps, int fps) {
    if (width <= 0 || height <= 0 || width % 16 || height % 16 || kbps <= 0 || fps <= 0) return NULL;
    H264E_create_param_t param;
    memset(&param, 0, sizeof(param));
    param.width = width;
    param.height = height;
    param.gop = gop;
    // Level follows the VBV size. One second of data keeps latency bounded.
    param.vbv_size_bytes = kbps * 1000 / 8;
    param.vbv_overflow_empty_frame_flag = 0;
    param.vbv_underflow_stuffing_flag = 0;
    param.fine_rate_control_flag = 0;
    param.const_input_flag = 1;
    param.max_long_term_reference_frames = 0;
    param.enableNEON = 1;
    param.temporal_denoise_flag = 0;
    int persist_size = 0, scratch_size = 0;
    if (H264E_sizeof(&param, &persist_size, &scratch_size) != H264E_STATUS_SUCCESS) return NULL;
    IrisH264Encoder *e = calloc(1, sizeof(IrisH264Encoder));
    if (!e) return NULL;
    e->persist = malloc((size_t)persist_size);
    e->scratch = malloc((size_t)scratch_size);
    if (!e->persist || !e->scratch || H264E_init(e->persist, &param) != H264E_STATUS_SUCCESS) {
        iris_h264_destroy(e);
        return NULL;
    }
    e->width = width; e->height = height; e->gop = gop; e->kbps = kbps; e->fps = fps;
    return e;
}

void iris_h264_rate(IrisH264Encoder *e, int kbps, int fps) {
    if (!e) return;
    if (kbps > 0) e->kbps = kbps;
    if (fps > 0) e->fps = fps;
}

int iris_h264_encode(IrisH264Encoder *e,
                     const uint8_t *y, int y_stride, const uint8_t *u, int u_stride,
                     const uint8_t *v, int v_stride,
                     int force_key, const uint8_t **out, int *out_size, int *is_key) {
    if (!e || !y || !u || !v || !out || !out_size) return H264E_STATUS_BAD_ARGUMENT;
    H264E_run_param_t run;
    memset(&run, 0, sizeof(run));
    run.encode_speed = 6;
    int key = force_key || e->count == 0 || (e->gop > 0 && e->count % e->gop == 0);
    run.frame_type = key ? H264E_FRAME_TYPE_KEY : H264E_FRAME_TYPE_P;
    run.desired_frame_bytes = e->kbps * 1000 / 8 / e->fps;
    run.qp_min = 18;
    run.qp_max = 44;
    // RTP packetization splits NAL units itself; one NAL per slice is fine.
    run.desired_nalu_bytes = 0;
    H264E_io_yuv_t frame;
    frame.yuv[0] = (unsigned char *)y; frame.stride[0] = y_stride;
    frame.yuv[1] = (unsigned char *)u; frame.stride[1] = u_stride;
    frame.yuv[2] = (unsigned char *)v; frame.stride[2] = v_stride;
    unsigned char *coded = NULL;
    int size = 0;
    int status = H264E_encode(e->persist, e->scratch, &run, &frame, &coded, &size);
    if (status != H264E_STATUS_SUCCESS) return status;
    e->count = key ? 1 : e->count + 1;
    *out = coded;
    *out_size = size;
    if (is_key) *is_key = key;
    return 0;
}

void iris_h264_destroy(IrisH264Encoder *e) {
    if (!e) return;
    free(e->persist);
    free(e->scratch);
    free(e);
}
