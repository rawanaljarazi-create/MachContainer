#ifndef MACHCONTAINER_BRIDGING_HEADER_H
#define MACHCONTAINER_BRIDGING_HEADER_H

#include "JITCSOps.h"

#if __has_include("mc_vfs.h")
#include "mc_vfs.h"
#endif

#if __has_include("mc_macho.h")
#include "mc_macho.h"
#endif

#if __has_include("mc_deb.h")
#include "mc_deb.h"
#endif

#if __has_include("mc_runtime.h")
#include "mc_runtime.h"
#endif

#endif /* MACHCONTAINER_BRIDGING_HEADER_H */
