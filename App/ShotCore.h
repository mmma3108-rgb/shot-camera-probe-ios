#ifndef SHOT_CORE_H
#define SHOT_CORE_H
#include <stdint.h>
#ifdef _WIN32
#define SB_API __declspec(dllexport)
#else
#define SB_API
#endif
#ifdef __cplusplus
extern "C" {
#endif
typedef struct SBTracker SBTracker;
typedef struct {
    int frame;
    double time, x, y, radius, major, minor, angle, quality;
} SBPoint;
typedef struct {
    int phase, initialized, departure_frame, candidates, body_rejected, duplicate;
    double seed_x, seed_y, seed_radius, seed_contrast;
} SBState;
enum { SB_SETUP = 0, SB_WAITING = 1, SB_PENDING = 2, SB_FLIGHT = 3,
       SB_DUPLICATE = 4, SB_LOST = 5, SB_NO_DEPARTURE = 6, SB_SCENE_MOVED = 7,
       SB_SOURCE_GAP = 8, SB_SEED_FAILED = 9, SB_INVALID = 10, SB_AMBIGUOUS = 11 };
SB_API SBTracker *sb_create(int width, int height, double x, double y, double radius, int auto_seed);
SB_API void sb_set_up(SBTracker *tracker, double x, double y);
SB_API void sb_destroy(SBTracker *tracker);
SB_API SBState sb_state(const SBTracker *tracker);
SB_API int sb_process(SBTracker *tracker, const uint8_t *gray, double time, int frame);
SB_API int sb_path(const SBTracker *tracker, SBPoint *points, int capacity);
SB_API int sb_ambiguous(const SBTracker *tracker);
SB_API int sb_candidates(const SBTracker *tracker, SBPoint *points, int capacity);
SB_API int sb_locate_seed(const uint8_t *gray, int width, int height, double x, double y, double hint, SBPoint *point);
SB_API void sb_recovery_reset(SBTracker *tracker);
SB_API int sb_recovery_candidates(SBTracker *tracker, const uint8_t *gray, double time, int frame,
                                 double x, double y, double radius, SBPoint *points, int capacity);
#ifdef __cplusplus
}
#endif
#include "ShotForecast.h"
#endif
