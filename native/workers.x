#include "../render.x"
#include "host.h"
#include "time.x"
#include <unistd.h>

typedef struct NativeSlot { void *group; RenderBatch batch; } NativeSlot;
enum { MOTION_WORKERS = 2 };
typedef struct NativeWorkers { NativeSlot *slots; int capacity, active; } NativeWorkers;

bool NativeWorkers.open(NativeWorkers &workers) {
  long online = sysconf(_SC_NPROCESSORS_ONLN);
  workers.capacity = online > 0 ? (int)online : 1;
  workers.slots = calloc(workers.capacity, sizeof *workers.slots);
  return workers.slots != NULL;
}

static void _compute(void *input) {
  RenderBatch *batch = input;
  (*batch).run();
}

void NativeWorkers.poll(NativeWorkers &workers, Raster &r, int limit) {
  for (int i = 0; i < workers.capacity; i++) {
    NativeSlot *slot = &workers.slots[i];
    if (slot.group) {
      if (!mset_wait(slot.group, 0)) continue;
      mset_join(slot.group);
      slot.group = NULL;
      workers.active--;
      r.receive(slot.batch);
    }
    // Finish in-flight batches even when motion has reduced the admission limit.
    if (workers.active < limit && r.take(slot.batch)) {
      slot.group = mset_submit(_compute, &slot.batch);
      workers.active++;
    }
  }
}

// Feed quick jobs between display refreshes. A slow orbit can finish on a
// later frame. The UI waits only for the unused part of its sampling budget.
void NativeWorkers.frame(NativeWorkers &workers, Raster &r, double budget, int limit) {
  double deadline = Time.monotonic().total_seconds() + budget;
  for (;;) {
    workers.poll(r, limit);
    double left = deadline - Time.monotonic().total_seconds();
    if (!workers.active || left <= 0) return;
    for (int i = 0; i < workers.capacity; i++) {
      if (!workers.slots[i].group) continue;
      mset_wait(workers.slots[i].group, (int64_t)(fmin(left, .0005) * 1e9));
      break;
    }
  }
}

void NativeWorkers.close(NativeWorkers &workers) {
  if (!workers.slots) return;
  for (int i = 0; i < workers.capacity; i++)
    if (workers.slots[i].group) mset_join(workers.slots[i].group);
  free(workers.slots);
  workers = (NativeWorkers){0};
}
