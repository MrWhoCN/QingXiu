#include "encode.h"
#include "cwebp.h"
int qx_webp(const uint8_t *rgba, int w, int h, float q, int alpha, const uint8_t **out, size_t *n) {
  WebPConfig c; WebPPicture p; WebPMemoryWriter m; if (!WebPConfigPreset(&c, WEBP_PRESET_PHOTO, q) || !WebPPictureInit(&p)) return 0;
  c.method = 4; c.use_sharp_yuv = 1; c.thread_level = 1; if (q >= 100) c.lossless = 0;
  p.width = w; p.height = h; p.use_argb = 1; WebPMemoryWriterInit(&m); p.writer = WebPMemoryWrite; p.custom_ptr = &m;
  int ok = (alpha ? WebPPictureImportRGBA(&p, rgba, w * 4) : WebPPictureImportRGBX(&p, rgba, w * 4)) && WebPEncode(&c, &p);
  WebPPictureFree(&p); if (!ok) { WebPMemoryWriterClear(&m); return 0; } *out = m.mem; *n = m.size; return 1; }
void qx_webp_free(const uint8_t *p) { WebPFree((void *)p); }
