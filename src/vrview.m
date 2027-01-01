/*****************************************************************************
 * vrview.m: VR180/360 video output with keyboard control
 *****************************************************************************
 * Based on modules/video_output/macosx.m of VLC 3.0.24, changed in 2027 for
 * vlc-vr: half sphere and fisheye pictures, view control, render thread.
 *
 * Copyright (C) 2001-2013 VLC authors and VideoLAN
 * $Id$
 *
 * Authors: Derk-Jan Hartman <hartman at videolan dot org>
 *          Eric Petit <titer@m0k.org>
 *          Benjamin Pracht <bigben at videolan dot org>
 *          Damien Fouilleul <damienf at videolan dot org>
 *          Pierre d'Herbemont <pdherbemont at videolan dot org>
 *          Felix Paul Kühne <fkuehne at videolan dot org>
 *          David Fuhrmann <david dot fuhrmann at googlemail dot com>
 *          Rémi Denis-Courmont
 *          Juho Vähä-Herttua <juhovh at iki dot fi>
 *          Laurent Aimar <fenrir _AT_ videolan _DOT_ org>
 *
 * This program is free software; you can redistribute it and/or modify it
 * under the terms of the GNU Lesser General Public License as published by
 * the Free Software Foundation; either version 2.1 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public License
 * along with this program; if not, write to the Free Software Foundation,
 * Inc., 51 Franklin Street, Fifth Floor, Boston MA 02110-1301, USA.
 *****************************************************************************/

/*****************************************************************************
 * Preamble
 *****************************************************************************/

#import <Cocoa/Cocoa.h>
#import <OpenGL/OpenGL.h>
#import <dlfcn.h>

#ifdef HAVE_CONFIG_H
# include "config.h"
#endif

#include <vlc_common.h>
#include <vlc_atomic.h>
#include <vlc_plugin.h>
#include <vlc_vout_display.h>
#include <vlc_opengl.h>
#include <vlc_dialog.h>
#include <vlc_input.h>
#include <vlc_input_item.h>
#include <vlc_playlist.h>
#include <vlc_vout_osd.h>
#include <vlc_url.h>
#include "opengl/vout_helper.h"
#include "vr_mode.h"

/* Set by lua/vr_video.lua on the libvlc object */
#define VR_REQUEST_VAR "vr-request"
#define VR_CURRENT_VAR "vr-current"

/**
 * Forward declarations
 */
static int Open (vlc_object_t *);
static void Close (vlc_object_t *);

static picture_pool_t *Pool (vout_display_t *vd, unsigned requested_count);
static void PictureRender (vout_display_t *vd, picture_t *pic, subpicture_t *subpicture);
static void PictureDisplay (vout_display_t *vd, picture_t *pic, subpicture_t *subpicture);
static int Control (vout_display_t *vd, int query, va_list ap);

static void *OurGetProcAddress(vlc_gl_t *, const char *);

static int OpenglLock (vlc_gl_t *gl);
static void OpenglUnlock (vlc_gl_t *gl);
static void OpenglSwap (vlc_gl_t *gl);

/**
 * Module declaration
 */
vlc_module_begin ()
    /* Will be loaded even without interface module. see voutgl.m */
    set_shortname ("VR")
    set_description ("VR180/360 video output with keyboard control")
    set_category (CAT_VIDEO)
    set_subcategory (SUBCAT_VIDEO_VOUT)
    set_capability ("vout display", 310) /* caopengllayer has 300 */
    set_callbacks (Open, Close)
    add_shortcut ("vrview")
    add_integer ("vr-mode", VR_AUTO, "VR mode",
                 "Layout of the video: 0 guess, 1 off, 2 180 side by side, "
                 "3 180 side by side fisheye, 4 180 top/bottom, 5 180 mono, "
                 "6 180 mono fisheye, 7 360 mono, 8 360 top/bottom, "
                 "9 360 side by side", false)
        change_integer_range (VR_AUTO, VR_MODE_COUNT - 1)
    add_float ("vr-speed", 70.f, "VR turning speed",
               "Degrees per second while an arrow key is held", false)
        change_float_range (5.f, 360.f)
    add_glopts ()
vlc_module_end ()

/**
 * Obj-C protocol declaration that drawable-nsobject should follow
 */
@protocol VLCOpenGLVideoViewEmbedding <NSObject>
- (void)addVoutSubview:(NSView *)view;
- (void)removeVoutSubview:(NSView *)view;
@end

@interface VRVideoView : NSOpenGLView
{
    vout_display_t *vd;
    BOOL _hasPendingReshape;
    id _keyMonitor;
}
- (void)startKeys;
- (BOOL)handleKey:(NSEvent *)event;
- (void)stopKeys;
- (void)checkFile;
- (void)setVoutDisplay:(vout_display_t *)vd;
- (void)setVoutFlushing:(BOOL)flushing;
@end


enum vr_key {
    VR_KEY_LEFT, VR_KEY_RIGHT, VR_KEY_UP, VR_KEY_DOWN, VR_KEY_IN, VR_KEY_OUT,
    VR_KEY_COUNT
};

struct vout_display_sys_t
{
    VRVideoView *glView;
    id<VLCOpenGLVideoViewEmbedding> container;

    vout_window_t *embed;
    vlc_gl_t *gl;
    vout_display_opengl_t *vgl;

    picture_pool_t *pool;
    picture_t *current;
    atomic_bool has_first_frame;

    vout_display_place_t place;

    /* What the thread below and the vout thread draw; GL context lock */
    video_format_t drawn_source;
    int drawn_mode;
    bool drawn_second_eye;
    float drawn_lens;
    bool prepared;        /* the textures hold a frame that is not due yet */

    /* Everything below: view_lock */
    vlc_mutex_t view_lock;
    vlc_cond_t view_wait;
    bool view_ready;      /* lock, cond and thread exist */
    bool quit;
    vlc_thread_t thread;

    int mode;             /* never VR_AUTO */
    bool second_eye;
    float lens_degrees;
    float speed;
    char *uri;            /* written by the main thread only */

    struct vr_view { float yaw, pitch, fov; } now, want;
    vlc_viewpoint_t core; /* last viewpoint from VLC's core */
    bool keys[VR_KEY_COUNT];
    bool fast;
    mtime_t hold_from;    /* held keys turn the view from here on */
    mtime_t last_step;
    mtime_t last_draw;
    mtime_t last_frame;   /* when the vout thread drew, and how often it does */
    mtime_t frame_gap;
    mtime_t last_check;   /* vout thread only */

    /* For the debug log: how smooth it was. GL context lock */
    unsigned frames, extra_draws;
};

struct gl_sys
{
    CGLContextObj locked_ctx;
    VRVideoView *glView;
};

static void *OurGetProcAddress(vlc_gl_t *gl, const char *name)
{
    VLC_UNUSED(gl);

    return dlsym(RTLD_DEFAULT, name);
}

/*****************************************************************************
 * The view: where the viewer looks
 *****************************************************************************/
#define FOV_START 90.f
#define FOV_MIN   30.f
#define FOV_MAX  130.f

/* The layout chosen by hand, kept while VLC runs so that a loop, a seek that
 * restarts the output or a second play of the same file does not lose it. */
static vlc_mutex_t chosen_lock = VLC_STATIC_MUTEX;
static char *chosen_uri;
static int chosen_mode;

static void RememberMode(const char *uri, int mode)
{
    vlc_mutex_lock(&chosen_lock);
    free(chosen_uri);
    chosen_uri = uri ? strdup(uri) : NULL;
    chosen_mode = mode;
    vlc_mutex_unlock(&chosen_lock);
}

static int RememberedMode(const char *uri)
{
    int mode = VR_AUTO;
    vlc_mutex_lock(&chosen_lock);
    if (uri && chosen_uri && !strcmp(uri, chosen_uri))
        mode = chosen_mode;
    vlc_mutex_unlock(&chosen_lock);
    return mode;
}

/* view_lock held */
static void LimitView(vout_display_sys_t *sys)
{
    const vr_projection_t p = vr_mode_projection(sys->mode);
    struct vr_view *w = &sys->want;

    w->fov = VLC_CLIP(w->fov, FOV_MIN, FOV_MAX);
    if (p.shape == VR_SHAPE_360) {
        w->pitch = VLC_CLIP(w->pitch, -90.f, 90.f);
        /* Keep the numbers small without a visible jump */
        if (w->yaw > 360.f)  { w->yaw -= 360.f; sys->now.yaw -= 360.f; }
        if (w->yaw < -360.f) { w->yaw += 360.f; sys->now.yaw += 360.f; }
    } else {
        /* There is nothing behind the viewer: stop while the edge of the
         * half sphere is still on the screen. */
        const float limit = 90.f - w->fov / 4;
        w->pitch = VLC_CLIP(w->pitch, -limit, limit);
        w->yaw = VLC_CLIP(w->yaw, -limit, limit);
    }
}

/* view_lock held. Moves the view up to now; true while it still moves. */
static bool StepView(vout_display_sys_t *sys)
{
    const mtime_t date = mdate();
    float dt = (date - sys->last_step) / (float)CLOCK_FREQ;
    sys->last_step = date;
    dt = VLC_CLIP(dt, 0.f, .1f);

    bool held = false;
    for (int i = 0; i < VR_KEY_COUNT; i++)
        held |= sys->keys[i];

    if (held && date >= sys->hold_from) {
        /* Slower when zoomed in, so that it looks the same on the screen */
        const float turn = sys->speed * (sys->fast ? 2.5f : 1.f) * dt
                         * sys->want.fov / FOV_START;
        sys->want.yaw   += turn * (sys->keys[VR_KEY_RIGHT] - sys->keys[VR_KEY_LEFT]);
        sys->want.pitch += turn * (sys->keys[VR_KEY_DOWN] - sys->keys[VR_KEY_UP]);
        sys->want.fov   += 50.f * dt * (sys->keys[VR_KEY_OUT] - sys->keys[VR_KEY_IN]);
    }
    LimitView(sys);

    const float part = 1.f - expf(-dt / .07f);
    sys->now.yaw   += (sys->want.yaw - sys->now.yaw) * part;
    sys->now.pitch += (sys->want.pitch - sys->now.pitch) * part;
    sys->now.fov   += (sys->want.fov - sys->now.fov) * part;

    const float left = fabsf(sys->want.yaw - sys->now.yaw)
                     + fabsf(sys->want.pitch - sys->now.pitch)
                     + fabsf(sys->want.fov - sys->now.fov);
    if (left < .02f)
        sys->now = sys->want;
    return held || left >= .02f;
}

/* view_lock held */
static void WakeView(vout_display_sys_t *sys)
{
    vlc_cond_signal(&sys->view_wait);
}

/* view_lock held */
static void ResetView(vout_display_sys_t *sys, bool at_once)
{
    /* The short way round */
    sys->now.yaw = remainderf(sys->now.yaw, 360.f);
    sys->want = (struct vr_view){ 0.f, 0.f, FOV_START };
    if (at_once)
        sys->now = sys->want;
    WakeView(sys);
}

static void SetMode(vout_display_t *vd, int mode)
{
    vout_display_sys_t *sys = vd->sys;

    vlc_mutex_lock(&sys->view_lock);
    const bool was_flat = sys->mode == VR_OFF;
    RememberMode(sys->uri, mode);
    sys->mode = mode;
    memset(sys->keys, 0, sizeof(sys->keys));
    if (was_flat)
        ResetView(sys, true);
    LimitView(sys);
    WakeView(sys);
    vlc_mutex_unlock(&sys->view_lock);

    var_SetInteger(vd->obj.libvlc, VR_CURRENT_VAR, mode);
    vout_OSDMessage((vout_thread_t *)vd->obj.parent, VOUT_SPU_CHANNEL_OSD,
                    "VR: %s", vr_mode_name(mode));
}

/* lua/vr_video.lua asks for a layout */
static int ModeRequested(vlc_object_t *obj, const char *name, vlc_value_t old,
                         vlc_value_t val, void *data)
{
    VLC_UNUSED(obj); VLC_UNUSED(name); VLC_UNUSED(old);
    if (val.i_int > VR_AUTO && val.i_int < VR_MODE_COUNT)
        SetMode(data, val.i_int);
    return VLC_SUCCESS;
}

/* GL context locked. Brings shape and camera up to date and says what part of
 * the window to draw on. */
static void ApplyView(vout_display_t *vd)
{
    vout_display_sys_t *sys = vd->sys;

    vlc_mutex_lock(&sys->view_lock);
    StepView(sys);
    const struct vr_view view = sys->now;
    const int mode = sys->mode;
    const bool second_eye = sys->second_eye;
    vr_projection_t shape = vr_mode_projection(mode);
    shape.second_eye = second_eye;
    shape.lens_degrees = sys->lens_degrees;
    sys->last_draw = mdate();
    vlc_mutex_unlock(&sys->view_lock);

    if (mode != sys->drawn_mode || second_eye != sys->drawn_second_eye
     || shape.lens_degrees != sys->drawn_lens) {
        vout_display_opengl_SetVR(sys->vgl, &shape);
        sys->drawn_mode = mode;
        sys->drawn_second_eye = second_eye;
        sys->drawn_lens = shape.lens_degrees;
    }
    vout_display_opengl_SetViewpoint(sys->vgl, &(vlc_viewpoint_t) {
        .yaw = view.yaw, .pitch = view.pitch, .roll = 0.f, .fov = view.fov });
}

static bool IsFlat(vout_display_sys_t *sys)
{
    vlc_mutex_lock(&sys->view_lock);
    const bool flat = sys->mode == VR_OFF;
    vlc_mutex_unlock(&sys->view_lock);
    return flat;
}

/* Where the video goes: a flat one keeps its shape, VR fills the window. */
static void PlaceVideo(vout_display_t *vd, vout_display_place_t *place,
                       vout_display_place_t *flat_place, const vout_display_cfg_t *cfg)
{
    video_format_t source = vd->source;
    source.projection_mode = PROJECTION_MODE_RECTANGULAR;
    vout_display_PlacePicture(flat_place, &source, cfg, false);
    *place = *flat_place;
    if (!IsFlat(vd->sys) && cfg->display.width > 0 && cfg->display.height > 0) {
        place->x = place->y = 0;
        place->width = cfg->display.width;
        place->height = cfg->display.height;
    }
}

/* GL context locked */
static void UsePlace(vout_display_sys_t *sys, const vout_display_place_t *place,
                     const vout_display_place_t *flat_place, unsigned height)
{
    if (place->width == 0 || place->height == 0)
        return;
    vout_display_opengl_SetWindowAspectRatio(sys->vgl, (float)place->width / place->height);
    // x / y are top left corner, but we need the lower left one
    vout_display_opengl_Viewport(sys->vgl, place->x,
                                 (int)height - (int)(place->y + place->height),
                                 place->width, place->height);
    vout_display_opengl_SubViewport(sys->vgl, flat_place->x,
                                    (int)height - (int)(flat_place->y + flat_place->height),
                                    flat_place->width, flat_place->height);
}

/* Draws between two video frames, and while paused, as long as the view moves.
 * Without it the view would only move as often as the video has frames. */
static void *ViewThread(void *data)
{
    vout_display_t *vd = data;
    vout_display_sys_t *sys = vd->sys;

    vlc_mutex_lock(&sys->view_lock);
    while (!sys->quit) {
        bool moving = sys->now.yaw != sys->want.yaw
                   || sys->now.pitch != sys->want.pitch
                   || sys->now.fov != sys->want.fov;
        for (int i = 0; i < VR_KEY_COUNT; i++)
            moving |= sys->keys[i];

        if (!moving || sys->mode == VR_OFF) {
            vlc_cond_wait(&sys->view_wait, &sys->view_lock);
            sys->last_step = mdate();
            continue;
        }
        const mtime_t next = sys->last_draw + CLOCK_FREQ / 75;
        if (mdate() < next) {
            vlc_cond_timedwait(&sys->view_wait, &sys->view_lock, next);
            continue;
        }
        /* A draw can take until the next screen refresh. Leave the last moment
         * before a video frame to that frame, or it comes too late. */
        const mtime_t due = sys->last_frame + sys->frame_gap;
        const mtime_t date = mdate();
        if (date > due - CLOCK_FREQ / 80 && date < due + CLOCK_FREQ / 200) {
            vlc_cond_timedwait(&sys->view_wait, &sys->view_lock, due + CLOCK_FREQ / 200);
            continue;
        }
        vlc_mutex_unlock(&sys->view_lock);

        @autoreleasepool {
            if (vlc_gl_MakeCurrent(sys->gl) == VLC_SUCCESS) {
                if (sys->has_first_frame && !sys->prepared) {
                    ApplyView(vd);
                    vout_display_opengl_Display(sys->vgl, &sys->drawn_source);
                    sys->extra_draws++;
                }
                vlc_gl_ReleaseCurrent(sys->gl);
            }
        }

        vlc_mutex_lock(&sys->view_lock);
        /* Skipped: the vout thread draws in a moment */
        if (sys->last_draw < next)
            sys->last_draw = next;
    }
    vlc_mutex_unlock(&sys->view_lock);
    return NULL;
}

/* Finds the file that is playing. The vout belongs to the playlist, or to the
 * input when a program uses libvlc. */
static void GetFile(vlc_object_t *from, char **uri, char **name)
{
    input_thread_t *input = NULL;
    *uri = *name = NULL;

    for (vlc_object_t *obj = from; obj && !input; obj = obj->obj.parent) {
        if (!strcmp(obj->obj.object_type, "input"))
            input = vlc_object_hold((input_thread_t *)obj);
        else if (!strcmp(obj->obj.object_type, "playlist")) {
            input = playlist_CurrentInput((playlist_t *)obj);
            break;
        }
    }
    if (!input)
        return;

    input_item_t *item = input_GetItem(input);
    *uri = input_item_GetURI(item);
    char *title = input_item_GetName(item);
    char *file = *uri ? strdup(*uri) : NULL;
    if (file)
        vlc_uri_decode(file);
    /* The last part of the path only: a folder "VR" says nothing certain */
    const char *last = file ? strrchr(file, '/') : NULL;
    if (asprintf(name, "%s %s", last ? last + 1 : file ? file : "", title ? title : "") < 0)
        *name = NULL;
    free(file);
    free(title);
    vlc_object_release(input);
}

static int ChooseMode(vout_display_t *vd, const char *uri, const char *name, float *lens)
{
    const video_format_t *fmt = &vd->source;
    const bool swapped = ORIENT_IS_SWAP(fmt->orientation);
    unsigned width = fmt->i_visible_width, height = fmt->i_visible_height;
    if (fmt->i_sar_num && fmt->i_sar_den)
        width = (uint64_t)width * fmt->i_sar_num / fmt->i_sar_den;

    const vr_source_t src = {
        .name = name,
        .width = swapped ? height : width,
        .height = swapped ? width : height,
        .tagged_sphere = fmt->projection_mode == PROJECTION_MODE_EQUIRECTANGULAR,
        .tagged_layout = fmt->multiview_mode == MULTIVIEW_STEREO_SBS ? VR_LAYOUT_SBS
                       : fmt->multiview_mode == MULTIVIEW_STEREO_TB ? VR_LAYOUT_TB
                       : VR_LAYOUT_MONO,
    };
    const int guess = vr_detect(&src, lens);

    int mode = RememberedMode(uri);
    if (mode == VR_AUTO)
        mode = var_InheritInteger(vd, "vr-mode");
    return mode > VR_AUTO && mode < VR_MODE_COUNT ? mode : guess;
}

static int Open (vlc_object_t *this)
{
    vout_display_t *vd = (vout_display_t *)this;

    /* VLC shows cube maps itself */
    if (vd->source.projection_mode == PROJECTION_MODE_CUBEMAP_LAYOUT_STANDARD)
        return VLC_EGENERIC;

    char *uri, *name;
    float lens;
    GetFile(vd->obj.parent, &uri, &name);
    const int mode = ChooseMode(vd, uri, name, &lens);
    free(name);

    /* VLC's own output has HDR tone mapping, this one has not */
    if (mode == VR_OFF && (vd->source.transfer == TRANSFER_FUNC_SMPTE_ST2084
                        || vd->source.transfer == TRANSFER_FUNC_HLG)) {
        free(uri);
        return VLC_EGENERIC;
    }

    vout_display_sys_t *sys = calloc (1, sizeof(*sys));

    if (!sys) {
        free(uri);
        return VLC_ENOMEM;
    }

    vlc_mutex_init(&sys->view_lock);
    vlc_cond_init(&sys->view_wait);
    sys->uri = uri;
    sys->mode = mode;
    sys->lens_degrees = lens;
    sys->speed = var_InheritFloat(vd, "vr-speed");
    sys->now = sys->want = (struct vr_view){ 0.f, 0.f, FOV_START };
    sys->core = vd->cfg->viewpoint;
    sys->last_step = mdate();
    sys->drawn_mode = VR_AUTO; /* none yet */

    @autoreleasepool {
        if (!CGDisplayUsesOpenGLAcceleration (kCGDirectMainDisplay))
            msg_Err (this, "no OpenGL hardware acceleration found. this can lead to slow output and unexpected results");

        vd->sys = sys;
        sys->pool = NULL;
        sys->embed = NULL;
        sys->vgl = NULL;
        sys->gl = NULL;

        var_Create(vd->obj.parent, "macosx-glcontext", VLC_VAR_ADDRESS);

        /* Get the drawable object */
        id container = var_CreateGetAddress (vd, "drawable-nsobject");
        if (container)
            vout_display_DeleteWindow (vd, NULL);
        else {
            sys->embed = vout_display_NewWindow (vd, VOUT_WINDOW_TYPE_NSOBJECT);
            if (sys->embed)
                container = sys->embed->handle.nsobject;

            if (!container) {
                msg_Err(vd, "No drawable-nsobject nor vout_window_t found, passing over.");
                goto error;
            }
        }

        /* This will be released in Close(), on
         * main thread, after we are done using it. */
        sys->container = [container retain];

        /* Get our main view*/
        [VRVideoView performSelectorOnMainThread:@selector(getNewView:)
                                             withObject:[NSValue valueWithPointer:&sys->glView]
                                          waitUntilDone:YES];
        if (!sys->glView) {
            msg_Err(vd, "Initialization of open gl view failed");
            goto error;
        }

        [sys->glView setVoutDisplay:vd];

        /* We don't wait, that means that we'll have to be careful about releasing
         * container.
         * That's why we'll release on main thread in Close(). */
        if ([(id)container respondsToSelector:@selector(addVoutSubview:)])
            [(id)container performSelectorOnMainThread:@selector(addVoutSubview:)
                                            withObject:sys->glView
                                         waitUntilDone:NO];
        else if ([container isKindOfClass:[NSView class]]) {
            NSView *parentView = container;
            [parentView performSelectorOnMainThread:@selector(addSubview:)
                                         withObject:sys->glView
                                      waitUntilDone:NO];
            [sys->glView performSelectorOnMainThread:@selector(setFrameToBoundsOfView:)
                                          withObject:[NSValue valueWithPointer:parentView]
                                       waitUntilDone:NO];
        } else {
            msg_Err(vd, "Invalid drawable-nsobject object. drawable-nsobject must either be an NSView or comply to the @protocol VLCOpenGLVideoViewEmbedding.");
            goto error;
        }

        /* Initialize common OpenGL video display */
        sys->gl = vlc_object_create(this, sizeof(*sys->gl));

        if( unlikely( !sys->gl ) )
            goto error;

        struct gl_sys *glsys = sys->gl->sys = malloc(sizeof(struct gl_sys));
        if( unlikely( !sys->gl->sys ) )
        {
            vlc_object_release(sys->gl);
            sys->gl = NULL;
            goto error;
        }
        glsys->locked_ctx = NULL;
        glsys->glView = sys->glView;
        sys->gl->makeCurrent = OpenglLock;
        sys->gl->releaseCurrent = OpenglUnlock;
        sys->gl->swap = OpenglSwap;
        sys->gl->getProcAddress = OurGetProcAddress;

        var_SetAddress(vd->obj.parent, "macosx-glcontext",
                       [[sys->glView openGLContext] CGLContextObj]);

        const vlc_fourcc_t *subpicture_chromas;

        if (vlc_gl_MakeCurrent(sys->gl) != VLC_SUCCESS)
        {
            msg_Err(vd, "Can't attach gl context");
            goto error;
        }
        sys->vgl = vout_display_opengl_New (&vd->fmt, &subpicture_chromas, sys->gl,
                                            &vd->cfg->viewpoint);
        vlc_gl_ReleaseCurrent(sys->gl);
        if (!sys->vgl) {
            msg_Err(vd, "Error while initializing opengl display.");
            goto error;
        }

        /* */
        vout_display_info_t info = vd->info;
        info.has_pictures_invalid = false;
        info.subpicture_chromas = subpicture_chromas;

        /* Setup vout_display_t once everything is fine */
        vd->info = info;

        vd->pool = Pool;
        vd->prepare = PictureRender;
        vd->display = PictureDisplay;
        vd->control = Control;

        if (vlc_clone(&sys->thread, ViewThread, vd, VLC_THREAD_PRIORITY_OUTPUT))
            goto error;
        sys->view_ready = true;

        var_Create(vd->obj.libvlc, VR_CURRENT_VAR, VLC_VAR_INTEGER);
        var_SetInteger(vd->obj.libvlc, VR_CURRENT_VAR, mode);
        var_Create(vd->obj.libvlc, VR_REQUEST_VAR, VLC_VAR_INTEGER);
        var_AddCallback(vd->obj.libvlc, VR_REQUEST_VAR, ModeRequested, vd);
        [sys->glView performSelectorOnMainThread:@selector(startKeys)
                                      withObject:nil
                                   waitUntilDone:NO];
        msg_Info(vd, "VR mode: %s", vr_mode_name(mode));

        /* */
        vout_display_SendEventDisplaySize (vd, vd->fmt.i_visible_width, vd->fmt.i_visible_height);

        return VLC_SUCCESS;

    error:
        Close(this);
        return VLC_EGENERIC;
    }
}

void Close (vlc_object_t *this)
{
    vout_display_t *vd = (vout_display_t *)this;
    vout_display_sys_t *sys = vd->sys;

    @autoreleasepool {
        /* No key or menu reaches us after this */
        if (sys->view_ready) {
            var_DelCallback(vd->obj.libvlc, VR_REQUEST_VAR, ModeRequested, vd);
            var_Destroy(vd->obj.libvlc, VR_REQUEST_VAR);
            var_SetInteger(vd->obj.libvlc, VR_CURRENT_VAR, VR_AUTO);
            var_Destroy(vd->obj.libvlc, VR_CURRENT_VAR);
        }
        [sys->glView setVoutDisplay:nil];
        [sys->glView performSelectorOnMainThread:@selector(stopKeys)
                                      withObject:nil
                                   waitUntilDone:NO];
        if (sys->view_ready) {
            vlc_mutex_lock(&sys->view_lock);
            sys->quit = true;
            WakeView(sys);
            vlc_mutex_unlock(&sys->view_lock);
            vlc_join(sys->thread, NULL);
            msg_Dbg(vd, "%u frames, %u draws in between", sys->frames, sys->extra_draws);
        }

        var_Destroy (vd, "drawable-nsobject");
        if ([(id)sys->container respondsToSelector:@selector(removeVoutSubview:)])
        /* This will retain sys->glView */
            [(id)sys->container performSelectorOnMainThread:@selector(removeVoutSubview:)
                                                 withObject:sys->glView
                                              waitUntilDone:NO];

        /* release on main thread as explained in Open() */
        [(id)sys->container performSelectorOnMainThread:@selector(release)
                                             withObject:nil
                                          waitUntilDone:NO];
        [sys->glView performSelectorOnMainThread:@selector(removeFromSuperview)
                                      withObject:nil
                                   waitUntilDone:NO];

        var_Destroy(vd->obj.parent, "macosx-glcontext");
        if (sys->vgl != NULL && vlc_gl_MakeCurrent(sys->gl) == VLC_SUCCESS)
        {
            vout_display_opengl_Delete (sys->vgl);
            vlc_gl_ReleaseCurrent(sys->gl);
        }

        if (sys->gl != NULL)
        {
            assert(((struct gl_sys *)sys->gl->sys)->locked_ctx == NULL);
            free(sys->gl->sys);
            vlc_object_release(sys->gl);
        }

        [sys->glView release];

        if (sys->embed)
            vout_display_DeleteWindow (vd, sys->embed);
        vlc_cond_destroy(&sys->view_wait);
        vlc_mutex_destroy(&sys->view_lock);
        free(sys->uri);
        free (sys);
    }
}

/*****************************************************************************
 * vout display callbacks
 *****************************************************************************/

static picture_pool_t *Pool (vout_display_t *vd, unsigned requested_count)
{
    vout_display_sys_t *sys = vd->sys;

    if (!sys->pool && vlc_gl_MakeCurrent(sys->gl) == VLC_SUCCESS)
    {
        sys->pool = vout_display_opengl_GetPool (sys->vgl, requested_count);
        vlc_gl_ReleaseCurrent(sys->gl);
    }
    return sys->pool;
}

static void PictureRender (vout_display_t *vd, picture_t *pic, subpicture_t *subpicture)
{

    vout_display_sys_t *sys = vd->sys;

    if (vlc_gl_MakeCurrent(sys->gl) == VLC_SUCCESS)
    {
        vout_display_opengl_Prepare (sys->vgl, pic, subpicture);
        sys->prepared = true;
        vlc_gl_ReleaseCurrent(sys->gl);
    }
}

static void PictureDisplay (vout_display_t *vd, picture_t *pic, subpicture_t *subpicture)
{
    vout_display_sys_t *sys = vd->sys;
    [sys->glView setVoutFlushing:YES];
    if (vlc_gl_MakeCurrent(sys->gl) == VLC_SUCCESS)
    {
        vout_display_place_t place, flat_place;
        PlaceVideo(vd, &place, &flat_place, vd->cfg);
        UsePlace(sys, &place, &flat_place, vd->cfg->display.height);
        ApplyView(vd);
        sys->drawn_source = vd->source;
        sys->drawn_source.p_palette = NULL;
        vout_display_opengl_Display (sys->vgl, &sys->drawn_source);
        sys->has_first_frame = true;
        sys->prepared = false;
        sys->frames++;

        vlc_mutex_lock(&sys->view_lock);
        const mtime_t date = mdate();
        sys->frame_gap = VLC_CLIP(date - sys->last_frame, 0, CLOCK_FREQ / 10);
        sys->last_frame = date;
        vlc_mutex_unlock(&sys->view_lock);
        vlc_gl_ReleaseCurrent(sys->gl);
    }
    [sys->glView setVoutFlushing:NO];
    picture_Release (pic);

    /* VLC keeps this output when the next file has the same format */
    if (mdate() - sys->last_check > CLOCK_FREQ / 2) {
        sys->last_check = mdate();
        [sys->glView performSelectorOnMainThread:@selector(checkFile)
                                      withObject:nil
                                   waitUntilDone:NO];
    }

    if (subpicture)
        subpicture_Delete(subpicture);
}

static int Control (vout_display_t *vd, int query, va_list ap)
{
    vout_display_sys_t *sys = vd->sys;

    if (!vd->sys)
        return VLC_EGENERIC;

    @autoreleasepool {
        switch (query)
        {
            case VOUT_DISPLAY_CHANGE_DISPLAY_FILLED:
            case VOUT_DISPLAY_CHANGE_ZOOM:
            case VOUT_DISPLAY_CHANGE_SOURCE_ASPECT:
            case VOUT_DISPLAY_CHANGE_SOURCE_CROP:
            case VOUT_DISPLAY_CHANGE_DISPLAY_SIZE:
            {
                const vout_display_cfg_t *cfg;

                if (query == VOUT_DISPLAY_CHANGE_SOURCE_ASPECT || query == VOUT_DISPLAY_CHANGE_SOURCE_CROP) {
                    cfg = vd->cfg;
                } else {
                    cfg = (const vout_display_cfg_t*)va_arg (ap, const vout_display_cfg_t *);
                }

                /* we always use our current frame here, because we have some size constraints
                 in the ui vout provider */
                vout_display_cfg_t cfg_tmp = *cfg;

                /* Reverse vertical alignment as the GL tex are Y inverted */
                if (cfg_tmp.align.vertical == VOUT_DISPLAY_ALIGN_TOP)
                    cfg_tmp.align.vertical = VOUT_DISPLAY_ALIGN_BOTTOM;
                else if (cfg_tmp.align.vertical == VOUT_DISPLAY_ALIGN_BOTTOM)
                    cfg_tmp.align.vertical = VOUT_DISPLAY_ALIGN_TOP;

                vout_display_place_t place, flat_place;
                PlaceVideo(vd, &place, &flat_place, &cfg_tmp);
                @synchronized (sys->glView) {
                    sys->place = place;
                }

                if (vlc_gl_MakeCurrent (sys->gl) != VLC_SUCCESS)
                    return VLC_EGENERIC;
                /* For resize, we call glViewport in reshape and not here.
                 This has the positive side effect that we avoid erratic sizing as we animate every resize. */
                if (query != VOUT_DISPLAY_CHANGE_DISPLAY_SIZE)
                    UsePlace(sys, &place, &flat_place, cfg_tmp.display.height);
                vlc_gl_ReleaseCurrent (sys->gl);

                return VLC_SUCCESS;
            }

            case VOUT_DISPLAY_CHANGE_VIEWPOINT:
            {
                /* From a mouse drag in a tagged 360 video, a remote control or
                 * a program: turn by as much as it changed. */
                const vlc_viewpoint_t vp = va_arg (ap, const vout_display_cfg_t* )->viewpoint;
                vlc_mutex_lock(&sys->view_lock);
                sys->want.yaw   += remainderf(vp.yaw - sys->core.yaw, 360.f);
                sys->want.pitch += remainderf(vp.pitch - sys->core.pitch, 360.f);
                sys->want.fov   += vp.fov - sys->core.fov;
                sys->core = vp;
                LimitView(sys);
                WakeView(sys);
                vlc_mutex_unlock(&sys->view_lock);
                return VLC_SUCCESS;
            }

            case VOUT_DISPLAY_RESET_PICTURES:
                vlc_assert_unreachable ();
            default:
                msg_Err (vd, "Unknown request in Mac OS X vout display");
                return VLC_EGENERIC;
        }
    }
}

/*****************************************************************************
 * vout opengl callbacks
 *****************************************************************************/
static int OpenglLock (vlc_gl_t *gl)
{
    struct gl_sys *sys = gl->sys;
    if (![sys->glView respondsToSelector:@selector(openGLContext)])
        return 1;

    NSOpenGLContext *context = [sys->glView openGLContext];
    CGLContextObj cglcntx = [context CGLContextObj];

    CGLError err = CGLLockContext (cglcntx);
    if (kCGLNoError == err) {
        sys->locked_ctx = cglcntx;
        [context makeCurrentContext];
        return 0;
    }
    return 1;
}

static void OpenglUnlock (vlc_gl_t *gl)
{
    struct gl_sys *sys = gl->sys;
    /* Another thread may take the context as soon as it is unlocked */
    CGLContextObj ctx = sys->locked_ctx;
    sys->locked_ctx = NULL;
    CGLUnlockContext (ctx);
}

static void OpenglSwap (vlc_gl_t *gl)
{
    struct gl_sys *sys = gl->sys;
    [[sys->glView openGLContext] flushBuffer];
}

/*****************************************************************************
 * Our NSView object
 *****************************************************************************/
@implementation VRVideoView

#define VLCAssertMainThread() assert([[NSThread currentThread] isMainThread])


+ (void)getNewView:(NSValue *)value
{
    id *ret = [value pointerValue];
    *ret = [[self alloc] init];
}

/**
 * Gets called by the Open() method.
 */
- (id)init
{
    VLCAssertMainThread();

    /* Warning - this may be called on non main thread */

    NSOpenGLPixelFormatAttribute attribs[] =
    {
        NSOpenGLPFADoubleBuffer,
        NSOpenGLPFAAccelerated,
        NSOpenGLPFANoRecovery,
        NSOpenGLPFAColorSize, 24,
        NSOpenGLPFAAlphaSize, 8,
        NSOpenGLPFADepthSize, 24,
        NSOpenGLPFAWindow,
        NSOpenGLPFAAllowOfflineRenderers,
        0
    };

    NSOpenGLPixelFormat *fmt = [[NSOpenGLPixelFormat alloc] initWithAttributes:attribs];

    if (!fmt)
        return nil;

    self = [super initWithFrame:NSMakeRect(0,0,10,10) pixelFormat:fmt];
    [fmt release];

    if (!self)
        return nil;

    /* enable HiDPI support */
    [self setWantsBestResolutionOpenGLSurface:YES];

    /* request our screen's HDR mode (introduced in OS X 10.11) */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wpartial-availability"
    if ([self respondsToSelector:@selector(setWantsExtendedDynamicRangeOpenGLSurface:)]) {
        [self setWantsExtendedDynamicRangeOpenGLSurface:YES];
    }
#pragma clang diagnostic pop

    /* Swap buffers only during the vertical retrace of the monitor.
     http://developer.apple.com/documentation/GraphicsImaging/
     Conceptual/OpenGL/chap5/chapter_5_section_44.html */
    GLint params[] = { 1 };
    CGLSetParameter ([[self openGLContext] CGLContextObj], kCGLCPSwapInterval, params);

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(screenChanged:)
                                                 name:NSApplicationDidChangeScreenParametersNotification
                                               object:nil];

    [self setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    return self;
}

- (void)screenChanged:(NSNotification *)notification
{
    VLC_UNUSED(notification);
    [self reshape];
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}

/**
 * Gets called by the Open() method.
 */
- (void)setFrameToBoundsOfView:(NSValue *)value
{
    NSView *parentView = [value pointerValue];
    [self setFrame:[parentView bounds]];
}

/**
 * Gets called by the Close and Open methods.
 * (Non main thread).
 */
- (void)setVoutDisplay:(vout_display_t *)aVd
{
    @synchronized(self) {
        vd = aVd;
    }
}

/**
 * Gets called when the vout will acquire the lock and flush.
 * (Non main thread).
 */
- (void)setVoutFlushing:(BOOL)flushing
{
    if (!flushing)
        return;
    @synchronized(self) {
        _hasPendingReshape = NO;
    }
}

/**
 * Can -drawRect skip rendering?.
 */
- (BOOL)canSkipRendering
{
    VLCAssertMainThread();

    @synchronized(self) {
        BOOL hasFirstFrame = vd && vd->sys->has_first_frame;
        return !_hasPendingReshape && hasFirstFrame;
    }
}


/**
 * Local method that locks the gl context.
 */
- (BOOL)lockgl
{
    VLCAssertMainThread();
    NSOpenGLContext *context = [self openGLContext];
    CGLError err = CGLLockContext ([context CGLContextObj]);
    if (err == kCGLNoError)
        [context makeCurrentContext];
    return err == kCGLNoError;
}

/**
 * Local method that unlocks the gl context.
 */
- (void)unlockgl
{
    VLCAssertMainThread();
    CGLUnlockContext ([[self openGLContext] CGLContextObj]);
}

/**
 * Local method that force a rendering of a frame.
 * This will get called if Cocoa forces us to redraw (via -drawRect).
 */
- (void)render
{
    VLCAssertMainThread();

    // We may have taken some times to take the opengl Lock.
    // Check here to see if we can just skip the frame as well.
    if ([self canSkipRendering])
        return;

    @synchronized(self) { // vd can be accessed from multiple threads
        if (vd && vd->sys->has_first_frame) {
            ApplyView(vd);
            vout_display_opengl_Display (vd->sys->vgl, &vd->sys->drawn_source);
        } else
            glClear (GL_COLOR_BUFFER_BIT);
    }
}

/**
 * Method called by Cocoa when the view is resized.
 */
- (void)reshape
{
    VLCAssertMainThread();

    /* on HiDPI displays, the point bounds don't equal the actual pixel based bounds */
    NSRect bounds = [self convertRectToBacking:[self bounds]];
    vout_display_place_t place = { 0 }, flat_place = { 0 };
    BOOL ready = NO;

    @synchronized(self) {
        if (vd) {
            vout_display_cfg_t cfg_tmp = *(vd->cfg);
            cfg_tmp.display.width  = bounds.size.width;
            cfg_tmp.display.height = bounds.size.height;

            PlaceVideo(vd, &place, &flat_place, &cfg_tmp);
            vd->sys->place = place;
            ready = YES;
            vout_display_SendEventDisplaySize (vd, bounds.size.width, bounds.size.height);
        }
    }

    if ([self lockgl]) {
        @synchronized(self) {
            if (ready && vd && vd->sys->vgl)
                UsePlace(vd->sys, &place, &flat_place, bounds.size.height);

            // This may be cleared before -drawRect is being called,
            // in this case we'll skip the rendering.
            // This will save us for rendering two frames (or more) for nothing
            // (one by the vout, one (or more) by drawRect)
            _hasPendingReshape = YES;
        }

        [self unlockgl];

        [super reshape];
    }
}

/**
 * Method called by Cocoa when the view is resized or the location has changed.
 * We just need to make sure we are locking here.
 */
- (void)update
{
    VLCAssertMainThread();
    BOOL success = [self lockgl];
    if (!success)
        return;

    [super update];

    [self unlockgl];
}

/**
 * Method called by Cocoa to force redraw.
 */
- (void)drawRect:(NSRect) rect
{
    VLCAssertMainThread();

    if ([self canSkipRendering])
        return;

    BOOL success = [self lockgl];
    if (!success)
        return;

    [self render];

    [self unlockgl];
}

- (void)renewGState
{
    // Comment take from Apple GLEssentials sample code:
    // https://developer.apple.com/library/content/samplecode/GLEssentials
    //
    // OpenGL rendering is not synchronous with other rendering on the OSX.
    // Therefore, call disableScreenUpdatesUntilFlush so the window server
    // doesn't render non-OpenGL content in the window asynchronously from
    // OpenGL content, which could cause flickering.  (non-OpenGL content
    // includes the title bar and drawing done by the app with other APIs)

    // In macOS 10.13 and later, window updates are automatically batched
    // together and this no longer needs to be called (effectively a no-op)
    [[self window] disableScreenUpdatesUntilFlush];

    [super renewGState];
}

- (BOOL)isOpaque
{
    return YES;
}

#pragma mark -
#pragma mark Keyboard

/* A monitor sees the keys before VLC's menus and hotkeys do. It is also the
 * only way to learn that a key was released. */
- (void)startKeys
{
    VLCAssertMainThread();
    if (_keyMonitor)
        return;

    __block VRVideoView *view = self; /* not retained */
    _keyMonitor = [[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskKeyUp
                                                        handler:^NSEvent *(NSEvent *event) {
        return [view handleKey:event] ? nil : event;
    }] retain];

    /* Nobody tells us about a release that happens in another window */
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(releaseKeys:)
                   name:NSApplicationDidResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(releaseKeys:)
                   name:NSWindowDidResignKeyNotification object:nil];
}

- (void)stopKeys
{
    VLCAssertMainThread();
    if (_keyMonitor) {
        [NSEvent removeMonitor:_keyMonitor];
        [_keyMonitor release];
        _keyMonitor = nil;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)releaseKeys:(NSNotification *)notification
{
    VLC_UNUSED(notification);
    @synchronized (self) {
        if (!vd)
            return;
        vlc_mutex_lock(&vd->sys->view_lock);
        memset(vd->sys->keys, 0, sizeof(vd->sys->keys));
        vlc_mutex_unlock(&vd->sys->view_lock);
    }
}

/* Returns YES when the key was for the VR view and VLC must not see it. */
- (BOOL)handleKey:(NSEvent *)event
{
    NSString *characters = [event charactersIgnoringModifiers];
    if ([characters length] == 0)
        return NO;
    const unichar key = [[characters lowercaseString] characterAtIndex:0];
    const BOOL down = [event type] == NSEventTypeKeyDown;
    const NSEventModifierFlags flags = [event modifierFlags];
    const BOOL shift = (flags & NSEventModifierFlagShift) != 0;

    int held = -1;
    switch (key) {
        case NSLeftArrowFunctionKey:  held = VR_KEY_LEFT;  break;
        case NSRightArrowFunctionKey: held = VR_KEY_RIGHT; break;
        case NSUpArrowFunctionKey:    held = VR_KEY_UP;    break;
        case NSDownArrowFunctionKey:  held = VR_KEY_DOWN;  break;
        case NSPageUpFunctionKey: case '+': case '=':   held = VR_KEY_IN;  break;
        case NSPageDownFunctionKey: case '-': case '_': held = VR_KEY_OUT; break;
    }

    @synchronized (self) {
        if (!vd)
            return NO;
        vout_display_sys_t *sys = vd->sys;

        if (!down) {
            /* Always let go, whatever has the focus by now */
            if (held >= 0) {
                vlc_mutex_lock(&sys->view_lock);
                sys->keys[held] = false;
                vlc_mutex_unlock(&sys->view_lock);
            }
            return NO;
        }

        NSWindow *window = [self window];
        if (!window || [event window] != window || [self isHiddenOrHasHiddenAncestor]
         || [[window firstResponder] isKindOfClass:[NSText class]])
            return NO;
        /* Command, Option and Control combinations stay VLC's: seek, volume... */
        if (flags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl))
            return NO;

        vlc_mutex_lock(&sys->view_lock);
        const int mode = sys->mode;
        vlc_mutex_unlock(&sys->view_lock);

        if (key == 'v') {
            if (![event isARepeat]) {
                int next = mode + (shift ? -1 : 1);
                if (next >= VR_MODE_COUNT)
                    next = VR_OFF;
                else if (next < VR_OFF)
                    next = VR_MODE_COUNT - 1;
                SetMode(vd, next);
            }
            return YES;
        }
        if (mode == VR_OFF)
            return NO;

        if (held >= 0) {
            vlc_mutex_lock(&sys->view_lock);
            sys->fast = shift;
            if (!sys->keys[held]) {
                /* A tap is one small step; holding it turns steadily */
                const float step = 6.f * sys->want.fov / FOV_START * (shift ? 2.5f : 1.f);
                sys->keys[held] = true;
                sys->hold_from = mdate() + CLOCK_FREQ * 15 / 100;
                switch (held) {
                    case VR_KEY_LEFT:  sys->want.yaw -= step;   break;
                    case VR_KEY_RIGHT: sys->want.yaw += step;   break;
                    case VR_KEY_UP:    sys->want.pitch -= step; break;
                    case VR_KEY_DOWN:  sys->want.pitch += step; break;
                    case VR_KEY_IN:    sys->want.fov -= 5.f;    break;
                    case VR_KEY_OUT:   sys->want.fov += 5.f;    break;
                }
                LimitView(sys);
                WakeView(sys);
            }
            vlc_mutex_unlock(&sys->view_lock);
            return YES;
        }

        if (key == '0' || key == NSHomeFunctionKey) {
            vlc_mutex_lock(&sys->view_lock);
            ResetView(sys, false);
            vlc_mutex_unlock(&sys->view_lock);
            return YES;
        }
        if (key == 'b' && ![event isARepeat]
         && vr_mode_projection(mode).layout != VR_LAYOUT_MONO) {
            vlc_mutex_lock(&sys->view_lock);
            const bool second = sys->second_eye = !sys->second_eye;
            vlc_mutex_unlock(&sys->view_lock);
            vout_OSDMessage((vout_thread_t *)vd->obj.parent, VOUT_SPU_CHANNEL_OSD,
                            "VR: %s eye", second ? "right" : "left");
            return YES;
        }
    }
    return NO;
}

/* Guesses the layout again when another file plays in the same output. */
- (void)checkFile
{
    VLCAssertMainThread();

    vlc_object_t *vout;
    @synchronized (self) {
        if (!vd)
            return;
        vout = vlc_object_hold(vd->obj.parent);
    }
    /* Takes the playlist lock, so not while we hold ours */
    char *uri, *name;
    GetFile(vout, &uri, &name);
    vlc_object_release(vout);

    @synchronized (self) {
        vout_display_sys_t *sys = vd ? vd->sys : NULL;
        if (sys && uri && (!sys->uri || strcmp(uri, sys->uri))) {
            float lens;
            const int mode = ChooseMode(vd, uri, name, &lens);
            vlc_mutex_lock(&sys->view_lock);
            free(sys->uri);
            sys->uri = uri;
            uri = NULL;
            sys->mode = mode;
            sys->lens_degrees = lens;
            sys->second_eye = false;
            ResetView(sys, true);
            vlc_mutex_unlock(&sys->view_lock);
            var_SetInteger(vd->obj.libvlc, VR_CURRENT_VAR, mode);
        }
    }
    free(uri);
    free(name);
}

#pragma mark -
#pragma mark Mouse handling

- (void)mouseDown:(NSEvent *)o_event
{
    @synchronized (self) {
        if (vd) {
            if ([o_event type] == NSLeftMouseDown && !([o_event modifierFlags] &  NSControlKeyMask)) {
                if ([o_event clickCount] <= 1)
                    vout_display_SendEventMousePressed (vd, MOUSE_BUTTON_LEFT);
            }
        }
    }

    [super mouseDown:o_event];
}

- (void)otherMouseDown:(NSEvent *)o_event
{
    @synchronized (self) {
        if (vd)
            vout_display_SendEventMousePressed (vd, MOUSE_BUTTON_CENTER);
    }

    [super otherMouseDown: o_event];
}

- (void)mouseUp:(NSEvent *)o_event
{
    @synchronized (self) {
        if (vd) {
            if ([o_event type] == NSLeftMouseUp)
                vout_display_SendEventMouseReleased (vd, MOUSE_BUTTON_LEFT);
        }
    }

    [super mouseUp: o_event];
}

- (void)otherMouseUp:(NSEvent *)o_event
{
    @synchronized (self) {
        if (vd)
            vout_display_SendEventMouseReleased (vd, MOUSE_BUTTON_CENTER);
    }

    [super otherMouseUp: o_event];
}

- (void)mouseMoved:(NSEvent *)o_event
{
    /* on HiDPI displays, the point bounds don't equal the actual pixel based bounds */
    NSPoint ml = [self convertPoint: [o_event locationInWindow] fromView: nil];
    NSRect videoRect = [self bounds];
    BOOL b_inside = [self mouse: ml inRect: videoRect];

    ml = [self convertPointToBacking: ml];
    videoRect = [self convertRectToBacking: videoRect];

    if (b_inside) {
        @synchronized (self) {
            if (vd) {
                vout_display_SendMouseMovedDisplayCoordinates(vd, ORIENT_NORMAL,
                                                              (int)ml.x, videoRect.size.height - (int)ml.y,
                                                              &vd->sys->place);
            }
        }
    }

    [super mouseMoved: o_event];
}

- (void)mouseDragged:(NSEvent *)o_event
{
    @synchronized (self) {
        /* A tagged 360 video gets its drags from VLC's core, see Control() */
        if (vd && vd->source.projection_mode == PROJECTION_MODE_RECTANGULAR && !IsFlat(vd->sys)) {
            vout_display_sys_t *sys = vd->sys;
            const float width = [self bounds].size.width;
            vlc_mutex_lock(&sys->view_lock);
            if (width > 0) {
                sys->want.yaw   -= [o_event deltaX] * sys->want.fov / width;
                sys->want.pitch -= [o_event deltaY] * sys->want.fov / width;
            }
            LimitView(sys);
            WakeView(sys);
            vlc_mutex_unlock(&sys->view_lock);
            return;
        }
    }
    [self mouseMoved: o_event];
    [super mouseDragged: o_event];
}

- (void)otherMouseDragged:(NSEvent *)o_event
{
    [self mouseMoved: o_event];
    [super otherMouseDragged: o_event];
}

- (void)rightMouseDragged:(NSEvent *)o_event
{
    [self mouseMoved: o_event];
    [super rightMouseDragged: o_event];
}

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (BOOL)mouseDownCanMoveWindow
{
    @synchronized (self) {
        return !vd || IsFlat(vd->sys);
    }
}

@end
