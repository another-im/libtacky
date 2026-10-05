/* Xlib is only used for typing detection; stubs keep libX11 out of NEEDED. */
#include <stddef.h>
typedef struct _XDisplay Display;
__attribute__((visibility("hidden"))) Display *XOpenDisplay(const char *name) { (void)name; return NULL; }
__attribute__((visibility("hidden"))) int XCloseDisplay(Display *d) { (void)d; return 0; }
__attribute__((visibility("hidden"))) int XQueryKeymap(Display *d, char keys[32]) { (void)d; (void)keys; return 0; }
