#include "../render.x"
#include "mac.h"
#include "time.x"

typedef struct NativeSlot { void *group; RenderBatch batch; } NativeSlot;
typedef struct NativeWorkers { NativeSlot slots[6]; int active; } NativeWorkers;

static void _compute(void *input) {
  RenderBatch *batch = input;
  RenderBatch.run(*batch);
}

void NativeWorkers.poll(NativeWorkers &workers, Raster &r, const MapSettings &s,
                        const ColorRamp &ramp, bool moving) {
  for (int i = 0; i < 6; i++) {
    NativeSlot *slot = &workers.slots[i];
    if (slot->group) {
      if (!mset_wait(slot->group, 0)) continue;
      mset_join(slot->group);
      slot->group = NULL;
      workers.active--;
      r.receive(slot->batch, s, ramp);
    }
    if ((r.flight.id || !moving || r.limit == PREVIEW_LIMIT) && r.take(slot->batch)) {
      slot->group = mset_submit(_compute, &slot->batch);
      workers.active++;
    }
  }
}

// Feed quick jobs between display refreshes. A slow orbit can finish on a
// later frame. The UI waits only for the unused part of its sampling budget.
void NativeWorkers.frame(NativeWorkers &workers, Raster &r, const MapSettings &s,
                         const ColorRamp &ramp, bool moving, double budget) {
  double deadline = Time.monotonic().total_seconds() + budget;
  for (;;) {
    workers.poll(r, s, ramp, moving);
    double left = deadline - Time.monotonic().total_seconds();
    if (!workers.active || left <= 0) return;
    for (int i = 0; i < 6; i++) {
      if (!workers.slots[i].group) continue;
      mset_wait(workers.slots[i].group, (int64_t)(fmin(left, .0005) * 1e9));
      break;
    }
  }
}

void NativeWorkers.close(NativeWorkers &workers) {
  for (int i = 0; i < 6; i++)
    if (workers.slots[i].group) mset_join(workers.slots[i].group);
  workers = (NativeWorkers){0};
}
