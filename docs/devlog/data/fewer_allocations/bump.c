// A region per run: malloc bumps a pointer, free does nothing.
#define _GNU_SOURCE
#include <stddef.h>
#include <string.h>
#include <sys/mman.h>
#include <stdint.h>
static char *cur, *end;
#define CHUNK (64UL << 20)
static void *grab(size_t n) {
  n = (n + 15) & ~(size_t)15;
  if (cur == NULL || (size_t)(end - cur) < n + 16) {
    size_t sz = n + 16 > CHUNK ? n + 16 : CHUNK;
    cur = mmap(NULL, sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    end = cur + sz;
  }
  *(size_t *)cur = n;            // size header, for realloc
  void *p = cur + 16;
  cur += n + 16;
  return p;
}
void *malloc(size_t n) { return grab(n); }
void free(void *p) { (void)p; }
void *calloc(size_t a, size_t b) { return grab(a * b); } // mmap memory is zeroed
void *realloc(void *p, size_t n) {
  if (!p) return grab(n);
  size_t old = *(size_t *)((char *)p - 16);
  if (n <= old) return p;
  void *q = grab(n); memcpy(q, p, old); return q;
}
void *aligned_alloc(size_t a, size_t n) { (void)a; return grab(n); }
int posix_memalign(void **r, size_t a, size_t n) { (void)a; *r = grab(n); return 0; }
void *memalign(size_t a, size_t n) { (void)a; return grab(n); }
size_t malloc_usable_size(void *p) { return *(size_t *)((char *)p - 16); }
