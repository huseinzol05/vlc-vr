/* VR layouts and how to guess them. LGPL 2.1+ */
#include "vr_mode.h"

#include <ctype.h>
#include <stddef.h>
#include <string.h>

static const char *const names[VR_MODE_COUNT] = {
    "Auto", "Off", "180 side by side", "180 side by side, fisheye",
    "180 top/bottom", "180 mono", "180 mono, fisheye",
    "360 mono", "360 top/bottom", "360 side by side",
};

const char *vr_mode_name(int mode)
{
    return mode >= 0 && mode < VR_MODE_COUNT ? names[mode] : "?";
}

vr_projection_t vr_mode_projection(int mode)
{
    vr_projection_t p = { VR_SHAPE_FLAT, VR_LAYOUT_MONO, false, 180.f };
    switch (mode) {
    case VR_180_SBS:          p.shape = VR_SHAPE_180;     p.layout = VR_LAYOUT_SBS; break;
    case VR_180_SBS_FISHEYE:  p.shape = VR_SHAPE_FISHEYE; p.layout = VR_LAYOUT_SBS; break;
    case VR_180_TB:           p.shape = VR_SHAPE_180;     p.layout = VR_LAYOUT_TB;  break;
    case VR_180_MONO:         p.shape = VR_SHAPE_180;     break;
    case VR_180_MONO_FISHEYE: p.shape = VR_SHAPE_FISHEYE; break;
    case VR_360_MONO:         p.shape = VR_SHAPE_360;     break;
    case VR_360_TB:           p.shape = VR_SHAPE_360;     p.layout = VR_LAYOUT_TB;  break;
    case VR_360_SBS:          p.shape = VR_SHAPE_360;     p.layout = VR_LAYOUT_SBS; break;
    }
    return p;
}

static bool near(float value, float want)
{
    return value > want * 0.93f && value < want * 1.07f;
}

static bool one_of(const char *word, const char *const *list)
{
    for (; *list; list++)
        if (!strcmp(word, *list))
            return true;
    return false;
}

int vr_detect(const vr_source_t *src, float *lens_degrees)
{
    static const char *const w180[] = { "180", "vr180", "180vr", "180x180", "180sbs", "180lr", "180tb", NULL };
    static const char *const w360[] = { "360", "vr360", "360vr", "360x180", "360sbs", "360lr", "360tb", NULL };
    static const char *const wvr[]  = { "vr", "vr180", "180vr", "vr360", "360vr", "3dvr", "oculus", "gearvr", "quest", NULL };
    static const char *const wsbs[] = { "sbs", "lr", "rl", "hsbs", "fsbs", "3dh", "180sbs", "180lr", "360sbs", "360lr", NULL };
    static const char *const wtb[]  = { "tb", "bt", "ou", "htb", "hou", "3dv", "180tb", "360tb", NULL };
    static const struct { const char *word; float degrees; } lenses[] = {
        { "fisheye", 180 }, { "fisheye180", 180 }, { "f180", 180 }, { "fisheye190", 190 },
        { "rf52", 190 }, { "mkx200", 200 }, { "fisheye200", 200 }, { "mkx220", 220 },
        { "vrca220", 220 },
    };

    bool is180 = false, is360 = false, isvr = false, sbs = false, tb = false;
    float lens = 0;

    const char *s = src->name ? src->name : "";
    while (*s) {
        char word[32];
        size_t n = 0;
        while (*s && !isalnum((unsigned char)*s))
            s++;
        for (; isalnum((unsigned char)*s); s++)
            if (n < sizeof(word) - 1)
                word[n++] = (char)tolower((unsigned char)*s);
        word[n] = '\0';

        is180 |= one_of(word, w180);
        is360 |= one_of(word, w360);
        isvr  |= one_of(word, wvr);
        sbs   |= one_of(word, wsbs);
        tb    |= one_of(word, wtb);
        for (size_t i = 0; i < sizeof(lenses) / sizeof(*lenses); i++)
            if (!strcmp(word, lenses[i].word))
                lens = lenses[i].degrees;
    }

    *lens_degrees = lens > 0 ? lens : 180.f;
    if (!src->width || !src->height)
        return VR_OFF;
    const float aspect = (float)src->width / src->height;

    if (src->tagged_sphere) {
        sbs = src->tagged_layout == VR_LAYOUT_SBS;
        tb  = src->tagged_layout == VR_LAYOUT_TB;
        /* The file does not say how wide the picture is: the shape of one eye does. */
        const float eye = sbs ? aspect / 2 : tb ? aspect * 2 : aspect;
        is180 = !is360 && near(eye, 1.f);
        if (is180)
            return sbs ? VR_180_SBS : tb ? VR_180_TB : VR_180_MONO;
        return sbs ? VR_360_SBS : tb ? VR_360_TB : VR_360_MONO;
    }

    if (lens > 0 && (sbs || near(aspect, 2.f)))
        return VR_180_SBS_FISHEYE;
    if (lens > 0 && near(aspect, 1.f))
        return VR_180_MONO_FISHEYE;

    /* "180" and "360" alone also occur in normal titles, so the picture must
     * have a VR shape, or a second word must say the same. */
    if (is360) {
        if (tb && (isvr || near(aspect, 1.f) || near(aspect, 2.f)))
            return VR_360_TB;
        if (sbs && (isvr || near(aspect, 4.f) || near(aspect, 2.f)))
            return VR_360_SBS;
        if (near(aspect, 1.f))
            return VR_360_TB;
        if (near(aspect, 4.f))
            return VR_360_SBS;
        if (near(aspect, 2.f) || isvr)
            return VR_360_MONO;
        return VR_OFF;
    }
    if (is180 || isvr) {
        if (tb)
            return VR_180_TB;
        if (sbs || near(aspect, 2.f))
            return VR_180_SBS;
        if (near(aspect, 1.f))
            return VR_180_MONO;
        if (near(aspect, 0.5f))
            return VR_180_TB;
    }
    return VR_OFF;
}
