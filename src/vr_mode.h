/* VR layouts and how to guess them. LGPL 2.1+ */
#ifndef VR_MODE_H
#define VR_MODE_H

#include <stdbool.h>

/* The numbers are shared with lua/vr_video.lua and the "vr-mode" option. */
enum vr_mode {
    VR_AUTO = 0,
    VR_OFF = 1,
    VR_180_SBS = 2,         /* two half spheres side by side, equirectangular */
    VR_180_SBS_FISHEYE = 3, /* two round fisheye pictures side by side */
    VR_180_TB = 4,
    VR_180_MONO = 5,
    VR_180_MONO_FISHEYE = 6,
    VR_360_MONO = 7,
    VR_360_TB = 8,
    VR_360_SBS = 9,
    VR_MODE_COUNT
};

enum vr_layout { VR_LAYOUT_MONO, VR_LAYOUT_SBS, VR_LAYOUT_TB };
enum vr_shape  { VR_SHAPE_FLAT, VR_SHAPE_360, VR_SHAPE_180, VR_SHAPE_FISHEYE };

typedef struct {
    enum vr_shape  shape;
    enum vr_layout layout;
    bool  second_eye;   /* show the right (or bottom) picture */
    float lens_degrees; /* field of view of a fisheye lens */
} vr_projection_t;

typedef struct {
    const char *name;        /* file name or title, may be NULL */
    unsigned width, height;  /* visible size, after pixel aspect ratio */
    bool tagged_sphere;      /* the file says it is equirectangular */
    enum vr_layout tagged_layout;
} vr_source_t;

const char *vr_mode_name(int mode);
vr_projection_t vr_mode_projection(int mode);

/* Returns VR_OFF when nothing says that the video is VR. lens_degrees is set
 * to the lens named in the file name (MKX200 -> 200), else to 180. */
int vr_detect(const vr_source_t *src, float *lens_degrees);

#endif
