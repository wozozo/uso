// C ABI of crates/mitsume-ggml/src/ffi.rs at the revision pinned in Makefile.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct GgmlRuntime GgmlRuntime;
typedef struct {
    const char *model_dir;
    int32_t device_mode, lm_quant, n_threads;
} MitsumeGgmlConfig;
typedef struct {
    char *text;
    float score;
    bool english, user;
} MitsumeGgmlCandidate;
typedef struct {
    MitsumeGgmlCandidate *items;
    size_t count;
} MitsumeGgmlCandidateList;

GgmlRuntime *mitsume_ggml_open(const MitsumeGgmlConfig *);
void mitsume_ggml_close(GgmlRuntime *);
void mitsume_ggml_reset_live(GgmlRuntime *);
int32_t mitsume_ggml_convert(GgmlRuntime *, const char *, const char *, uint32_t, MitsumeGgmlCandidateList *);
int32_t mitsume_ggml_convert_live(GgmlRuntime *, const char *, const char *, uint32_t, MitsumeGgmlCandidateList *);
void mitsume_ggml_candidate_list_free(MitsumeGgmlCandidateList *);

// Uso extensions. Returned JSON strings and edit sessions are owned by the caller.
typedef struct UsoEdit UsoEdit;
void uso_free_string(char *);
int32_t uso_set_words(GgmlRuntime *, const char *);
bool uso_has_live_prefix(const GgmlRuntime *);
int32_t uso_word_cost(const GgmlRuntime *, const char *reading);
char *uso_lookup(const GgmlRuntime *, const char *);
char *uso_typed(GgmlRuntime *, const char *context, const char *keys, const char *reading);
UsoEdit *uso_begin(GgmlRuntime *, const char *context, const char *reading, const char *text, const char *keys);
char *uso_edit(GgmlRuntime *, UsoEdit *, const char *selected, int32_t movement, int32_t delta);
void uso_end(UsoEdit *);
