#include "vr_mode.h"
#include <stdio.h>

static int failed;

static void expect(int want, const char *name, unsigned w, unsigned h,
                   bool sphere, enum vr_layout layout, float want_lens)
{
    float lens;
    const vr_source_t src = { name, w, h, sphere, layout };
    const int got = vr_detect(&src, &lens);
    if (got != want || lens != want_lens) {
        printf("FAIL %s %ux%u: %s (lens %g), want %s (lens %g)\n", name, w, h,
               vr_mode_name(got), lens, vr_mode_name(want), want_lens);
        failed++;
    }
}
#define NAME(want, name, w, h) expect(want, name, w, h, false, VR_LAYOUT_MONO, 180)
#define LENS(want, name, w, h, lens) expect(want, name, w, h, false, VR_LAYOUT_MONO, lens)
#define TAG(want, w, h, layout) expect(want, "clip.mp4", w, h, true, layout, 180)

int main(void)
{
    NAME(VR_180_SBS, "trip_180_sbs.mp4", 3840, 1920);
    NAME(VR_180_SBS, "Trip_LR_180.mp4", 5760, 2880);
    NAME(VR_180_SBS, "beach 180x180 3dh.mkv", 7680, 3840);
    NAME(VR_180_SBS, "concert VR.mp4", 3840, 1920);
    NAME(VR_180_SBS, "concert_vr180.mp4", 3840, 2160 * 8 / 9);
    NAME(VR_180_TB, "trip_180_TB.mp4", 2880, 5760);
    NAME(VR_180_MONO, "trip_180.mp4", 2880, 2880);
    NAME(VR_360_MONO, "trip_360.mp4", 3840, 1920);
    NAME(VR_360_TB, "trip_360_TB.mp4", 3840, 3840);
    NAME(VR_360_SBS, "trip_360_sbs.mp4", 7680, 1920);
    LENS(VR_180_SBS_FISHEYE, "scene_MKX200.mp4", 5400, 2700, 200);
    LENS(VR_180_SBS_FISHEYE, "scene_fisheye190.mp4", 5400, 2700, 190);
    NAME(VR_180_MONO_FISHEYE, "scene_fisheye.mp4", 2048, 2048);

    TAG(VR_360_MONO, 3840, 1920, VR_LAYOUT_MONO);
    TAG(VR_180_SBS, 3840, 1920, VR_LAYOUT_SBS);
    TAG(VR_360_TB, 3840, 3840, VR_LAYOUT_TB);

    /* Normal films must stay flat */
    NAME(VR_OFF, "Movie.2023.2160p.4K.WEB.x265.10bit.mkv", 3840, 1920);
    NAME(VR_OFF, "360.2011.1080p.BluRay.mkv", 1920, 1080);
    NAME(VR_OFF, "180.Degrees.South.2010.720p.mkv", 1280, 720);
    NAME(VR_OFF, "clip_360p.mp4", 640, 360);
    NAME(VR_OFF, NULL, 1920, 1080);
    NAME(VR_OFF, "trip_180_sbs.mp4", 0, 0);

    puts(failed ? "mode tests failed" : "mode tests passed");
    return failed != 0;
}
