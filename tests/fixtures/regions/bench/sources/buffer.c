#include <stdio.h>
#include <stdlib.h>
#define CAPACITY 64

typedef struct buffer {
  char *data;
  int length;
} buffer;

static buffer *buffer_new(void) {
  buffer *b = malloc(sizeof(buffer));
  b->data = malloc(CAPACITY);
  b->length = 0;
  return b;
}

int sum(int *values, int count) {
  int total = 0;
  for (int i = 0; i < count; i++) {
    total += values[i];
  }
  return total;
}

void report(buffer *b) {
  printf("length %d\n", b->length);
  free(b->data);
  free(b);
}
