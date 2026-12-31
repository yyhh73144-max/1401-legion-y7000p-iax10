#ifndef _fb_if_h_
#define _fb_if_h_

struct fb_info;
extern struct kobjop_desc fb_getinfo_desc;
typedef struct fb_info *fb_getinfo_t(device_t dev);

static __inline struct fb_info *
FB_GETINFO(device_t dev)
{
	kobjop_t _m;
	_m = (kobjop_t)KOBJOPLOOKUP(((kobj_t)dev), fb_getinfo);
	return ((fb_getinfo_t *)_m)(dev);
}

#endif /* _fb_if_h_ */
