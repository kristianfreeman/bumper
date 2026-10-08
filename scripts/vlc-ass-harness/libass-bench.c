// Headless libass memory bench: renders an .ass file the way VLC's libass
// module does (frame size = display size, storage size = video size, one
// ass_render_frame per video frame at 24 fps) and prints memory per media
// second. Isolates libass' own caches from VLC's region/queue handling.
//
//   cc -O2 libass-bench.c $(pkg-config --cflags --libs libass) -o libass-bench
//   ./libass-bench FILE.ass WIDTH HEIGHT [CACHE_MB (0 = libass default)] [FROM_S] [TO_S]
#include <ass/ass.h>
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
#include <malloc/malloc.h>

static void mem(double *rss, double *fp) {
    task_vm_info_data_t info; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n);
    *rss = info.resident_size / 1048576.0; *fp = info.phys_footprint / 1048576.0;
}

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: %s FILE W H [CACHE_MB] [FROM] [TO]\n", argv[0]); return 2; }
    int w = atoi(argv[2]), h = atoi(argv[3]);
    int cache = argc > 4 ? atoi(argv[4]) : 0;
    double from = argc > 5 ? atof(argv[5]) : 40, to = argc > 6 ? atof(argv[6]) : 140;
    ASS_Library *lib = ass_library_init();
    ASS_Renderer *r = ass_renderer_init(lib);
    ass_set_frame_size(r, w, h);
    ass_set_storage_size(r, 1920, 1080);
    ass_set_hinting(r, ASS_HINTING_NONE);
    ass_set_fonts(r, NULL, "Helvetica Neue", ASS_FONTPROVIDER_AUTODETECT, NULL, 1);
    if (cache > 0) ass_set_cache_limits(r, 0, cache);
    ASS_Track *t = ass_read_file(lib, argv[1], NULL);
    if (!t) { fprintf(stderr, "can't read %s\n", argv[1]); return 1; }
    printf("# %dx%d cache=%s\nmedia_s\trss_mb\tfootprint_mb\timages\timage_mpix\tmalloc_in_use_mb\tmax_in_use_mb\n", w, h,
           cache ? argv[4] : "default");
    double peak = 0; size_t maxuse = 0;
    for (long ms = (long)(from * 1000); ms < (long)(to * 1000); ms += 42) {
        int changed;
        ASS_Image *img = ass_render_frame(r, t, ms, &changed);
        int n = 0; double px = 0;
        for (ASS_Image *i = img; i; i = i->next) { n++; px += (double)i->w * i->h; }
        malloc_statistics_t fs; malloc_zone_statistics(NULL, &fs);
        if (fs.size_in_use > maxuse) maxuse = fs.size_in_use;
        if (ms % 1000 < 42) {
            double rss, fp; mem(&rss, &fp); if (fp > peak) peak = fp;
            malloc_statistics_t st; malloc_zone_statistics(NULL, &st);
            printf("%.0f\t%.0f\t%.0f\t%d\t%.1f\t%.0f\t%.0f\n", ms / 1000.0, rss, fp, n, px / 1e6, st.size_in_use / 1048576.0, maxuse / 1048576.0); maxuse = 0;
            fflush(stdout);
        }
    }
    printf("# peak footprint %.0f MB\n", peak);
    ass_free_track(t); ass_renderer_done(r); ass_library_done(lib);
    return 0;
}
