/* What VLC's own configure script would have said on macOS, as far as the
 * files here and VLC's headers need it. */
#ifndef VLC_VR_CONFIG_H
#define VLC_VR_CONFIG_H
#define PACKAGE "vlc"
#define PACKAGE_NAME "vlc"
#define HAVE_DYNAMIC_PLUGINS 1
#define HAVE_GL_CORE_SYMBOLS 1

/* macOS spells this one differently and has no strverscmp() */
#include <math.h>
#define sincosf(a, s, c) __sincosf(a, s, c)
int strverscmp(const char *, const char *);
#endif
