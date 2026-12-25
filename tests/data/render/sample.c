#include <stdio.h>
#include "local.h"
#define SIZE 64

/* count the bytes of each value */
static unsigned long counts[256];

int main(int argc, char **argv) {
    char buffer[SIZE];
    size_t n;
    while ((n = fread(buffer, 1, sizeof buffer, stdin)) > 0) {
        for (size_t i = 0; i < n; i++)
            counts[(unsigned char)buffer[i]]++;  // one more
    }
    printf("'%c' = %lu\n", 'a', counts['a']);
    return argc > 1 ? 0x10 : 0;
}
