// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

/** Plays a mono f32 48 kHz file out of port "mic" and records it beside port "spk" in the same PipeWire cycle. */
#include <pipewire/filter.h>
#include <pipewire/pipewire.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_FRAMES 8192

struct port {
  int unused;
};

static struct {
  struct pw_main_loop *loop;
  struct port *mic, *spk;
  float *clip;
  long length, played, limit;
  FILE *out;
} probe;

static void on_process(void *data, struct spa_io_position *position) {
  (void)data;
  static float said[MAX_FRAMES], silence[MAX_FRAMES];
  uint32_t frames = position->clock.duration;
  if (frames > MAX_FRAMES) return;
  float *mic = pw_filter_get_dsp_buffer(probe.mic, frames);
  float *spk = pw_filter_get_dsp_buffer(probe.spk, frames);
  for (uint32_t i = 0; i < frames; i++) said[i] = probe.clip[(probe.played + i) % probe.length];
  if (mic) memcpy(mic, said, frames * sizeof(float));
  int64_t at = position->clock.position;
  int32_t count = frames;
  fwrite(&at, sizeof at, 1, probe.out);
  fwrite(&count, sizeof count, 1, probe.out);
  fwrite(said, sizeof(float), frames, probe.out);
  fwrite(spk ? spk : silence, sizeof(float), frames, probe.out);
  probe.played += frames;
  if (probe.played >= probe.limit) pw_main_loop_quit(probe.loop);
}

static const struct pw_filter_events events = {PW_VERSION_FILTER_EVENTS, .process = on_process};

static void quit(void *data, int signal_number) {
  (void)data;
  (void)signal_number;
  pw_main_loop_quit(probe.loop);
}

static struct port *add_port(struct pw_filter *filter, enum pw_direction direction, const char *name) {
  return pw_filter_add_port(filter, direction, PW_FILTER_PORT_FLAG_MAP_BUFFERS, sizeof(struct port),
                            pw_properties_new(PW_KEY_FORMAT_DSP, "32 bit float mono audio",
                                              PW_KEY_PORT_NAME, name, NULL),
                            NULL, 0);
}

static int load_clip(const char *path) {
  FILE *file = fopen(path, "rb");
  if (!file) return -1;
  fseek(file, 0, SEEK_END);
  probe.length = ftell(file) / (long)sizeof(float);
  rewind(file);
  probe.clip = malloc(probe.length * sizeof(float));
  size_t got = probe.clip ? fread(probe.clip, sizeof(float), probe.length, file) : 0;
  fclose(file);
  return probe.length > 0 && got == (size_t)probe.length ? 0 : -1;
}

int main(int argc, char **argv) {
  pw_init(&argc, &argv);
  if (argc < 4 || load_clip(argv[1]) != 0 || !(probe.out = fopen(argv[2], "wb"))) {
    fprintf(stderr, "usage: probe clip.f32 out.probe seconds\n");
    return 1;
  }
  setvbuf(probe.out, NULL, _IOFBF, 4 << 20);
  probe.limit = atol(argv[3]) * 48000;
  probe.loop = pw_main_loop_new(NULL);
  struct pw_loop *loop = pw_main_loop_get_loop(probe.loop);
  pw_loop_add_signal(loop, SIGINT, quit, NULL);
  pw_loop_add_signal(loop, SIGTERM, quit, NULL);
  // A long node latency, so the probe never makes the graph run faster than the app asks for.
  struct pw_filter *filter = pw_filter_new_simple(
      loop, "slimm-latency-probe",
      pw_properties_new(PW_KEY_MEDIA_TYPE, "Audio", PW_KEY_MEDIA_CATEGORY, "Filter", PW_KEY_MEDIA_ROLE,
                        "DSP", PW_KEY_NODE_LATENCY, "8192/48000", NULL),
      &events, NULL);
  probe.mic = add_port(filter, PW_DIRECTION_OUTPUT, "mic");
  probe.spk = add_port(filter, PW_DIRECTION_INPUT, "spk");
  if (pw_filter_connect(filter, PW_FILTER_FLAG_RT_PROCESS, NULL, 0) < 0) return 2;
  pw_main_loop_run(probe.loop);
  pw_filter_destroy(filter);
  fclose(probe.out);
  return 0;
}
