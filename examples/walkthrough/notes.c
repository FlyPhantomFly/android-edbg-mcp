/*
 * notes.c: a small target for docs/advanced-walkthrough.md.
 *
 * Two threads open a scrambled note every two seconds and log the result. The note that
 * "reader" wants is locked, so its text never appears. The walkthrough finds out why,
 * and reads it anyway.
 */
#include <android/log.h>
#include <android/native_activity.h>
#include <pthread.h>
#include <stdint.h>
#include <unistd.h>

struct note {
  uint32_t id;
  uint32_t locked;
  const uint8_t *data;
  uint32_t length;
  uint32_t key;
};

static const uint8_t shopping[] = { 0x63, 0x57, 0x5a, 0x04, 0x48, 0x4f, 0x4b, 0x43 };
static const uint8_t secret[] = { 0x0e, 0x33, 0x39, 0x7d, 0x2d, 0x2f, 0x01, 0x13, 0x07, 0x43, 0x0f, 0x00, 0x1f, 0x47, 0x01, 0x1a, 0x4a, 0x1e, 0x02, 0x09, 0x0b, 0x1d, 0x50, 0x05, 0x1a, 0x16, 0x54, 0x18, 0x17, 0x03 };

static struct note notes[] = {
    {1, 0, shopping, sizeof shopping, 0x21},
    {7, 1, secret, sizeof secret, 0x5a},
};

/* Returns the length of the text, or -1 if the note is locked. */
__attribute__((noinline)) static int open_note(const struct note *n, char *out) {
  if (n->locked) return -1;
  for (uint32_t i = 0; i < n->length; i++) out[i] = (char)(n->data[i] ^ (uint8_t)(n->key + i));
  out[n->length] = 0;
  return (int)n->length;
}

static void *worker(void *arg) {
  struct note *n = arg;
  char text[64];
  pthread_setname_np(pthread_self(), n->locked ? "reader" : "background");
  for (;;) {
    int length = open_note(n, text);
    if (length < 0)
      __android_log_print(ANDROID_LOG_INFO, "walkthrough", "note %u is locked", n->id);
    else
      __android_log_print(ANDROID_LOG_INFO, "walkthrough", "note %u: %s", n->id, text);
    sleep(2);
  }
  return 0;
}

__attribute__((visibility("default"))) void ANativeActivity_onCreate(ANativeActivity *activity,
                                                                     void *state, size_t size) {
  (void)activity, (void)state, (void)size;
  static pthread_t threads[2]; /* Android can create the activity more than once. */
  for (int i = 0; i < 2; i++)
    if (!threads[i]) pthread_create(&threads[i], 0, worker, &notes[i]);
}
