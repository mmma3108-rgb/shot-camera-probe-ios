#ifndef SHOT_FORECAST_H
#define SHOT_FORECAST_H
#include "ShotCore.h"
typedef struct { int kind; double rate, vx, vy, ax, ay, score; } SFTrend;
typedef struct {
    int valid, width, height;
    SBPoint origin;
    double vx, vy, tau, noise, horizon, limit;
    int trend_count;
    SFTrend trends[16];
} SFForecast;
typedef struct { SBPoint point; double uncertainty; int reason; } SFEstimate;
/* A bounded causal image-plane forecast, not a 3D flight or landing estimator. */
SB_API int sf_fit(const SBPoint *observed, int count, int width, int height, SFForecast *model);
SB_API int sf_at(const SFForecast *model, double time, SFEstimate *result);
/* Image search can continue after the visible forecast stops, inside a separate bounded corridor. */
SB_API int sf_search_at(const SFForecast *model, double time, SFEstimate *result);
/* Return one unambiguous, image-supported candidate, or -1. */
SB_API int sf_match(const SFForecast *model, double time, const SBPoint *candidates, int count);
SB_API int sf_reanchor(SFForecast *model, const SBPoint *observed, int count);
#endif
